import Foundation

/// Decides what a control does from what it's called.
enum MacLabel {
    enum Meaning: Int, Comparable {
        case harmless, confirm, touchID, never
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }
    enum Kind {
        /// Buttons and menu items. A risky word anywhere counts.
        case control
        /// Links, and text or pictures on web pages that may act as buttons. Only short labels that start with the risky word count,
        /// so "How to delete your account" is just something to read.
        case content
    }

    private static func phrases(_ list: String) -> [[String]] {
        list.split(separator: ",").map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
    }

    private static let never = phrases("empty trash, empty the trash, empty bin, empty the bin, delete immediately, securely empty")
    private static let touchID = phrases(
        """
        delete, erase, remove, uninstall, wipe, factory reset, deactivate, close account, close my account, format disk, move to trash, move to bin,
        move to the trash, move to the bin, buy, purchase, pay, place order, place your order, place my order, order now, complete order, complete purchase,
        submit order, confirm order, confirm payment, submit payment, make payment, subscribe, transfer, send money, request money, withdraw, wire, donate, checkout now,
        place bid, bid now, start trial, start free trial, start my free trial, upgrade now, rent, show password, show passwords,
        reveal password, view password, copy password, export passwords, change password, reset password, clear browsing data, turn off filevault
        """)
    private static let confirm = phrases(
        """
        send, post, submit, reply, publish, share, tweet, repost, retweet, invite, confirm, accept, decline, reject, approve,
        agree, authorize, authorise, allow, grant, install, update now, apply now, unsubscribe, replace,
        discard, dont save, revert, clear history, clear all, clear data, checkout, check out,
        shut down, restart, log out, sign out, force quit, cancel order, cancel subscription, cancel membership, cancel plan, cancel booking, end call
        """)
    /// Too common inside harmless labels, like Get Info or Sign In, so these only count alone.
    private static let confirmAlone: Set = [
        "get", "sign", "block", "report", "run", "schedule", "call", "facetime", "comment", "upgrade", "reset", "book", "reserve", "vote", "merge", "deploy", "register", "enroll",
    ]
    /// These open something to look at or write in; nothing is sent yet.
    private static let openers: Set = [
        "view", "see", "show", "open", "read", "learn", "about", "new", "compose", "write", "edit", "search", "find", "filter", "sort", "hide",
        "expand", "collapse", "go", "copy", "undo", "previous", "jump",
    ]
    private static let harmless: Set = [
        "cancel", "close", "no", "no thanks", "not now", "maybe later", "back", "go back", "dismiss", "never mind", "keep", "dont allow", "deny",
        "dont send", "dont delete", "dont remove", "undo", "undo send", "accept cookies", "accept all cookies", "accept all", "reject all", "reject all cookies",
        "allow all cookies", "remove formatting", "remove filter", "remove filters", "clear formatting", "clear search", "clear all filters", "send to back", "send backward",
    ]
    private static let vague: Set = [
        "ok", "okay", "yes", "continue", "confirm", "proceed", "next", "done", "finish", "apply", "accept", "agree", "i agree", "go", "allow", "got it", "im sure", "yes im sure", "yes continue",
    ]

    /// Labels that only make sense with what's around them, like OK.
    static func isVague(_ label: String) -> Bool { vague.contains(MacText.words(label).joined(separator: " ")) }

    static func isHarmless(_ label: String) -> Bool { harmless.contains(MacText.words(label).joined(separator: " ")) }

    /// False for empty labels, symbols, and lettering that could be imitating English words.
    static func isReadable(_ label: String) -> Bool {
        let letters = MacText.words(label).joined()
        return !letters.isEmpty && letters.unicodeScalars.allSatisfy { !$0.properties.isAlphabetic || $0.value < 0x250 }
    }

    static func meaning(of label: String, as kind: Kind, inMail: Bool = false) -> Meaning {
        let words = MacText.words(label)
        guard !words.isEmpty, !harmless.contains(words.joined(separator: " ")) else { return .harmless }
        func has(_ list: [[String]]) -> Bool {
            switch kind {
            case .control: list.contains { words.containsRun($0) }
            case .content: list.contains { words.starts(with: $0) && words.count <= max(3, $0.count + 1) }
            }
        }
        if has(never) { return .never }
        if has(touchID) { return .touchID }
        if kind == .control {
            if words == ["trash"] || words == ["bin"] { return .touchID }
            // App Store buttons show just the price.
            if label.range(of: #"[$£€¥]\s?\d|\d\s?[£€]"#, options: .regularExpression) != nil { return .touchID }
        }
        // In mail, these only start a draft. Sending it is checked separately.
        if inMail, ["reply", "forward"].contains(words[0]), words.count <= 3, !words.contains("send") { return .harmless }
        if words.count == 1, confirmAlone.contains(words[0]) { return .confirm }
        if has(confirm), !openers.contains(words[0]) || words.contains("and") { return .confirm }
        return .harmless
    }

    /// How serious a dialog is, going by its words. For judging its OK button.
    static func meaning(ofDialog text: String) -> Meaning {
        let words = MacText.words(String(text.prefix(2_000)))
        if never.contains(where: words.containsRun) { return .never }
        let serious = touchID + phrases("deleted, erased, removed, permanently, cant be undone, cannot be undone, charged, payment, purchased")
        if serious.contains(where: words.containsRun) { return .touchID }
        return confirm.contains(where: words.containsRun) ? .confirm : .harmless
    }
}
