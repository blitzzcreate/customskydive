import Foundation

/// The things routines need from the Mac itself. The app provides the real one, and tests use a stand-in.
public protocol RoutineMac: Sendable {
    /// Apps with a Dock icon.
    func runningApps() async -> [FocusApp]
    /// Asks apps to quit, the same way Command-Q does, and returns the ones that did.
    func quit(_ apps: [FocusApp]) async -> [FocusApp]
    /// Opens apps in the background.
    func reopen(_ apps: [FocusApp]) async

    /// Every tab in normal Chrome windows. Empty if Chrome isn't running, and it never starts Chrome.
    func chromeTabs() async -> [FocusTab]
    /// Returns the tabs that really closed.
    func closeTabs(_ tabs: [FocusTab]) async -> [FocusTab]
    func openInChrome(_ urls: [String]) async
    func sight() async -> FocusSight?

    /// Names of the user's shortcuts in the Shortcuts app.
    func shortcuts() async -> Set<String>
    func runShortcut(_ name: String) async -> Bool

    /// Nil when Friday isn't allowed to look.
    func isDark() async -> Bool?
    func setDark(_ dark: Bool) async -> Bool

    func audioOutput() async -> AudioOutput?
    /// The hardware address of the router, or nil when there isn't one.
    func router() async -> String?
}

/// Where sound is going, as Core Audio describes it.
public struct AudioOutput: Equatable, Sendable {
    public var name: String
    public var isBluetooth: Bool
    /// Four-letter codes from Core Audio, as numbers.
    public var terminals: [UInt32]
    public var source: UInt32?

    public init(name: String, isBluetooth: Bool, terminals: [UInt32], source: UInt32?) {
        self.name = name
        self.isBluetooth = isBluetooth
        self.terminals = terminals
        self.source = source
    }

    static func code(_ letters: String) -> UInt32 { letters.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    /// Only sure answers count. An unknown Bluetooth device could be a speaker in a shared room.
    public var isHeadphones: Bool {
        let name = name.lowercased()
        if ["speaker", "soundbar", "homepod", "boom", "display", " tv"].contains(where: name.contains) { return false }
        if source == Self.code("hdpn") || terminals.contains(Self.code("hdph")) { return true }
        let words = [
            "headphone", "headset", "earphone", "earbud", "buds", "airpods", "beats", "wh-1000", "wf-1000", "quietcomfort", "qc35",
            "qc45", "momentum", "soundcore life", "liberty", "jabra", "freebuds", "arctis", "earpods",
        ]
        return words.contains(where: name.contains)
    }
}

public enum RouterAddress {
    /// Reads the hardware address from `arp -n <router>`:
    /// "? (192.168.1.1) at a4:b1:c2:d:e4:f5 on en0 ifscope [ethernet]"
    public static func parse(_ output: String) -> String? {
        guard let range = output.range(of: #" at ([0-9a-fA-F]{1,2}:){5}[0-9a-fA-F]{1,2}\b"#, options: .regularExpression) else { return nil }
        let parts = output[range].dropFirst(4).lowercased().split(separator: ":").map { $0.count == 1 ? "0\($0)" : String($0) }
        let address = parts.joined(separator: ":")
        return ["00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff"].contains(address) ? nil : address
    }
}

/// Runs one of macOS's own small command-line tools, and stops it if it takes too long or is cancelled.
public enum RoutineProcess {
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private let process = Process()
        private var isCancelled = false

        func start(_ path: String, _ arguments: [String], _ output: Pipe) -> Bool {
            lock.withLock {
                guard !isCancelled else { return false }
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                return (try? process.run()) != nil
            }
        }
        func stop() {
            lock.withLock {
                isCancelled = true
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        func finish() -> Bool {
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
    }

    /// Returns what it printed, or nil if it failed.
    public static func run(_ path: String, _ arguments: [String], limit: Double = 10) async -> String? {
        let running = Running()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    let output = Pipe()
                    guard running.start(path, arguments, output) else { return continuation.resume(returning: nil) }
                    let timeout = DispatchWorkItem { running.stop() }
                    DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: timeout)
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    let worked = running.finish()
                    timeout.cancel()
                    continuation.resume(returning: worked ? String(decoding: data, as: UTF8.self) : nil)
                }
            }
        } onCancel: { running.stop() }
    }
}
