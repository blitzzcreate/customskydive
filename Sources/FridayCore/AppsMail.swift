import Foundation

/// Tools for the Mac's Mail app, across every account set up in it.
public enum AppsMail {
    struct Account: Equatable, Sendable { var name: String, fullName: String, addresses: [String] }

    /// Picks the address to send from, or explains the choices when it isn't clear.
    static func sender(_ requested: String?, accounts: [Account]) throws -> (address: String, display: String) {
        let all = accounts.flatMap { account in account.addresses.map { (account, $0) } }
        guard !all.isEmpty else { throw AppsError("There are no email accounts set up in Mail.") }
        var matches = all
        if let requested {
            let wanted = AppsText.folded(requested)
            matches = all.filter { AppsText.folded($0.1) == wanted }
            if matches.isEmpty { matches = all.filter { AppsText.folded($0.0.name) == wanted } }
        }
        guard matches.count == 1, let match = matches.first else {
            let choices = all.map { "\($0.1) (\($0.0.name))" }.joined(separator: ", ")
            throw AppsError("it isn't clear which account to send from. Ask the user, then pass one of these as \"from\": \(choices)")
        }
        return (match.1, match.0.fullName.isEmpty ? match.1 : "\(match.0.fullName) <\(match.1)>")
    }

    struct Message: Equatable, Sendable {
        var id: String, account: String
        var received: Date?
        var unread: Bool, sender: String, subject: String, preview: String
    }

    /// Newest first across all accounts. Accounts that couldn't be read are named separately.
    static func inbox(_ rows: [[String]], limit: Int) -> (messages: [Message], failed: [String]) {
        var messages: [Message] = [], failed: [String] = []
        for row in rows {
            if row.first == "error", row.count > 1 { failed.append(row[1]) }
            guard row.first == "message", row.count >= 9 else { continue }
            messages.append(
                Message(
                    id: "\(row[2])/\(row[3])", account: row[1], received: AppsScript.date(row[4]), unread: row[5] == "false",
                    sender: AppsText.clean(row[6]), subject: AppsText.clean(row[7]), preview: AppsText.gist(row[8], limit: 240)))
        }
        messages.sort { ($0.received ?? .distantPast) > ($1.received ?? .distantPast) }
        return (Array(messages.prefix(limit)), failed)
    }

