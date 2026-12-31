import Foundation

/// Decides when to ask before Claude uses one of the user's Claude connectors, such as Gmail or Spotify.
///
/// Questions are built only from the input that will really be sent, because an email or web page
/// could have tricked Claude into describing it wrongly. When the input doesn't say who or what is
/// involved, the question admits it.
public enum ConnectorPolicy {
    public static func risk(tool: String, input: JSON) -> Risk {
        guard let name = Name(tool) else { return .never("only the user's connected apps can be used here") }
        guard let service = name.service else { return other(name, input) }
        return switch service {
        case .gmail: email(name, input, app: "Gmail")
        case .microsoft: name.action.hasPrefix("sharepoint_") ? sharePoint(name, input) : outlook(name, input)
        case .calendar: calendar(name, input)
        case .drive: drive(name, input)
        case .spotify: spotify(name, input)
        }
    }

    // MARK: - Names

    enum Service: String {
        case gmail = "Gmail", calendar = "Google Calendar", microsoft = "Microsoft 365", spotify = "Spotify", drive = "Google Drive"
    }

    /// `mcp__claude_ai_Gmail__send_message` is the Gmail service and the action `send_message`.
    struct Name {
        var service: Service?
        /// How to say the server's name.
        var server: String
        /// Lowercase with underscores, without a leading app name.
        var action: String
        var words: [String] { action.split(separator: "_").map(String.init) }

        init?(_ tool: String) {
            let parts = tool.components(separatedBy: "__")
            guard parts.count >= 3, parts[0] == "mcp", !parts[1].isEmpty else { return nil }
            var action = Self.words(parts[2...].joined(separator: "_"))
            guard !action.isEmpty else { return nil }

            var server = Self.words(parts[1])
            if server.starts(with: ["claude", "ai"]) { server.removeFirst(2) }
            self.server = server.isEmpty ? parts[1] : server.joined(separator: " ")
            // The whole name has to match, so "gmail helper" isn't trusted as Gmail.
            service = switch server.joined() {
            case "gmail", "googlemail": .gmail
            case "googlecalendar", "gcal": .calendar
            case "microsoft365", "office365", "m365", "outlook": .microsoft
            case "spotify": .spotify
            case "googledrive", "gdrive": .drive
            default: nil
            }
            for prefix in [["gmail"], ["google", "calendar"], ["google", "drive"], ["outlook"], ["spotify"]]
            where service != nil && action.starts(with: prefix) && action.count > prefix.count { action.removeFirst(prefix.count) }
            self.action = action.joined(separator: "_")
        }

        /// Splits on punctuation and capitals: "sendMessage" and "send_message" are the same.
        private static func words(_ text: String) -> [String] {
            text.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1_$2", options: .regularExpression)
                .lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
        }

        /// True only when every word is known and exactly one is a verb for reading. "get_and_delete" fails.
        var onlyReads: Bool {
            let verbs = words.filter(Self.readingVerbs.contains)
            return verbs.count == 1 && words.allSatisfy { Self.readingVerbs.contains($0) || Self.nouns.contains($0) }
        }

        private static let readingVerbs: Set<String> = ["get", "list", "search", "read", "find", "query", "suggest", "download", "lookup"]
        private static let nouns: Set<String> = [
            "gmail", "email", "emails", "mail", "message", "messages", "thread", "threads", "label", "labels", "draft",
            "drafts", "attachment", "attachments", "calendar", "calendars", "event", "events", "time", "times",
            "meeting", "meetings", "availability", "people", "contact", "contacts", "me", "my", "profile", "granted",
            "scopes", "resource", "resources", "sharepoint", "teams", "chat", "chats", "channel", "channels", "folder",
            "folders", "file", "files", "content", "metadata", "permissions", "revisions", "drive", "drives", "shared",
            "recent", "catalog", "collection", "items", "currently", "playing", "devices", "entity", "playback", "state",
            "queue", "track", "tracks", "album", "albums", "artist", "artists", "playlist", "playlists", "library", "top",
        ]
    }

    // MARK: - Email

