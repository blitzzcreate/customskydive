import Foundation

/// Decides when to ask before acting on the Mac, from what the action would really land on.
/// Everything on screen is untrusted, so a page can't talk its way past these.
public enum MacRisk {
    static let useTrash = "use trash_files instead, so the user sees exactly which files are going"

    /// The more careful of two risks.
    public static func stricter(_ first: Risk, _ second: Risk) -> Risk { first.or(second) }

    // MARK: - Places to stay out of

    /// Why Friday must never act on this, or nil. For any part of Friday that clicks, types or runs scripts in other apps.
    public static func unsafeReason(for target: MacTarget) -> String? {
        if target.isFriday || target.bundleID?.lowercased() == MacApps.friday {
            return "Friday's own windows and approval buttons are only for the user"
        }
        if MacApps.isGuard(target.bundleID) || isPermissionPrompt(target) {
            return "security and permission prompts are only for the user. Ask them to answer it themselves"
        }
        if MacApps.isSettings(target.bundleID), let title = target.windowTitle.map({ MacText.words($0).joined(separator: " ") }),
            privacyPanes.contains(title)
        {
            return "Privacy and Security settings are only for the user to change. Tell them what to change instead"
        }
        return nil
    }

    private static let privacyPanes: Set = [
        "privacy security", "privacy and security", "accessibility",
        // What macOS 27 and 27.3 call the list of apps that can control the Mac.
        "device control and data access", "system app protection override", "system and app protection override", "screen system audio recording", "screen and system audio recording", "screen recording",
        "full disk access", "automation", "input monitoring", "files folders", "files and folders", "microphone", "camera", "app management",
        "developer tools", "speech recognition", "location services", "contacts", "calendars", "reminders", "photos", "bluetooth access", "remote desktop",
        "system audio recording only", "passkeys access for web browsers", "local network", "media apple music", "lockdown mode", "filevault",
    ]
    private static let personalPanes: Set = [
        "touch id password", "touch id and password", "login items extensions", "login items and extensions", "login items", "extensions", "users groups", "users and groups",
        "lock screen", "passwords", "sharing", "apple account", "apple id", "icloud", "firewall", "vpn", "device management", "wallet apple pay", "wallet and apple pay",
        "transfer or reset", "startup disk", "software update", "time machine",
    ]

    /// Prompts such as "Claude would like to access files in your Documents folder."
    private static func isPermissionPrompt(_ target: MacTarget) -> Bool {
        guard !target.isWeb, let text = target.dialogText else { return false }
        let words = MacText.words(String(text.prefix(1_000)))
        let signs = ["would like to access", "would like to control", "would like to record", "would like to use", "wants to make changes", "wants to access key", "password to allow", "use touch id", "wants to use your confidential"]
        return signs.contains { words.containsRun($0.split(separator: " ").map(String.init)) }
    }

    /// Rules for a whole app or window, whatever the action.
    private static func placeRisk(_ target: MacTarget) -> Risk {
        if let reason = unsafeReason(for: target) { return .never(reason) }
        if MacApps.runsCommands(target.bundleID) {
            return .never("\(MacText.short(target.appName, limit: 30)) can run commands, so Friday only looks at it")
        }
        if MacApps.isLauncher(target.bundleID) { return .never("launchers can start anything. Use open_item instead") }
        if MacApps.isCodeEditor(target.bundleID), target.labels.contains(where: { MacText.words($0).contains("terminal") }) {
            return .never("that's a terminal, which can run commands")
        }
        if target.pageURL?.lowercased().hasPrefix("devtools:") == true || target.pageTitle?.hasPrefix("DevTools") == true {
            return .never("developer tools can run code in the page")
        }
        return .none
    }

    private static func ownerRisk(_ target: MacTarget, _ action: String) -> Risk {
        var risk = placeRisk(target)
        if MacApps.holdsPasswords(target.bundleID) { risk = risk.or(.touchID("\(action)\(target.place)?")) }
        if MacApps.isSettings(target.bundleID) {
            let title = MacText.words(target.windowTitle ?? "").joined(separator: " ")
            if title.isEmpty { risk = risk.or(.confirm("\(action) in System Settings?")) }
            if personalPanes.contains(title) { risk = risk.or(.touchID("\(action)\(target.place)?")) }
        }
        return risk
    }