    private static func accounts(_ host: AppsHost) async throws -> [Account] {
        try await host.run(.mail, accountsScript).compactMap { row in
            row.count >= 3 ? Account(name: row[0], fullName: row[1], addresses: row[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) : nil
        }
    }

    public static func tools(_ host: AppsHost) -> [Tool] {
        let messageFields: [String: JSON] = [
            "to": .textList("Email addresses. Use contacts_find first if you only have a name."),
            "cc": .textList("Addresses to copy."), "bcc": .textList("Addresses to copy secretly."),
            "subject": .field("string", "The subject."), "body": .field("string", "Plain text, with blank lines between paragraphs."),
            "from": .field("string", "The user's address or account name to send from. Leave out if they didn't say."),
        ]

        @Sendable func compose(_ input: JSON, sending: Bool) async throws -> AppsPlan {
            let to = input.texts("to"), cc = input.texts("cc"), bcc = input.texts("bcc")
            let subject = input["subject"].string ?? "", body = input["body"].string ?? ""
            if let bad = (to + cc + bcc).first(where: { !AppsText.isEmail($0) }) {
                throw AppsError("\"\(AppsText.gist(bad, limit: 80))\" isn't an email address. Look it up with contacts_find or ask the user.")
            }
            if sending, to.isEmpty { throw AppsError("the email needs someone to go to.") }
            let from = try sender(input.text("from"), accounts: await accounts(host))
            let question = "Send an email from \(from.address) to \(AppsText.people(to))"
                + AppsQuestion.emailDetails(cc: cc, bcc: bcc, subject: subject, body: body)
            return AppsPlan(risk: sending ? .confirm(question) : .none) {
                _ = try await host.run(
                    .mail, composeScript,
                    [sending ? "send" : "draft", from.display, subject, body] + [to, cc, bcc].map { $0.joined(separator: "\n") })
                return .text(sending ? "Mail is sending it from \(from.address)." : "The draft from \(from.address) is open in Mail. Nothing was sent.")
            }
        }

        return [
            Tool(
                "mail_inbox",
                "Lists recent emails from every inbox in the Mac's Mail app, newest first, with ids for mail_read. Use when the user asks about email and no email connector covers that account.",
                properties: [
                    "unread_only": .field("boolean", "Only unread ones, from the latest 200 in each inbox."),
                    "limit": .field("integer", "How many, up to 50. Usually 10."),
                ]
            ) { input in
                let limit = min(50, max(1, input["limit"].int ?? 10))
                let rows = try await host.run(.mail, inboxScript, [String(limit), input["unread_only"].bool == true ? "unread" : "all"])
                let (messages, failed) = inbox(rows, limit: limit)
                var lines = messages.map { message in
                    let when = message.received.map { AppsDate(date: $0, hasTime: true).spoken() } ?? "unknown time"
                    return "[\(message.id)] \(message.unread ? "UNREAD " : "")\(when), \(message.account)\nFrom: \(message.sender)\nSubject: \(message.subject)\n\(message.preview)"
                }
                lines.insert(messages.isEmpty ? "No emails to show." : AppsText.outside, at: 0)
                if !failed.isEmpty { lines.append("Couldn't read: \(AppsText.list(failed)).") }
                return .text(lines.joined(separator: "\n\n"))
            },
            Tool(
                "mail_read", "Reads one email in full, using an id from mail_inbox. It stays marked as it was.",
                properties: ["id": .field("string", "The id from mail_inbox.")], required: ["id"]
            ) { input in
                let parts = (input["id"].string ?? "").split(separator: "/").map(String.init)
                guard parts.count == 2, Int(parts[1]) != nil else { return .error("Use an id from mail_inbox.") }
                guard let row = try await host.run(.mail, readScript, parts).first, row.count >= 8 else { return .error("Mail couldn't find that email.") }
                let when = AppsScript.date(row[2]).map { AppsDate(date: $0, hasTime: true).spoken() } ?? "unknown time"
                var text = "\(AppsText.outside)\n\nFrom: \(row[0])\nReply to: \(row[1])\nReceived: \(when)\nTo: \(row[3])\n"
                if !row[4].isEmpty { text += "Copied: \(row[4])\n" }
                if !row[6].isEmpty { text += "Attachments: \(row[6])\n" }
                return .text(text + "Subject: \(row[5])\n\n" + row[7...].joined(separator: " "))
            },
            .planned(
                "mail_draft",
                "Writes an email in the Mac's Mail app and leaves it open for the user to check. Doesn't send it.",
                properties: messageFields, required: ["subject", "body"]
            ) { try await compose($0, sending: false) },
            .planned(
                "mail_send",
                "Sends a new email from the Mac's Mail app. Friday asks the user first, so don't ask yourself. Write a step above casual: friendly, clear and polished. It can't thread a reply; for that, use an email connector.",
                properties: messageFields, required: ["to", "subject", "body"]
            ) { try await compose($0, sending: true) },
        ]
    }

    // MARK: - Scripts

    private static let accountsScript = AppsScript.helpers + """
        on run argv
            set outText to ""
            tell application id "com.apple.mail"
                repeat with oneAccount in every account
                    try
                        if enabled of oneAccount then
                            set accountAddresses to email addresses of oneAccount
                            if accountAddresses is missing value then set accountAddresses to {}
                            set ownerName to full name of oneAccount
                            if ownerName is missing value then set ownerName to ""
                            set outText to outText & (name of oneAccount) & fieldMark & ownerName & fieldMark & my joined(accountAddresses, ",") & rowMark
                        end if
                    end try
                end repeat
            end tell
            return outText
        end run
        """

    /// Only looks at the newest 200 in each inbox, because searching a big one takes minutes.
    private static let inboxScript = AppsScript.helpers + """
        on run argv
            set wantedCount to (item 1 of argv) as integer
            set unreadOnly to (item 2 of argv) is "unread"
            set outText to ""
            tell application id "com.apple.mail"
                repeat with oneAccount in every account
                    set accountName to name of oneAccount
                    try
                        if enabled of oneAccount then
                            set accountID to id of oneAccount
                            set theBox to mailbox "INBOX" of oneAccount
                            set lastIndex to count of messages of theBox
                            if lastIndex > 200 then set lastIndex to 200
                            if lastIndex > 0 then
                                set readFlags to read status of messages 1 thru lastIndex of theBox
                                set takenCount to 0
                                repeat with i from 1 to lastIndex
                                    if takenCount is wantedCount then exit repeat
                                    if (not unreadOnly) or (item i of readFlags is false) then
                                        set oneMessage to message i of theBox
                                        set previewText to ""
                                        try
                                            set previewText to (content of oneMessage) as text
                                            if length of previewText > 600 then set previewText to text 1 thru 600 of previewText
                                        end try
                                        set outText to outText & "message" & fieldMark & accountName & fieldMark & accountID & fieldMark & ((id of oneMessage) as text) & fieldMark & my stamp(date received of oneMessage) & fieldMark & ((item i of readFlags) as text) & fieldMark & (sender of oneMessage) & fieldMark & (subject of oneMessage) & fieldMark & previewText & rowMark
                                        set takenCount to takenCount + 1
                                    end if
                                end repeat
                            end if
                        end if
                    on error errorText number errorCode
                        if errorCode is -1743 or errorCode is -1744 or errorCode is -128 then error errorText number errorCode
                        set outText to outText & "error" & fieldMark & accountName & rowMark
                    end try
                end repeat
            end tell
            return outText
        end run
        """

    private static let readScript = AppsScript.helpers + """
        on run argv
            set accountID to item 1 of argv
            set messageID to (item 2 of argv) as integer
            tell application id "com.apple.mail"
                set theBox to mailbox "INBOX" of (first account whose id is accountID)
                set oneMessage to first message of theBox whose id is messageID
                set bodyText to ""
                try
                    set bodyText to (content of oneMessage) as text
                    if length of bodyText > 20000 then set bodyText to (text 1 thru 20000 of bodyText) & " [cut off here]"
                end try
                set fileNames to {}
                try
                    set fileNames to name of every mail attachment of oneMessage
                end try
                return (sender of oneMessage) & fieldMark & (reply to of oneMessage) & fieldMark & my stamp(date received of oneMessage) & fieldMark & my joined(address of every to recipient of oneMessage, ", ") & fieldMark & my joined(address of every cc recipient of oneMessage, ", ") & fieldMark & (subject of oneMessage) & fieldMark & my joined(fileNames, ", ") & fieldMark & bodyText
            end tell
        end run
        """

    private static let composeScript = """
        on run argv
            set sendNow to (item 1 of argv) is "send"
            set theSender to item 2 of argv
            set theSubject to item 3 of argv
            set theBody to item 4 of argv
            set toList to paragraphs of (item 5 of argv)
            set ccList to paragraphs of (item 6 of argv)
            set bccList to paragraphs of (item 7 of argv)
            tell application id "com.apple.mail"
                set newMessage to make new outgoing message with properties {subject:theSubject, content:theBody, visible:(not sendNow)}
                tell newMessage
                    set sender to theSender
                    repeat with oneAddress in toList
                        if (length of oneAddress) > 0 then make new to recipient at end of to recipients with properties {address:(contents of oneAddress)}
                    end repeat
                    repeat with oneAddress in ccList
                        if (length of oneAddress) > 0 then make new cc recipient at end of cc recipients with properties {address:(contents of oneAddress)}
                    end repeat
                    repeat with oneAddress in bccList
                        if (length of oneAddress) > 0 then make new bcc recipient at end of bcc recipients with properties {address:(contents of oneAddress)}
                    end repeat
                end tell
                if sendNow then
                    if (send newMessage) is false then error "It wouldn't send."
                end if
            end tell
            return "done"
        end run
        """
}
