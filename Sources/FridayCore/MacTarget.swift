import Foundation

/// What a click or keystroke would land on, read from the screen just before acting.
public struct MacTarget: Equatable, Sendable {
    public var appName: String
    public var bundleID: String?
    /// True for Friday's own windows, however they're reached.
    public var isFriday = false
    /// Accessibility role, such as AXButton. Empty when nothing could be identified.
    public var role: String
    public var subrole = ""
    /// Everything the control is called: title, description and the text inside it.
    public var labels: [String]
    public var value: String?
    public var isEditable = false
    public var windowTitle: String?
    /// Whether it's inside a web page, including apps built on web pages.
    public var isWeb = false
    public var pageURL: String?
    public var pageTitle: String?
    /// The words in the dialog around it, if it's in one.
    public var dialogText: String?
    /// The button Return would press in this window.
    public var defaultButton: String?
    /// What's typed in the focused field of the same window.
    public var draft: String?

    public init(appName: String, bundleID: String?, role: String = "", labels: [String] = []) {
        self.appName = appName
        self.bundleID = bundleID
        self.role = role
        self.labels = labels.filter { !$0.isEmpty }
    }

    public var isText: Bool {
        isEditable || ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField"].contains(role)
    }
    var isSearch: Bool {
        role == "AXSearchField" || subrole == "AXSearchField"
            || (isText && labels.contains { MacText.words($0).contains("search") })
    }
    /// Passwords, card numbers and codes. Their contents are never repeated.
    public var isSecret: Bool { MacTarget.isSecret(role: role, subrole: subrole, labels: labels) }

    static func isSecret(role: String, subrole: String, labels: [String]) -> Bool {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return true }
        guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) else { return false }
        return labels.contains { label in
            let words = MacText.words(label)
            guard words.count <= 8, !words.contains("search") else { return false }
            return secretPhrases.contains { words.containsRun($0) }
        }
    }
    private static let secretPhrases = [
        "password", "passcode", "passphrase", "pin", "cvv", "cvc", "security code", "card number", "credit card",
        "debit card", "account number", "routing number", "social security", "ssn", "verification code", "one time code",
        "recovery key", "secret key", "private key", "api key",
    ].map { $0.split(separator: " ").map(String.init) }

    var host: String? { pageURL.flatMap { URLComponents(string: $0)?.host?.lowercased() } }

    /// " in Mail, in the window "Lunch"" or " in Safari, on example.com".
    var place: String {
        var text = " in \(MacText.short(appName, limit: 30))"
        if let host { text += ", on \(host)" }
        else if let windowTitle, !windowTitle.isEmpty, windowTitle != appName { text += ", in the window \(MacText.quoted(windowTitle, limit: 50))" }
        return text
    }
}

extension [String] {
    /// Whether these words appear next to each other, in order.
    func containsRun(_ run: [String]) -> Bool {
        guard !run.isEmpty, count >= run.count else { return false }
        return (0...(count - run.count)).contains { Array(self[$0..<($0 + run.count)]) == run }
    }
}

/// Which apps and pages need particular care.
public enum MacApps {
    public static let friday = "local.friday.assistant"
    static let finder = "com.apple.finder"

