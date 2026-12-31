import AppKit
import FridayCore
import PDFKit

/// Finds files and apps, and reads documents that aren't plain text.
enum MacFinding {
    /// Asks Spotlight, through the search command that comes with macOS.
    static func files(named name: String, in folder: String, paths: MacPaths) async throws -> [String] {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-onlyin", folder, "-name", name]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let stop: @Sendable () -> Void = { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: stop)
        let data: Data = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
                DispatchQueue.global().async {
                    var data = Data()
                    while data.count < 400_000 {
                        let more = output.fileHandleForReading.availableData
                        if more.isEmpty { break }
                        data.append(more)
                    }
                    stop()
                    continuation.resume(returning: data)
                }
            }
        } onCancel: {
            stop()
        }
        try Task.checkCancellation()
        // Apps keep thousands of their own files in Library. Only the synced folders there are the user's.
        let library = NSHomeDirectory() + "/Library/"
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { path in
            guard !paths.isOwn(path) else { return false }
            return !path.hasPrefix(library) || path.hasPrefix(library + "Mobile Documents/") || path.hasPrefix(library + "CloudStorage/")
        }
    }

    static func documentText(_ path: String) -> String? {
        let file = URL(fileURLWithPath: path)
        switch file.pathExtension.lowercased() {
        case "pdf":
            let text = PDFDocument(url: file)?.string ?? ""
            return text.isEmpty ? "[This PDF has no text in it. Open it and look at the screen instead.]" : text
        case "rtf", "doc", "docx", "odt":
            return (try? NSAttributedString(url: file, options: [:], documentAttributes: nil))?.string
        default: return nil
        }
    }

    /// Installed and running apps, by name.
    static func apps() async -> [String: URL] {
        var found: [String: URL] = await MainActor.run {
            var running: [String: URL] = [:]
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                if let name = app.localizedName, let link = app.bundleURL { running[name] = link }
            }
            return running
        }
        func names(_ folder: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] }
        func add(_ folder: String) {
            for name in names(folder) where name.hasSuffix(".app") { found[String(name.dropLast(4))] = URL(fileURLWithPath: "\(folder)/\(name)") }
        }
        // Later folders win, so an app in Applications beats a copy somewhere else.
        for folder in [NSHomeDirectory() + "/Applications", "/System/Library/CoreServices", "/System/Applications/Utilities", "/System/Applications"] { add(folder) }
        // Some apps sit in a folder of their own, such as "Adobe Photoshop 2026".
        for name in names("/Applications") where !name.hasSuffix(".app") && !name.hasPrefix(".") { add("/Applications/\(name)") }
        add("/Applications")
        return found
    }

    static func isTrusted(_ path: String) -> Bool {
        ["/Applications/", "/System/", NSHomeDirectory() + "/Applications/"].contains { path.hasPrefix($0) }
    }
}