    private static func email(_ name: Name, _ input: JSON, app: String) -> Risk {
        switch name.action {
        case "send_message", "send_mail", "send_email", "reply", "reply_all", "reply_to_message", "forward", "forward_mail", "send_draft":
            return .confirm(sending(name.action, input))
        case "create_draft", "update_draft", "create_reply_draft", "create_reply_all_draft", "create_label", "update_label",
            "unlabel_message", "unlabel_thread", "untrash_message", "untrash_thread", "unmark_message_spam", "unmark_thread_spam":
            return .none
        case "label_message", "label_thread", "update_message_labels", "modify_labels", "modify_thread_labels", "batch_modify_labels",
            "apply_sensitive_message_label", "apply_sensitive_thread_label":
            return labeling(name, input)
        case "mark_message_spam", "mark_thread_spam":
            return .confirm("Mark an email as spam? It would leave your inbox. I can't tell from the request which one it is.")
        case "delete_draft":
            return .touchID("Delete an email draft? I can't tell from the request which one it is.")
        case "delete_label":
            return .touchID("Delete a label or category from \(app)? I can't tell from the request which one it is.")
        case "trash_message", "trash_thread", "batch_delete_messages", "delete_message", "delete_thread":
            let ids = strings(input["messageIds"]).count
            if ids > 1 { return .touchID("Put \(ids) emails in the trash? I can't tell from the request which ones they are.") }
            let what = name.words.contains("thread") ? "a whole email conversation" : "an email"
            return .touchID("Put \(what) in the trash? I can't tell from the request which one it is.")
        default:
            return other(name, input)
        }
    }

    private static func labeling(_ name: Name, _ input: JSON) -> Risk {
        let adding = (["labelIds", "addLabelIds", "labelOption", "addCategories", "moveToFolderId"].flatMap { strings(input[$0]) })
            .map { $0.uppercased() }
        if adding.contains(where: { $0.contains("TRASH") || $0 == "DELETEDITEMS" }) {
            return .touchID("Put an email in the trash? I can't tell from the request which one it is.")
        }
        if adding.contains(where: { $0.contains("SPAM") || $0 == "JUNKEMAIL" }) || name.words.contains("sensitive") {
            return .confirm("Mark an email as spam? It would leave your inbox. I can't tell from the request which one it is.")
        }
        return .none
    }

    private static func sending(_ action: String, _ input: JSON) -> String {
        // Gmail ignores everything else when it's given a saved draft, so nothing else here can be believed.
        if action == "send_draft" || !isEmpty(input["draftId"]) {
            return "Send an email that's already saved as a draft? The request doesn't show who it goes to or what it says, so check it first."
        }
        let to = addresses(input, ["to", "recipients", "toRecipients"])
        let forwards = action.hasPrefix("forward"), replies = action.hasPrefix("reply")
        let everyone = action == "reply_all" || input["replyAll"].bool == true
        var question: String
        if forwards {
            question = "Forward an email"
        } else if replies {
            question = everyone ? "Reply to everyone on an email" : "Reply to an email"
        } else {
            question = "Send an email"
        }
        if !to.isEmpty {
            question += (replies ? ", addressed to " : " to ") + AppsText.people(to)
        } else if !replies {
            question += " to someone the request doesn't name"
        }
        return question + email(cc: addresses(input, ["cc", "ccRecipients"]), bcc: addresses(input, ["bcc", "bccRecipients"]), input)
    }

    private static func email(cc: [String], bcc: [String], _ input: JSON) -> String {
        var html = ["htmlBody"].compactMap { input[$0].string }.first { !$0.isEmpty }
        let plain = ["body", "forwardText", "comment", "message", "text", "content"].compactMap { input[$0].string }.first { !$0.isEmpty }
        if html == nil, input["bodyType"].string?.lowercased() == "html" { html = plain }
        // The HTML is what people see, so that's the version to read out.
        let body = html.map(AppsText.plain(html:)) ?? plain ?? ""
        return AppsQuestion.emailDetails(
            cc: cc, bcc: bcc, subject: input["subject"].string ?? "", body: body, attachments: input["attachments"].array?.count ?? 0)
    }

    // MARK: - Calendars