    private static let commandApps = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
        "com.termius", "com.apple.scripteditor2", "com.apple.automator",
    ]
    private static let launchers = ["com.apple.spotlight", "com.raycast.", "com.runningwithcrayons.alfred"]
    private static let codeEditors = ["com.microsoft.vscode", "com.todesktop.", "com.jetbrains.", "dev.zed.", "com.exafunction.", "com.google.android.studio", "com.google.antigravity"]
    /// Sign-in, permission and security prompts that macOS shows.
    private static let guards = [
        "com.apple.securityagent", "com.apple.localauthentication", "com.apple.usernotificationcenter", "com.apple.accessibility.universalaccessauthwarn",
        "com.apple.coreservices.uiagent", "com.apple.coreservicesuiagent", "com.apple.authkit", "com.apple.authenticationservices",
        "com.apple.loginwindow", "com.apple.tcc", "com.apple.security.", "com.apple.settings.privacysecurity", "com.apple.replayd",
    ]
    private static let passwordApps = ["com.apple.passwords", "com.apple.keychainaccess", "com.1password.", "com.agilebits.", "com.bitwarden.", "com.lastpass.", "com.dashlane."]
    private static let browsers = [
        "com.apple.safari", "com.google.chrome", "org.chromium.", "com.brave.", "com.microsoft.edgemac", "org.mozilla.",
        "company.thebrowser.", "com.operasoftware.", "com.vivaldi.", "com.openai.atlas", "ai.perplexity.comet", "com.duckduckgo.", "app.zen-browser.", "com.kagi.",
    ]
    private static let mailApps = ["com.apple.mail", "com.microsoft.outlook", "com.readdle.sparkdesktop", "com.readdle.smartemail", "com.superhuman.", "com.mimestream.", "org.mozilla.thunderbird", "it.bloop.airmail"]
    private static let chatApps = [
        "com.apple.mobilesms", "com.tinyspeck.", "com.hnc.discord", "net.whatsapp.", "ru.keepcoder.telegram", "org.telegram.", "com.microsoft.teams",
        "org.whispersystems.", "com.facebook.archon", "us.zoom.", "com.google.chat", "com.skype.", "im.riot.", "com.tencent.xinwechat", "jp.naver.line", "com.viber.", "com.beeper.", "com.automattic.beeper",
    ]
    private static let mailHosts = ["mail.google.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com", "outlook.cloud.microsoft", "mail.yahoo.com", "mail.proton.me", "app.fastmail.com"]
    private static let chatHosts = [
        "messages.google.com", "chat.google.com", "whatsapp.com", "discord.com", "slack.com", "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft",
        "messenger.com", "facebook.com", "instagram.com", "x.com", "twitter.com", "threads.net", "threads.com", "bsky.app", "linkedin.com", "telegram.org", "reddit.com",
        "tiktok.com", "snapchat.com",
    ]

    private static func matches(_ id: String?, _ list: [String]) -> Bool {
        guard let id = id?.lowercased() else { return false }
        return list.contains { id.hasPrefix($0) }
    }
    private static func matches(host: String?, _ list: [String]) -> Bool {
        guard let host else { return false }
        return list.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Terminals and script editors, where typing means running commands.
    public static func runsCommands(_ id: String?) -> Bool { matches(id, commandApps) }
    static func isLauncher(_ id: String?) -> Bool { matches(id, launchers) }
    static func isCodeEditor(_ id: String?) -> Bool { matches(id, codeEditors) }
    static func isGuard(_ id: String?) -> Bool { matches(id, guards) }
    static func holdsPasswords(_ id: String?) -> Bool { matches(id, passwordApps) }
    public static func isBrowser(_ id: String?) -> Bool { matches(id, browsers) }
    static func isMail(_ target: MacTarget) -> Bool { matches(target.bundleID, mailApps) || matches(host: target.host, mailHosts) }
    static func isChat(_ target: MacTarget) -> Bool { matches(target.bundleID, chatApps) || matches(host: target.host, chatHosts) }
    static func isSettings(_ id: String?) -> Bool { matches(id, ["com.apple.systempreferences", "com.apple.settings."]) }

    /// Quitting these would break the Mac or stop Friday.
    public static func mayQuit(_ id: String?) -> Bool {
        id?.lowercased() != friday && !isGuard(id) && !["com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.controlcenter"].contains(id?.lowercased() ?? "")
    }

    /// The app someone means by a spoken name. Prefers an exact match, then the shortest close one.
    public static func best(_ spoken: String, in names: [String]) -> String? {
        func plain(_ text: String) -> String { MacText.words(text.hasSuffix(".app") ? String(text.dropLast(4)) : text).joined(separator: " ") }
        let nicknames = ["vs code": "visual studio code", "vscode": "visual studio code", "settings": "system settings", "system preferences": "system settings", "imessage": "messages", "app store": "app store"]
        let asked = plain(spoken)
        let wanted = nicknames[asked] ?? asked
        guard !wanted.isEmpty else { return nil }
        if let exact = names.first(where: { plain($0) == wanted }) { return exact }
        let words = wanted.split(separator: " ").map(String.init)
        return names.filter { plain($0).split(separator: " ").map(String.init).containsRun(words) }
            .min { ($0.count, $0) < ($1.count, $1) }
    }
}