    /// Moving the view or the pointer. Harmless anywhere that isn't off limits.
    public static func scroll(_ target: MacTarget) -> Risk {
        unsafeReason(for: target).map(Risk.never) ?? .none
    }

    // MARK: - Clicking

    public enum Click: String, Sendable { case click, double, right }

    private static let controls: Set = ["AXButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXSwitch"]
    private static let toggles: Set = ["AXCheckBox", "AXRadioButton", "AXTab", "AXDisclosureTriangle", "AXSlider", "AXIncrementor", "AXMenuBarItem", "AXScrollBar", "AXValueIndicator", "AXSplitter"]
    private static let windowButtons: Set = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXToolbarButton", "AXIncrementArrow", "AXDecrementArrow", "AXIncrementPage", "AXDecrementPage",
        "AXSortButton", "AXTabButton", "AXDisclosureTriangle", "AXToggle", "AXSwitch",
    ]

    public static func click(_ target: MacTarget, _ click: Click = .click) -> Risk {
        let name = target.labels.first(where: MacLabel.isReadable).map { MacText.quoted($0) }
        let action = (click == .right ? "Right-click " : "Press ") + (name ?? "something I can't identify")
        let place = ownerRisk(target, action)
        // A menu opening does nothing yet. What's chosen from it is checked separately.
        if click == .right { return place }
        if target.role.isEmpty { return place.or(.confirm("Click something I can't identify\(target.place)?")) }
        if target.bundleID?.lowercased() == MacApps.finder, click == .double, !target.isText {
            // Opening from Finder can start a program, so it follows the same rules as open_item.
            return place.or(.confirm("Open \(name ?? "the selected item") from Finder?"))
        }
        if target.isText { return place }

        let isControl = controls.contains(target.role)
        let isToggle = toggles.contains(target.role) || windowButtons.contains(target.subrole)
        if isToggle || (!isControl && !target.isWeb) { return place }

        let mail = MacApps.isMail(target)
        var meaning = MacLabel.Meaning.harmless
        for label in target.labels {
            meaning = max(meaning, MacLabel.meaning(of: label, as: isControl ? .control : .content, inMail: mail))
        }
        // Finder's own delete commands don't show the user what's selected.
        if target.bundleID?.lowercased() == MacApps.finder, meaning == .touchID,
            target.labels.contains(where: { MacText.words($0).contains(where: ["trash", "bin", "delete"].contains) })
        {
            return .never(useTrash)
        }

        let isKnown = name != nil
        let isVague = !isKnown || target.labels.contains(where: MacLabel.isVague)
        if isVague || meaning != .harmless, !target.labels.contains(where: MacLabel.isHarmless), let dialog = target.dialogText {
            let dialogMeaning = MacLabel.meaning(ofDialog: dialog)
            if dialogMeaning > meaning {
                let about = " The dialog says \(MacText.quoted(dialog, limit: 120))."
                switch dialogMeaning {
                case .never: return .never("the Trash is never emptied by Friday")
                case .touchID: return place.or(.touchID("\(action)\(target.place)?\(about)"))
                case .confirm: return place.or(.confirm("\(action)\(target.place)?\(about)"))
                case .harmless: break
                }
            }
        }
        switch meaning {
        case .never: return .never("the Trash is never emptied, and files are never deleted for good. Only the user can do that")
        case .touchID: return place.or(.touchID("\(action)\(target.place)?\(draft(target))"))
        case .confirm: return place.or(.confirm("\(action)\(target.place)?\(draft(target))"))
        case .harmless: break
        }
        if isPayment(target), isControl, isVague { return place.or(.touchID("\(action) on a payment page\(target.place)?")) }
        // Plain containers and pictures without a name are usually just page background.
        if !isKnown, isControl || MacApps.isMail(target) || MacApps.isChat(target) || isPayment(target) {
            return place.or(.confirm("Press a button I can't identify\(target.place)?"))
        }
        return place
    }

    private static func draft(_ target: MacTarget) -> String {
        guard let text = target.draft, !MacText.short(text, limit: 1).isEmpty else { return "" }
        return " The text is \(MacText.quoted(text, limit: 160))."
    }

    private static func isPayment(_ target: MacTarget) -> Bool {
        guard target.isWeb else { return false }
        let path = target.pageURL.flatMap { URLComponents(string: $0) }.map { "\($0.host ?? "") \($0.path)" } ?? ""
        let words = MacText.words(path + " " + (target.pageTitle ?? ""))
        return ["checkout", "payment", "payments", "pay", "billing", "purchase", "cart", "buy", "order"].contains(where: words.contains)
    }

    // MARK: - Typing

    public static func type(_ text: String, into target: MacTarget, replacing: Bool = false) -> Risk {
        if target.role.isEmpty { return ownerRisk(target, "Type").or(.confirm("Type\(target.place), where I can't tell what's selected?")) }
        let lines = text.components(separatedBy: .newlines)
        var risk = ownerRisk(target, "Type")
        if MacApps.isBrowser(target.bundleID), !target.isWeb, lines.contains(where: isScriptAddress) {
            return .never("that address runs code in the page")
        }
        if target.isSecret { risk = risk.or(.touchID("Fill in the \(secretName(target))\(target.place)?")) }
        if !target.isText {
            if target.isWeb || MacApps.isMail(target) || MacApps.isChat(target) {
                risk = risk.or(.confirm("Type \(MacText.quoted(text))\(target.place), outside a text box? It could trigger shortcuts."))
            }
            // Space and Return press whatever is selected.
            if text.contains(where: \.isWhitespace) { risk = risk.or(click(target)) }
        }
        if lines.count > 1 {
            var typed = target
            if !target.isSecret { typed.value = (replacing ? "" : target.value ?? "") + text }
            risk = risk.or(press(MacKeys("return")!, on: typed))
        }
        if replacing, let old = target.value, old.count > 500, !target.isSecret {
            risk = risk.or(.confirm("Replace all \(old.count) characters\(target.place)?"))
        }
        return risk
    }

    private static func secretName(_ target: MacTarget) -> String {
        guard let label = target.labels.first(where: MacLabel.isReadable) else { return "password field" }
        return "\(MacText.quoted(label, limit: 40)) field"
    }

    private static func isScriptAddress(_ text: String) -> Bool {
        MacText.visible(text).filter { !$0.isWhitespace }.lowercased().hasPrefix("javascript:")
    }

    // MARK: - Keys

    /// - Parameter menuItem: What the app's own menus say this shortcut does, if they list it.
    public static func press(_ keys: MacKeys, on target: MacTarget, menuItem: String? = nil) -> Risk {
        var risk = ownerRisk(target, "Press \(keys.spoken)")
        let question = "Press \(keys.spoken)\(target.place)?"
        let isFinder = target.bundleID?.lowercased() == MacApps.finder
        let isMail = MacApps.isMail(target), isChat = MacApps.isChat(target)

        if keys.has(.command), ["space", "tab"].contains(keys.key) || keys.has(.command, .option) && keys.key == "escape" {
            return .never("that shortcut belongs to macOS. Use open_item, list_windows or quit_app instead")
        }
        if MacApps.isBrowser(target.bundleID), keys.has(.command, .option) && ["i", "j", "c", "k", "u"].contains(keys.key) || keys.key == "f12" {
            return .never("developer tools can run code in the page")
        }
        if let menuItem {
            var item = target
            (item.role, item.subrole, item.labels, item.isWeb, item.isEditable) = ("AXMenuItem", "", [menuItem], false, false)
            risk = risk.or(click(item))
        }

        let isDelete = ["delete", "forwarddelete"].contains(keys.key)
        if isDelete {
            if isFinder, keys.has(.command) { return risk.or(.never(useTrash)) }
            if keys.has(.command, .shift) || keys.has(.command, .option) || !target.isText {
                return risk.or(.touchID("\(question) That can delete what's selected."))
            }
            return risk
        }
        if isFinder, keys.has(.command), ["o", "down"].contains(keys.key) {
            return risk.or(.confirm("Open what's selected in Finder?"))
        }

        // Control-M and Control-J do the same as Return.
        let isReturn = keys.key == "return" || keys.modifiers == [.control] && ["m", "j"].contains(keys.key)
        if isReturn { return risk.or(pressReturn(keys, on: target, isMail: isMail, isChat: isChat)) }

        if keys.key == "space", !target.isText, !keys.has(.command) { return risk.or(click(target)) }
        if keys.has(.command, .shift), keys.key == "d", isMail { return risk.or(.confirm("Send this message\(target.place)?\(draft(target))")) }
        // In a dialog, Command and a letter can press Don't Save or Delete.
        if keys.has(.command), keys.key.count == 1, let dialog = target.dialogText, MacLabel.meaning(ofDialog: dialog) != .harmless,
            !["a", "c", "v", "x", "z"].contains(keys.key)
        {
            return risk.or(.confirm("\(question) The dialog says \(MacText.quoted(dialog, limit: 120))."))
        }
        // Web mail and chat use plain letters as shortcuts, such as # for delete.
        if keys.key.count == 1, !keys.has(.command), !target.isText, target.isWeb, isMail || isChat {
            return keys.key == "3" && keys.has(.shift) || ["d", "y"].contains(keys.key)
                ? risk.or(.touchID("\(question) That can delete messages.")) : risk.or(.confirm(question))
        }
        return risk
    }

    private static func pressReturn(_ keys: MacKeys, on target: MacTarget, isMail: Bool, isChat: Bool) -> Risk {
        if target.role.isEmpty { return .confirm("Press Return\(target.place), where I can't tell what's selected?") }
        if MacApps.isBrowser(target.bundleID), !target.isWeb, target.isText {
            return isScriptAddress(target.value ?? "") ? .never("that address runs code in the page") : .none
        }
        let text = target.isSecret ? "" : MacText.short(target.value ?? "", limit: 160)
        let message = text.isEmpty ? "Press Return\(target.place)? It could send a message." : "Send \(MacText.quoted(text, limit: 160))\(target.place)?"
        if keys.has(.command) {
            if target.isWeb || isMail || isChat { return .confirm(message) }
        }
        var risk = Risk.none
        if let button = target.defaultButton {
            var pressed = target
            (pressed.role, pressed.subrole, pressed.labels, pressed.isEditable) = ("AXButton", "", [button], false)
            risk = click(pressed)
        }
        guard target.isText else { return risk.or(click(target)) }
        if target.isSearch { return risk }
        let isParagraph = target.role == "AXTextArea" || target.isEditable && target.role != "AXTextField" && target.role != "AXComboBox"
        if isChat { return risk.or(.confirm(message)) }
        if isMail {
            // Return in the body of an email only starts a new line.
            let isBody = isParagraph && (!target.isWeb || target.host == nil || target.labels.contains { MacText.words($0).contains("body") })
            return isBody || MacLabel.isAddressLine(target.labels) ? risk : risk.or(.confirm(message))
        }
        if target.isWeb, !isParagraph {
            return risk.or(.confirm("Submit this form\(target.place)?" + (text.isEmpty ? "" : " The text is \(MacText.quoted(text, limit: 160)).")))
        }
        return risk
    }

    // MARK: - Dragging

    public static func drag(from start: MacTarget, to end: MacTarget) -> Risk {
        let risk = ownerRisk(start, "Drag something").or(ownerRisk(end, "Drag something"))
        if end.labels.contains(where: { ["trash", "bin"].contains(MacText.words($0).joined(separator: " ")) }) { return .never(useTrash) }
        let what = start.labels.first(where: MacLabel.isReadable).map { MacText.quoted($0) } ?? "something"
        let target = end.labels.first(where: MacLabel.isReadable).map { MacText.quoted($0) } ?? "another spot"
        let ids = [start.bundleID?.lowercased(), end.bundleID?.lowercased()]
        // Dragging files moves them, and dragging between apps can share things.
        if ids.contains(MacApps.finder) || ids[0] != ids[1] || start.role.isEmpty || end.role.isEmpty {
            return risk.or(.confirm("Drag \(what) to \(target)\(end.place)?"))
        }
        return risk
    }

    // MARK: - Opening

    /// Turns "example.com" or a full address into a link. Nil if it isn't one.
    public static func link(from text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace), !text.hasPrefix("/"), !text.hasPrefix("~") else { return nil }
        if text.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:(?!\d)"#, options: .regularExpression) != nil { return URL(string: text) }
        // Needs a real-looking ending, so "Notes.app" and "report.pdf" aren't taken for websites.
        guard text.range(of: #"^([a-z0-9\-]+\.)+(com|org|net|edu|gov|io|co|uk|us|ca|de|fr|eu|app|dev|ai|me|tv|info|news|gg)(:\d+)?([/?#].*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil,
            !text.lowercased().hasSuffix(".app")
        else { return nil }
        return URL(string: "https://" + text)
    }

    public static func open(_ link: URL) -> Risk {
        let scheme = link.scheme?.lowercased() ?? ""
        switch scheme {
        case "http", "https", "mailto", "x-apple.systempreferences", "spotify", "music", "maps", "itms-apps", "macappstore", "webcal", "podcasts", "ibooks", "notes", "message", "calshow", "x-apple-reminderkit":
            return .none
        case "file": return .never("give the file's path instead of a file link")
        case "javascript", "data", "vbscript", "applescript", "ssh", "telnet", "x-man-page", "terminal", "iterm2", "warp", "raycast", "alfred", "shortcuts", "vscode", "cursor", "smb", "afp", "ftp", "":
            return .never("\(scheme.isEmpty ? "that" : scheme) links can run commands or connect to other computers")
        default: return .confirm("Open the link \(MacText.quoted(link.absoluteString)) in another app?")
        }
    }

    /// Opening a program runs it, so files get checked by what they really are.
    /// - Parameter isTrustedApp: An app in one of the Applications folders.
    public static func openFile(_ path: String, isFolder: Bool, isExecutable: Bool, isTrustedApp: Bool, with app: (name: String, bundleID: String?)? = nil) -> Risk {
        let name = MacText.quoted((path as NSString).lastPathComponent)
        let kind = (path as NSString).pathExtension.lowercased()
        if let app {
            if app.bundleID?.lowercased() == MacApps.friday { return .never("Friday can't open files itself") }
            if MacApps.runsCommands(app.bundleID) { return .never("\(MacText.short(app.name, limit: 30)) would run it") }
        }
        if kind == "app" { return isTrustedApp ? .none : .confirm("Open the app \(name), which isn't in Applications?") }
        if ["command", "tool", "terminal", "term", "inetloc", "fileloc", "osax"].contains(kind) { return .never("opening that would run commands") }
        if isExecutable, !isFolder, kind.isEmpty, app == nil { return .never("that's a program, and opening it would run it in Terminal") }
        if installers.contains(kind), app == nil { return .confirm("Open \(name)? It can install or run something.") }
        return .none
    }
    private static let installers: Set = [
        "pkg", "mpkg", "dmg", "iso", "mobileconfig", "configprofile", "prefpane", "saver", "workflow", "action", "shortcut", "scpt", "scptd", "applescript", "jar", "webloc", "url", "vsix", "crx", "xpi",
        "qlgenerator", "plugin", "component", "kext", "sh", "zsh", "bash", "py", "rb", "pl", "js", "exe", "msi", "service", "safariextz", "appex",
    ]

    /// Files that do something when double-clicked.
    static func isRunnable(_ path: String) -> Bool {
        let kind = (path as NSString).pathExtension.lowercased()
        return installers.contains(kind) && !["sh", "zsh", "bash", "py", "rb", "pl", "js"].contains(kind)
            || ["app", "command", "tool", "terminal", "term", "inetloc", "fileloc"].contains(kind)
    }

    public static func quit(_ name: String, bundleID: String?) -> Risk {
        MacApps.mayQuit(bundleID) ? .none : .never("\(MacText.short(name, limit: 30)) needs to keep running")
    }
}

extension MacLabel {
    /// To, Cc and Subject, where Return only moves on.
    static func isAddressLine(_ labels: [String]) -> Bool {
        labels.contains { label in
            guard let first = MacText.words(label).first else { return false }
            return ["to", "cc", "bcc", "subject"].contains(first)
        }
    }
}
