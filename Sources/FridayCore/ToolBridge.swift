import Foundation

/// Connects Claude to the running app.
///
/// Claude starts `Friday --bridge` as its tool server. That small process passes messages to the
/// real app over a private socket, so tools run inside the app, with the app's own permissions.
public enum ToolBridge {
    public static let tokenVariable = "FRIDAY_BRIDGE_TOKEN"

    /// Listens on `path`. Only this user can open it, and only with the token.
    public static func listen(path: String, token: String, server: ToolServer) throws {
        let listener = try makeSocket()
        unlink(path)
        guard withAddress(path, { bind(listener, $0, $1) }) == 0, chmod(path, 0o600) == 0,
            systemListen(listener, 4) == 0
        else {
            close(listener)
            throw CocoaError(.fileWriteUnknown)
        }
        Thread.detachNewThread {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { if errno == EINTR { continue } else { return } }
                Thread.detachNewThread { serve(client, token: token, server: server) }
            }
        }
    }

    private static func serve(_ client: Int32, token: String, server: ToolServer) {
        let output = LockedWriter(client)
        var lines = LineBuffer(), trusted = false
        while let chunk = readChunk(client) {
            for line in lines.feed(chunk) {
                guard trusted else {
                    guard line == Data(token.utf8) else { return output.finish() }
                    trusted = true
                    continue
                }
                // Calls run side by side, so a slow one doesn't block the rest.
                Task { if let answer = await server.respond(to: line) { output.write(answer + [0x0A]) } }
            }
        }
        output.finish()
    }

    /// What `Friday --bridge <path>` runs. Copies messages both ways until either side closes.
    public static func run(path: String) -> Never {
        guard let connection = try? makeSocket(), withAddress(path, { connect(connection, $0, $1) }) == 0 else { exit(1) }
        let token = ProcessInfo.processInfo.environment[tokenVariable] ?? ""
        writeAll(connection, Data((token + "\n").utf8))
        Thread.detachNewThread {
            while let chunk = readChunk(connection) { writeAll(1, chunk) }
            exit(0)
        }
        while let chunk = readChunk(0) { writeAll(connection, chunk) }
        exit(0)
    }

    /// The `--mcp-config` value that points Claude at the bridge.
    public static func configuration(executable: String, path: String, token: String) -> String {
        let config: JSON = [
            "mcpServers": [
                "friday": [
                    "command": .string(executable), "args": ["--bridge", .string(path)],
                    "env": [tokenVariable: .string(token)], "alwaysLoad": true,
                ]
            ]
        ]
        return String(decoding: config.data, as: UTF8.self)
    }

    // MARK: - Sockets

    private static func makeSocket() throws -> Int32 {
        #if canImport(Darwin)
        let result = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let result = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard result >= 0 else { throw CocoaError(.fileWriteUnknown) }
        // Otherwise Claude would inherit it and keep it open.
        _ = fcntl(result, F_SETFD, FD_CLOEXEC)
        return result
    }

    private static func systemListen(_ socket: Int32, _ backlog: Int32) -> Int32 {
        #if canImport(Darwin)
        Darwin.listen(socket, backlog)
        #else
        Glibc.listen(socket, backlog)
        #endif
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    private static func readChunk(_ file: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(file, &buffer, buffer.count)
            if count > 0 { return Data(buffer[..<count]) }
            if count < 0, errno == EINTR { continue }
            return nil
        }
    }

    fileprivate static func writeAll(_ file: Int32, _ data: Data) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(file, bytes.baseAddress! + sent, bytes.count - sent)
                if count > 0 { sent += count } else if errno != EINTR { return }
            }
        }
    }

    /// Keeps answers from different calls from mixing together.
    private final class LockedWriter: @unchecked Sendable {
        private let lock = NSLock()
        private var file: Int32?
        init(_ file: Int32) { self.file = file }
        func write(_ data: Data) { lock.withLock { if let file { writeAll(file, data) } } }
        func finish() {
            lock.withLock {
                if let file { close(file) }
                file = nil
            }
        }
    }
}
