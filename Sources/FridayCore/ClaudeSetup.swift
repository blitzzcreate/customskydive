import Foundation

/// Installs Claude Code and signs in, so nobody has to open Terminal.
public enum ClaudeSetup {
    /// API keys are ignored: Friday runs on your Claude plan, so only a real sign-in counts.
    public static func isSignedIn(executable: URL, environment: [String: String]) async -> Bool {
        let result = await run(executable, ["auth", "status"], environment: withoutKeys(environment), limit: 30)
        guard let start = result.output.firstIndex(of: "{"),
            let status = try? JSONSerialization.jsonObject(with: Data(result.output[start...].utf8)) as? [String: Any]
        else { return result.succeeded }
        return status["loggedIn"] as? Bool ?? result.succeeded
    }

    /// Opens Claude's sign-in page in the browser and waits for it to finish.
    public static func signIn(executable: URL, environment: [String: String]) async -> Bool {
        _ = await run(executable, ["auth", "login"], environment: withoutKeys(environment), limit: 600)
        return await isSignedIn(executable: executable, environment: environment)
    }

    /// Runs Anthropic's own installer.
    public static func install() async -> Bool {
        let command = "set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash"
        return await run(
            URL(fileURLWithPath: "/bin/bash"), ["-c", command], environment: ProcessInfo.processInfo.environment, limit: 900
        ).succeeded
    }

    static func withoutKeys(_ environment: [String: String]) -> [String: String] {
        environment.filter { !["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"].contains($0.key) }
    }

    /// Runs a program and waits for it, up to a limit in seconds.
    public static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String], limit: Double
    ) async -> (succeeded: Bool, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                let output = Pipe()
                process.executableURL = executable
                process.arguments = arguments
                process.environment = environment
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: (false, "")) }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: (process.terminationStatus == 0, String(decoding: data, as: UTF8.self)))
            }
        }
    }
}
