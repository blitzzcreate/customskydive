import Foundation

/// Tools for the Notes app.
public enum AppsNotes {
    /// Notes stores HTML, and uses the first line as the title.
    static func html(title: String?, body: String) -> String {
        let heading = title.map { "<h1>\(AppsText.escapeHTML($0))</h1>" } ?? ""
        return heading + body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map { $0.isEmpty ? "<div><br></div>" : "<div>\(AppsText.escapeHTML($0))</div>" }.joined()
    }

    static func isID(_ text: String) -> Bool { text.hasPrefix("x-coredata://") }

    public static func tools(_ host: AppsHost) -> [Tool] {
        let id = JSON.field("string", "The id from notes_search.")
        return [
            Tool(
                "notes_search", "Finds notes in the Notes app by words in the title or text. Leave the query out for the latest ones. Returns ids for note_read and note_append.",
                properties: ["query": .field("string", "Words to look for, as one phrase."), "limit": .field("integer", "How many, up to 30. Usually 10.")]
            ) { input in
                let limit = min(30, max(1, input["limit"].int ?? 10))
                let rows = try await host.run(.notes, searchScript, [input.text("query") ?? "", String(limit)])
                let lines = rows.filter { $0.count >= 4 }.map { row in
                    let changed = AppsScript.date(row[2]).map { AppsDate(date: $0, hasTime: true).spoken() } ?? "unknown"
                    return "[\(row[0])] \(AppsText.clean(row[1])), changed \(changed)\n\(AppsText.gist(row[3], limit: 200))"
                }
                return .text(lines.isEmpty ? "No matching notes." : lines.joined(separator: "\n\n"))
            },
            Tool("note_read", "Reads a whole note.", properties: ["id": id], required: ["id"]) { input in
                guard let id = input.text("id"), isID(id) else { return .error("Use an id from notes_search.") }
                guard let row = try await host.run(.notes, readScript, [id]).first, row.count >= 2 else { return .error("That note is empty.") }
                return .text("\(row[0])\n\n\(row[1...].joined(separator: " "))")
            },
            Tool(
                "note_create", "Makes a new note in the Notes app.",
                properties: [
                    "title": .field("string", "The title."), "body": .field("string", "Plain text."),
                    "folder": .field("string", "An existing folder's name. Leave out for the usual one."),
                ], required: ["title", "body"]
            ) { input in
                let html = html(title: input["title"].string, body: input["body"].string ?? "")
                let row = try await host.run(.notes, createScript, [html, input.text("folder") ?? ""]).first
                return .text("Made the note. Its id is \(row?.first ?? "unknown").")
            },
            .planned(
                "note_append", "Adds text to the end of a note. Won't touch notes with pictures or files, since that could lose them. Checklists may turn into plain bullets.",
                properties: ["id": id, "text": .field("string", "Plain text to add.")], required: ["id", "text"]
            ) { input in
                guard let id = input.text("id"), isID(id), let text = input.text("text") else { throw AppsError("it needs an id from notes_search and some text.") }
                guard let row = try await host.run(.notes, infoScript, [id]).first, row.count >= 4 else { throw AppsError("Notes couldn't find that note.") }
                let name = AppsText.quoted(row[0], limit: 60)
                if row[1] == "true" { throw AppsError("the note \(name) is locked.") }
                if row[3] != "0" { throw AppsError("the note \(name) has pictures or files in it, and adding text this way could lose them. Offer to make a new note.") }
                let shared = row[2] == "true"
                return AppsPlan(risk: shared ? .confirm("Add this to the shared note \(name)? \(AppsText.quoted(text))") : .none) {
                    _ = try await host.run(.notes, appendScript, [id, html(title: nil, body: text)])
                    return .text("Added to \(name).")
                }
            },
        ]
    }

    private static let searchScript = AppsScript.helpers + """
        on run argv
            set theQuery to item 1 of argv
            set wantedCount to (item 2 of argv) as integer
            set outText to ""
            tell application id "com.apple.Notes"
                if theQuery is "" then
                    set foundNotes to every note
                else
                    set foundNotes to every note whose name contains theQuery or plaintext contains theQuery
                end if
                set takenCount to 0
                repeat with oneNote in foundNotes
                    if takenCount is wantedCount then exit repeat
                    try
                        set previewText to ""
                        if not (password protected of oneNote) then
                            set previewText to plaintext of oneNote
                            if length of previewText > 500 then set previewText to text 1 thru 500 of previewText
                        end if
                        set outText to outText & (id of oneNote) & fieldMark & (name of oneNote) & fieldMark & my stamp(modification date of oneNote) & fieldMark & previewText & rowMark
                        set takenCount to takenCount + 1
                    end try
                end repeat
            end tell
            return outText
        end run
        """

    private static let readScript = AppsScript.helpers + """
        on run argv
            set noteID to item 1 of argv
            tell application id "com.apple.Notes"
                set oneNote to note id noteID
                if password protected of oneNote then error "That note is locked"
                set noteText to plaintext of oneNote
                if length of noteText > 40000 then set noteText to (text 1 thru 40000 of noteText) & " [cut off here]"
                return (name of oneNote) & fieldMark & noteText
            end tell
        end run
        """

    private static let infoScript = AppsScript.helpers + """
        on run argv
            set noteID to item 1 of argv
            tell application id "com.apple.Notes"
                set oneNote to note id noteID
                return (name of oneNote) & fieldMark & ((password protected of oneNote) as text) & fieldMark & ((shared of oneNote) as text) & fieldMark & ((count of attachments of oneNote) as text)
            end tell
        end run
        """

    private static let createScript = """
        on run argv
            set noteHTML to item 1 of argv
            set folderName to item 2 of argv
            tell application id "com.apple.Notes"
                if folderName is "" then
                    set oneNote to make new note with properties {body:noteHTML}
                else
                    set oneNote to make new note at (first folder whose name is folderName) with properties {body:noteHTML}
                end if
                return (id of oneNote) as text
            end tell
        end run
        """

    private static let appendScript = """
        on run argv
            set noteID to item 1 of argv
            set noteHTML to item 2 of argv
            tell application id "com.apple.Notes"
                set oneNote to note id noteID
                set body of oneNote to (body of oneNote) & noteHTML
            end tell
            return "done"
        end run
        """
}