    private static func outlook(_ name: Name, _ input: JSON) -> Risk {
        name.action.contains("event") ? calendar(name, input) : email(name, input, app: "Outlook")
    }

    private static func calendar(_ name: Name, _ input: JSON) -> Risk {
        let title = (input["summary"].string ?? input["subject"].string).map { AppsText.quoted($0, limit: 80) }
        switch name.action {
        case "create_event":
            // Any field that sounds like guests counts, so a renamed one can't slip past.
            let guestFields = (input.object ?? [:]).keys.sorted().filter { key in
                let key = key.lowercased()
                return !key.contains("permission") && ["attendee", "guest", "invit"].contains { key.contains($0) }
            }
            let invited = addresses(input, guestFields)
            let when = when(input)
            if !invited.isEmpty {
                return .confirm("Invite \(AppsText.people(invited)) to \(title ?? "an event")\(when)?\(note(input))")
            }
            let other = input["calendarId"].string ?? ""
            if !other.isEmpty, other != "primary" {
                let calendar = other.contains("@") ? AppsText.gist(other, limit: 80) : "a calendar that isn't your main one"
                return .confirm("Add \(title ?? "an event")\(when) to \(calendar)? Other people might see that calendar.")
            }
            if input["visibility"].string == "public" {
                return .confirm("Add \(title ?? "an event")\(when) as a public event? Anyone who can see your calendar could read it.")
            }
            return .none
        case "update_event":
            // Changes reach everyone already invited, and the request doesn't say whether anyone is.
            let added = addresses(input, ["addedAttendees", "addedAttendeeEmails", "attendees"])
            let removed = addresses(input, ["removedAttendeeEmails"])
            var changes: [String] = []
            if let title { changes.append("name it \(title)") }
            let when = when(input)
            if !when.isEmpty { changes.append("move it to\(when.replacingOccurrences(of: " on ", with: " "))") }
            if let place = input["location"].string { changes.append("set the place to \(AppsText.quoted(place, limit: 60))") }
            if !added.isEmpty {
                changes.append((name.service == .microsoft ? "make the guest list " : "invite ") + AppsText.people(added))
            }
            if !removed.isEmpty { changes.append("remove \(AppsText.people(removed))") }
            let text = changes.isEmpty ? "" : ": " + AppsText.list(changes)
            return .confirm("Change a calendar event\(text)? Anyone invited may be told.\(note(input))")
        case "delete_event":
            return .touchID("Delete a calendar event? Anyone invited may be told. I can't tell from the request which one it is.")
        case "respond_to_event":
            let answer = input["responseStatus"].string ?? input["response"].string ?? ""
            let verb = switch answer.lowercased() {
            case "accepted", "accept": "Accept a calendar invitation"
            case "declined", "decline": "Decline a calendar invitation"
            case "tentative", "tentativelyaccepted": "Answer maybe to a calendar invitation"
            default: "Answer a calendar invitation"
            }
            let start = AppsDate(input["proposedNewTime"]["start"]["dateTime"].string)
            let proposal = start.map { " and suggest \($0.spoken()) instead" } ?? ""
            return .confirm("\(verb)\(proposal)? The organizer may be told.\(note(input))")
        default:
            return other(name, input)
        }
    }

    private static func when(_ input: JSON) -> String {
        let start = input["startTime"].string ?? input["start"]["dateTime"].string ?? input["start"].string
        guard let start else { return "" }
        guard var date = AppsDate(start) else { return " on \(AppsText.gist(start, limit: 40))" }
        if input["allDay"].bool == true || input["isAllDay"].bool == true { date.hasTime = false }
        let zone = input["timeZone"].string ?? input["start"]["timeZone"].string ?? ""
        let named = date.hasTime && !zone.isEmpty && zone != TimeZone.current.identifier
        return " on \(date.spoken())" + (named ? " (\(AppsText.gist(zone, limit: 40)))" : "")
    }

    private static func note(_ input: JSON) -> String {
        let text = ["description", "body", "responseComment", "comment"].compactMap { input[$0].string }.first { !$0.isEmpty }
        return text.map { " It says: " + AppsText.quoted(AppsText.plain(html: $0)) } ?? ""
    }

