import Foundation

/// One small file in Friday's folder. Only this user can read it, and it's replaced in one step,
/// so a crash can't leave half a file behind.
struct RoutineFile: Sendable {
    let url: URL
    private static let largest = 1_000_000

    init(_ folder: URL, _ name: String) { url = folder.appendingPathComponent(name) }

    /// Nil when there's no file, or it was damaged and has been set aside. Throws when it's there but
    /// can't be opened, so it never gets overwritten by mistake.
    func read() throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { throw RoutineError("I can't open \(url.lastPathComponent) in my folder.") }
        if data.count <= Self.largest, let text = String(data: data, encoding: .utf8) { return text }
        try setAside()
        return nil
    }

    func write(_ text: String) throws { try write(Data(text.utf8)) }

    func write(_ data: Data) throws {
        // Follows a link, so a file the user keeps elsewhere stays there.
        let target = url.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        let files = FileManager.default
        if !files.fileExists(atPath: folder.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString)")
        guard files.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
            rename(temporary.path, target.path) == 0
        else {
            try? files.removeItem(at: temporary)
            throw RoutineError("I couldn't save \(url.lastPathComponent). Check that your disk isn't full.")
        }
    }

    func load<Value: Decodable>(_ type: Value.Type) throws -> Value? {
        guard let text = try read() else { return nil }
        if let value = try? JSONDecoder().decode(type, from: Data(text.utf8)) { return value }
        try setAside()
        return nil
    }

    func save(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try write(encoder.encode(value))
    }

    /// Keeps a damaged file under another name and starts fresh.
    private func setAside() throws {
        let name = "\(url.deletingPathExtension().lastPathComponent) damaged \(UUID().uuidString.prefix(8)).\(url.pathExtension)"
        let backup = url.deletingLastPathComponent().appendingPathComponent(name)
        try FileManager.default.moveItem(at: url, to: backup)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
    }
}

/// The message may be read aloud.
struct RoutineError: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum RoutineText {
    /// One tidy line. Drops invisible characters, and angle brackets that could pass for markup in a prompt.
    static func oneLine(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .format, .privateUse, .surrogate, .unassigned: continue
            case .control, .lineSeparator, .paragraphSeparator: scalars.append(" ")
            default: scalars.append(scalar == "<" ? "‹" : scalar == ">" ? "›" : scalar)
            }
        }
        return String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Letters and numbers only, for comparing names.
    static func key(_ text: String) -> String { String(text.lowercased().filter { $0.isLetter || $0.isNumber }) }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }

    static func time(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        return "\((hour + 11) % 12 + 1):\(minute < 10 ? "0" : "")\(minute) \(hour < 12 ? "AM" : "PM")"
    }
}

/// A Markdown file made of "## Title" sections. Anything the user typed outside them is kept as is.
struct RoutineSections {
    struct Section: Equatable {
        var title: String
        var lines: [String]
        /// Items written as a list, without their dashes.
        var items: [String] {
            lines.compactMap { line in
                let line = line.trimmingCharacters(in: .whitespaces)
                guard let mark = line.first, "-*•".contains(mark) else { return nil }
                let item = RoutineText.oneLine(String(line.dropFirst()))
                return item.isEmpty ? nil : item
            }
        }
    }
    var intro: [String] = []
    var sections: [Section] = []

    init(_ text: String) {
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map({ $0.trimmingCharacters(in: ["\r"]) }) {
            if line.hasPrefix("## ") {
                sections.append(Section(title: RoutineText.oneLine(String(line.dropFirst(3))), lines: []))
            } else if sections.isEmpty {
                intro.append(line)
            } else {
                sections[sections.count - 1].lines.append(line)
            }
        }
    }

    var text: String {
        let blocks = [intro.joined(separator: "\n")] + sections.map { "## \($0.title)\n" + $0.lines.joined(separator: "\n") }
        return blocks.map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }
}
