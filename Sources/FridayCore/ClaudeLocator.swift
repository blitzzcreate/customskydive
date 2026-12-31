import Foundation

/// Finds Claude Code. Mac apps don't get your Terminal's PATH, so this asks your shell for it.
public enum ClaudeLocator {
    public static func find() -> (executable: URL, environment: [String: String])? {
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let usual = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let shell = shellPath(environment["SHELL"] ?? "/bin/zsh") ?? environment["PATH"] ?? ""
        let folders = shell.split(separator: ":").map(String.init) + usual
        environment["PATH"] = folders.joined(separator: ":")
        guard let executable = executable(named: "claude", in: folders) else { return nil }
        return (executable, environment)
    }

    static func executable(named name: String, in folders: [String]) -> URL? {
        folders.lazy.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Markers keep a chatty shell profile from corrupting the answer.
    private static func shellPath(_ shell: String) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lic", "printf '<<%s>>' \"$PATH\""]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // A profile that waits for input shouldn't hang Friday.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let start = text.range(of: "<<", options: .backwards),
            let end = text.range(of: ">>", range: start.upperBound..<text.endIndex)
        else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
    }
}