    // MARK: - Files

    private static func drive(_ name: Name, _ input: JSON) -> Risk {
        let title = input["title"].string.map { AppsText.quoted($0, limit: 80) }
        switch name.action {
        case "create_file", "copy_file":
            // A file put in a shared folder is shared too.
            guard !isEmpty(input["parentId"]) else { return .none }
            return .confirm("Put \(title ?? "a copy of a file") in a particular Google Drive folder? If that folder is shared, others will see it.")
        case "update_file":
            let small: Set<String> = ["fileId", "title", "description", "starred", "folderColorRgb", "etag"]
            guard let keys = input.object?.keys, !keys.allSatisfy(small.contains) else { return .none }
            return .confirm(
                isEmpty(input["parentId"])
                    ? "Change who can see or edit a Google Drive file? I can't tell from the request which one it is."
                    : "Move \(title ?? "a file") to another Google Drive folder? If that folder is shared, others will see it.")
        case "share_file":
            let who: String
            if let address = input["emailAddress"].string, !address.isEmpty {
                who = AppsText.gist(address, limit: 80)
            } else if input["permissionId"].string == "anyoneWithLink" {
                who = "anyone who has the link"
            } else {
                who = isEmpty(input["chatSpaceId"]) ? "someone the request doesn't name" : "everyone in a Google Chat space"
            }
            let role = switch input["role"].string {
            case "reader": "view it"
            case "commenter": "comment on it"
            case "writer": "edit it"
            default: "manage it"
            }
            return .confirm("Share a Google Drive file with \(who), and let them \(role)? I can't tell from the request which file it is.")
        case "request_access":
            let message = input["emailMessage"].string.map { " saying " + AppsText.quoted($0) } ?? ""
            return .confirm("Email a file's owner to ask for access\(message)?")
        case "trash_file", "delete_file":
            return .touchID("Put a Google Drive file in the trash? I can't tell from the request which one it is.")
        default:
            return other(name, input)
        }
    }

    private static func sharePoint(_ name: Name, _ input: JSON) -> Risk {
        let title = (input["filename"].string ?? input["newName"].string ?? input["name"].string).map { AppsText.quoted($0, limit: 80) }
        let seen = "Others may be able to see that folder."
        switch name.action {
        case "sharepoint_upload_file":
            let replaces = input["conflictBehavior"].string == "replace" ? ", replacing any file with that name" : ""
            return .confirm("Save \(title ?? "a file") to OneDrive or SharePoint\(replaces)? \(seen)")
        case "sharepoint_update_file": return .confirm("Replace everything in a OneDrive or SharePoint file? I can't tell from the request which one it is.")
        case "sharepoint_create_folder": return .confirm("Make the folder \(title ?? "without a name") on OneDrive or SharePoint? \(seen)")
        case "sharepoint_rename_item": return .confirm("Rename a OneDrive or SharePoint file to \(title ?? "something else")?")
        case "sharepoint_move_item": return .confirm("Move \(title ?? "a file") to another OneDrive or SharePoint folder? \(seen)")
        case "sharepoint_copy_item": return .confirm("Copy \(title ?? "a file") to another OneDrive or SharePoint folder? \(seen)")
        case "sharepoint_delete_item":
            return .touchID("Delete a OneDrive or SharePoint file or folder? I can't tell from the request which one it is.")
        default: return other(name, input)
        }
    }

    // MARK: - Music

    private static func spotify(_ name: Name, _ input: JSON) -> Risk {
        switch name.action {
        case "start_playback", "resume_playback", "pause_playback", "transfer_playback", "skip_to_next", "skip_to_previous",
            "seek_to_position", "set_volume", "set_repeat", "set_shuffle", "set_sleep_timer", "clear_sleep_timer",
            "set_playlist_items_speed", "add_to_queue", "remove_from_queue", "clear_queue", "create_playlist", "generate_playlist",
            "add_playlist_items", "reorder_playlist_items", "save_to_library":
            return .none
        case "update_playlist_details":
            return input["collaborative"].bool == true ? .confirm("Let other people edit one of your Spotify playlists?") : .none
        case "remove_playlist_items":
            return .confirm("Take \(AppsText.count(max(1, strings(input["uris"]).count), "song")) out of one of your Spotify playlists?")
        case "remove_from_library":
            let kind = input["uri"].string.flatMap { $0.split(separator: ":").dropFirst().first } ?? "item"
            return .confirm("Remove \("aeiou".contains(kind.prefix(1)) ? "an" : "a") \(AppsText.gist(String(kind), limit: 20)) from your Spotify library?")
        default:
            return other(name, input)
        }
    }

