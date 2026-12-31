import Foundation

public struct AppsContact: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var label: String, value: String
        public init(label: String, value: String) { self.label = label; self.value = value }
    }
    public var name: String
    public var nickname: String
    public var phones: [Entry]
    public var emails: [Entry]
    public init(name: String, nickname: String = "", phones: [Entry] = [], emails: [Entry] = []) {
        self.name = name
        self.nickname = nickname
        self.phones = phones
        self.emails = emails
    }
}

/// Sending texts, and looking people up.
public enum AppsMessages {
    struct Recipient: Equatable, Sendable {
        var name: String?
        var handle: String
    }

    static func isPhone(_ text: String) -> Bool {
        text.range(of: #"^\+?[\d\s().\-]{3,24}$"#, options: .regularExpression) != nil && digits(text).count >= 3
    }
    private static func digits(_ text: String) -> String { text.filter { $0.isASCII && $0.isNumber } }

    /// Same number, whether or not the country code is there.
    static func sameNumber(_ a: String, _ b: String) -> Bool {
        let a = digits(a), b = digits(b)
        return a == b || (min(a.count, b.count) >= 10 && a.suffix(10) == b.suffix(10))
    }

    /// Works out exactly who gets a text. Never guesses between two people or two numbers.
    static func recipient(_ query: String, contacts: [AppsContact]) throws -> Recipient {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPhone(query) {
            let owners = contacts.filter { $0.phones.contains { sameNumber($0.value, query) } }
            return Recipient(name: owners.count == 1 ? owners[0].name : nil, handle: query)
        }
        if AppsText.isEmail(query) {
            let owners = contacts.filter { $0.emails.contains { AppsText.folded($0.value) == AppsText.folded(query) } }
            return Recipient(name: owners.count == 1 ? owners[0].name : nil, handle: query)
        }
        let wanted = AppsText.folded(query)
        var people = contacts.filter { AppsText.folded($0.name) == wanted || AppsText.folded($0.nickname) == wanted }
        if people.isEmpty { people = contacts }
        guard let person = people.first else {
            throw AppsError("there's nobody called \(AppsText.gist(query, limit: 60)) in Contacts. Ask the user for the number.")
        }
        guard people.count == 1 else {
            throw AppsError("more than one person matches. Ask the user which one, then pass the number: \(people.prefix(8).map(describe).joined(separator: "; "))")
        }
        let mobiles = person.phones.filter { entry in ["mobile", "iphone"].contains { entry.label.lowercased().contains($0) } }
        let options = mobiles.count == 1 ? mobiles : person.phones.isEmpty ? person.emails : person.phones
        guard let only = options.first else { throw AppsError("\(person.name) has no phone number or email in Contacts.") }
        guard options.allSatisfy({ $0.value == only.value || (isPhone(only.value) && sameNumber($0.value, only.value)) }) else {
            throw AppsError("\(person.name) has more than one number. Ask the user which one, then pass it: \(describe(person))")
        }
        return Recipient(name: person.name, handle: only.value)
    }

    /// Whether someone fits some text: every word starts a word of their name, or it's their number or email.
    public static func matches(_ contact: AppsContact, _ query: String) -> Bool {
        if isPhone(query) { return contact.phones.contains { sameNumber($0.value, query) } }
        if AppsText.isEmail(query.trimmingCharacters(in: .whitespaces)) {
            return contact.emails.contains { AppsText.folded($0.value) == AppsText.folded(query) }
        }
        let names = AppsText.folded(contact.name + " " + contact.nickname).split(separator: " ")
        let words = AppsText.folded(query).split(separator: " ")
        return !words.isEmpty && words.allSatisfy { word in names.contains { $0.hasPrefix(word) } }
    }

    static func describe(_ contact: AppsContact) -> String {
        let entries = (contact.phones + contact.emails).map { $0.label.isEmpty ? $0.value : "\($0.value) (\($0.label))" }
        return contact.name + ": " + (entries.isEmpty ? "no number or email" : entries.joined(separator: ", "))
    }

    /// - Parameter contacts: Everyone whose name, number or email matches some text.
    public static func tools(_ host: AppsHost, contacts: @escaping @Sendable (String) async throws -> [AppsContact]) -> [Tool] {
        [
            Tool(
                "contacts_find", "Looks someone up in the Mac's Contacts by name. Returns their phone numbers and email addresses.",
                properties: ["name": .field("string", "All or part of a name.")], required: ["name"]
            ) { input in
                let found = try await contacts(input["name"].string ?? "")
                return .text(found.isEmpty ? "Nobody by that name is in Contacts." : found.prefix(20).map(describe).joined(separator: "\n"))
            },
            .planned(
                "message_send",
                "Sends a text with the Mac's Messages app. Friday reads it back and asks the user first, so don't ask yourself. It can't read messages or tell whether one was delivered.",
                properties: [
                    "to": .field("string", "A name from Contacts, a phone number, or an Apple Account email."),
                    "text": .field("string", "The message."),
                    "service": .choice(["iMessage", "SMS"], "Usually iMessage. Use SMS only for people without an iPhone; it needs Text Message Forwarding."),
                ], required: ["to", "text"]
            ) { input in
                guard let text = input.text("text"), let to = input.text("to") else { throw AppsError("the message is empty.") }
                let found: [AppsContact]
                do { found = try await contacts(to) } catch {
                    // A plain number still works without Contacts.
                    guard isPhone(to) || AppsText.isEmail(to) else { throw error }
                    found = []
                }
                let recipient = try recipient(to, contacts: found)
                let service = input["service"].string == "SMS" ? "SMS" : "iMessage"
                let handle = isPhone(recipient.handle) ? recipient.handle.filter { $0 == "+" || ($0.isASCII && $0.isNumber) } : recipient.handle
                let who = recipient.name.map { "\(AppsText.gist($0, limit: 60)) at \(recipient.handle)" } ?? "\(recipient.handle), who isn't in your contacts"
                return AppsPlan(risk: .confirm("Text \(who)\(service == "SMS" ? ", as an SMS" : "")? It says: \(AppsText.quoted(text))")) {
                    _ = try await host.run(.messages, sendScript, [handle, text, service])
                    return .text("Handed to Messages for \(recipient.name ?? recipient.handle). Delivery can't be checked from here.")
                }
            },
        ]
    }

    private static let sendScript = """
        on run argv
            set theHandle to item 1 of argv
            set theText to item 2 of argv
            set useSMS to (item 3 of argv) is "SMS"
            tell application id "com.apple.MobileSMS"
                if useSMS then
                    set matchingAccounts to every account whose service type is SMS
                    if (count of matchingAccounts) is 0 then error "Text Message Forwarding isn't on. Turn it on in Settings on your iPhone, under Messages"
                else
                    set matchingAccounts to every account whose service type is iMessage
                    if (count of matchingAccounts) is 0 then error "You aren't signed in to iMessage"
                end if
                send theText to participant theHandle of (item 1 of matchingAccounts)
            end tell
            return "done"
        end run
        """
}
