import Foundation

/// The Mac apps Friday controls with AppleScript.
public enum AppsApp: String, CaseIterable, Sendable {
    case mail = "Mail", messages = "Messages", notes = "Notes", music = "Music", spotify = "Spotify"

    public var bundleID: String {
        switch self {
        case .mail: "com.apple.mail"
        case .messages: "com.apple.MobileSMS"
        case .notes: "com.apple.Notes"
        case .music: "com.apple.Music"
        case .spotify: "com.spotify.client"
        }
    }
}

public struct AppsError: LocalizedError, Equatable {
    public var errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}

/// What the app tools need from the Mac. Tests pass in a pretend one.
public struct AppsHost: Sendable {
    public var isInstalled: @Sendable (AppsApp) -> Bool
    public var isRunning: @Sendable (AppsApp) -> Bool
    /// Runs a script with these arguments and returns what it printed.
    public var script: @Sendable (AppsApp, _ source: String, _ arguments: [String]) async throws -> String
    public var open: @Sendable (URL) async throws -> Void

    public init(
        isInstalled: @escaping @Sendable (AppsApp) -> Bool, isRunning: @escaping @Sendable (AppsApp) -> Bool,
        script: @escaping @Sendable (AppsApp, String, [String]) async throws -> String,
        open: @escaping @Sendable (URL) async throws -> Void
    ) {
        self.isInstalled = isInstalled
        self.isRunning = isRunning
        self.script = script
        self.open = open
    }

    /// Checks the app is there first, since a script for a missing app makes macOS ask where it is.
    func run(_ app: AppsApp, _ source: String, _ arguments: [String] = []) async throws -> [[String]] {
        guard isInstalled(app) else { throw AppsError("\(app.rawValue) isn't installed on this Mac.") }
        return AppsScript.rows(try await script(app, source, arguments))
    }
}

/// Runs AppleScript in Apple's `osascript`, as a separate process that can be stopped at any time.
///
/// Scripts are fixed text. Anything that varies is passed as an argument, so it can never be run as
/// code. macOS counts `osascript` as part of the app that started it, so permission questions name Friday.
public enum AppsScript {
    /// Scripts put these between fields and rows, because ordinary text never contains them.
    static let field = "\u{1F}", row = "\u{1E}"

    /// Lines every script can use. Dates come back as 2026-12-31T905, where 905 is minutes past midnight.
    static let helpers = """
        property fieldMark : character id 31
        property rowMark : character id 30
        on stamp(d)
            return ((year of d) as text) & "-" & (((month of d) as integer) as text) & "-" & ((day of d) as text) & "T" & (((time of d) div 60) as text)
        end stamp
        on joined(theItems, separator)
            set oldMark to AppleScript's text item delimiters
            set AppleScript's text item delimiters to separator
            set joinedText to theItems as text
            set AppleScript's text item delimiters to oldMark
            return joinedText
        end joined

        """

    static func rows(_ output: String) -> [[String]] {
        output.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: row)
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
            .map { $0.components(separatedBy: field) }
    }

    static func date(_ stamp: String, timeZone: TimeZone = .current) -> Date? {
        let halves = stamp.components(separatedBy: "T")
        guard halves.count == 2, let minutes = Int(halves[1]), (0..<1440).contains(minutes) else { return nil }
        return AppsDate("\(halves[0])T\(minutes / 60):\(minutes % 60 < 10 ? "0" : "")\(minutes % 60)", timeZone: timeZone)?.date
    }

    public static func run(
        _ app: AppsApp, _ source: String, _ arguments: [String], limit: Double = 90,
        executable: URL = URL(fileURLWithPath: "/usr/bin/osascript")
    ) async throws -> String {
        // "-" reads the script from standard input. Everything after it is only ever data.
        let result = try await AppsProcess.run(executable, ["-"] + arguments, input: Data(source.utf8), limit: limit)
        if result.timedOut { throw AppsError("\(app.rawValue) took too long to answer. It may be waiting for you to click something.") }
        guard result.status == 0 else { throw AppsError(explain(result.errors, app: app)) }
        return result.output.hasSuffix("\n") ? String(result.output.dropLast()) : result.output
    }

    /// Turns AppleScript's error into something worth hearing.
    static func explain(_ error: String, app: AppsApp) -> String {
        let name = app.rawValue
        let code = error.range(of: #"\(-?\d+\)\s*$"#, options: .regularExpression)
            .flatMap { Int(error[$0].filter { $0.isNumber || $0 == "-" }) }
        switch code {
        case -1743, -1744:
            return "I'm not allowed to control \(name). Turn on \(name) under Friday in System Settings, Privacy & Security, Automation."
        case -600, -609: return "\(name) isn't running, or it quit while I was using it."
        case -10814, -10827, -43: return "\(name) isn't installed on this Mac."
        case -1712: return "\(name) took too long to answer. It may be waiting for you to click something."
        case -1728, -1719: return "\(name) couldn't find that."
        case -128: return "That was cancelled in \(name)."
        default:
            let text = error.components(separatedBy: "execution error: ").last?
                .replacingOccurrences(of: #"\s*\(-?\d+\)\s*$"#, with: "", options: .regularExpression) ?? ""
            return text.isEmpty ? "\(name) couldn't do that." : "\(name) couldn't do that: \(AppsText.gist(text, limit: 200))"
        }
    }
}

/// Runs a program without blocking the caller, and stops it when the task is cancelled.
enum AppsProcess {
    struct Result: Sendable {
        var status: Int32
        var output: String, errors: String
        var timedOut: Bool
    }

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var started = false, stopped = false, late = false
        init(_ process: Process) { self.process = process }

        func start() throws {
            try lock.withLock {
                guard !stopped else { throw CancellationError() }
                try process.run()
                started = true
            }
        }
        func stop(late: Bool = false) {
            lock.withLock {
                guard !stopped else { return }
                stopped = true
                self.late = late
                if started, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        /// True if it was stopped for taking too long.
        func finish() -> Bool { lock.withLock { stopped = true; return late } }
    }

    static func run(_ executable: URL, _ arguments: [String], input: Data, limit: Double) async throws -> Result {
        let process = Process()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let running = Running(process)

        let result: Result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try running.start() } catch { return continuation.resume(throwing: error) }
                    DispatchQueue.global().asyncAfter(deadline: .now() + limit) { running.stop(late: true) }
                    let errors = Collected()
                    let reading = DispatchGroup()
                    DispatchQueue.global(qos: .userInitiated).async(group: reading) {
                        errors.data = stderr.fileHandleForReading.readDataToEndOfFile()
                    }
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                    let output = stdout.fileHandleForReading.readDataToEndOfFile()
                    reading.wait()
                    process.waitUntilExit()
                    let late = running.finish()
                    continuation.resume(
                        returning: Result(
                            status: process.terminationStatus, output: String(decoding: output, as: UTF8.self),
                            errors: String(decoding: errors.data, as: UTF8.self), timedOut: late))
                }
            }
        } onCancel: {
            running.stop()
        }
        try Task.checkCancellation()
        return result
    }

    /// Written by one thread and read after it finishes.
    private final class Collected: @unchecked Sendable { var data = Data() }
}