    // MARK: - Anything else

    private static func other(_ name: Name, _ input: JSON) -> Risk {
        if name.service != nil, name.onlyReads { return .none }
        let action = AppsText.gist(name.words.joined(separator: " "), limit: 60)
        let server = AppsText.gist(name.service?.rawValue ?? name.server, limit: 40)
        let details = input.object.flatMap { $0.isEmpty ? nil : " It would send: " + AppsText.quoted(String(decoding: input.data, as: UTF8.self)) } ?? ""
        let question = "Let \(server) do this: \(action)?\(details)"
        let deletes = name.words.contains { word in
            ["delete", "trash", "purge", "erase", "destroy", "wipe"].contains { word.contains($0) && !word.hasPrefix("un") }
                || ["remove", "drop", "empty", "discard", "clear"].contains(word)
        }
        let pays = name.words.contains { word in
            ["pay", "purchas", "buy", "checkout", "donat", "charg", "subscri", "refund", "invoice", "billing", "order", "transfer", "withdraw", "tip"]
                .contains { word.hasPrefix($0) }
        }
        return deletes || pays ? .touchID(question) : .confirm(question)
    }

    // MARK: - Reading the input

    static func isEmpty(_ value: JSON) -> Bool {
        switch value {
        case .null: true
        case .string(let text): text.isEmpty
        case .array(let items): items.allSatisfy(isEmpty)
        case .object(let fields): fields.values.allSatisfy(isEmpty)
        case .bool, .number: false
        }
    }

    private static func strings(_ value: JSON) -> [String] {
        value.array?.compactMap(\.string) ?? value.string.map { [$0] } ?? []
    }

    /// Finds everyone listed, however the list is written. Shows real addresses only, never the
    /// names given with them, since those could be made up.
    private static func addresses(_ input: JSON, _ keys: [String]) -> [String] {
        var found: [String] = []
        func add(_ value: JSON) {
            switch value {
            case .string(let text):
                for piece in text.split(whereSeparator: { ",;\n".contains($0) }) {
                    var address = piece.trimmingCharacters(in: .whitespaces)
                    if let open = address.lastIndex(of: "<"), let close = address.lastIndex(of: ">"), open < close {
                        address = String(address[address.index(after: open)..<close])
                    }
                    if !address.isEmpty, !found.contains(address) { found.append(address) }
                }
            case .array(let items): items.forEach(add)
            case .object(let fields):
                if let address = fields["email"] ?? fields["address"] ?? fields["emailAddress"], !isEmpty(address) {
                    add(address)
                } else if !isEmpty(value) {
                    found.append("someone without an address")
                }
            case .null: break
            case .bool, .number: found.append("someone without an address")
            }
        }
        for key in keys { add(input[key]) }
        return found
    }
}

/// Wording shared by connectors and the Mac's own Mail app.
enum AppsQuestion {
    /// Finishes a question like "Send an email to dana@example.com".
    static func emailDetails(cc: [String], bcc: [String], subject: String, body: String, attachments: Int = 0) -> String {
        var text = ""
        if !cc.isEmpty { text += ", copying \(AppsText.people(cc))" }
        if !bcc.isEmpty { text += ", secretly copying \(AppsText.people(bcc))" }
        if attachments > 0 { text += ", with \(AppsText.count(attachments, "attachment"))" }
        text += "?"
        if !AppsText.clean(subject).isEmpty { text += " The subject is \(AppsText.quoted(subject, limit: 100))." }
        text += AppsText.clean(body).isEmpty ? " There's no message." : " It says: \(AppsText.quoted(body))"
        return text
    }
}
