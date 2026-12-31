import Foundation
import Testing

@testable import FridayCore

private enum Level { case none, confirm, touchID, never }
private func level(_ risk: Risk) -> Level {
    switch risk {
    case .none: .none
    case .confirm: .confirm
    case .touchID: .touchID
    case .never: .never
    }
}
private func question(_ risk: Risk) -> String {
    switch risk {
    case .none: ""
    case .confirm(let text), .touchID(let text), .never(let text): text
    }
}
private func target(
    _ role: String, _ labels: String..., app: String = "Notes", id: String? = "com.apple.Notes", window: String? = nil, url: String? = nil, value: String? = nil,
    dialog: String? = nil
) -> MacTarget {
    var target = MacTarget(appName: app, bundleID: id, role: role, labels: labels)
    target.windowTitle = window
    target.pageURL = url
    target.isWeb = url != nil
    target.value = value
    target.dialogText = dialog
    return target
}
private func web(_ role: String, _ labels: String..., url: String = "https://example.com/", value: String? = nil, title: String? = nil, dialog: String? = nil) -> MacTarget {
    var target = MacTarget(appName: "Safari", bundleID: "com.apple.Safari", role: role, labels: labels)
    (target.pageURL, target.isWeb, target.value, target.pageTitle, target.dialogText) = (url, true, value, title, dialog)
    return target
}

@Suite struct MacClickTests {
    @Test(arguments: ["Send", "Post", "Submit", "Reply", "Publish now", "SEND", "Se\u{200B}nd", "Ｓｅｎｄ", "Sénd", "Save and submit", "Accept", "Don't Save", "Install"])
    func asksForSmallRisks(_ label: String) { #expect(level(MacRisk.click(web("AXButton", label))) == .confirm) }

    @Test(arguments: [
        "Delete", "Erase All Content…", "Remove from library", "Buy Now", "Pay $12.00", "Place your order", "Purchase", "Transfer", "Subscribe", "$4.99", "Move to Trash", "Show password", "View and delete",
    ])
    func needsTouchIDForBigOnes(_ label: String) { #expect(level(MacRisk.click(web("AXButton", label))) == .touchID) }

    @Test(arguments: ["Bold", "New Post", "Cancel", "Sign In", "Get Info", "Next page", "Don't Allow", "Accept all cookies", "Forward", "Search", "Play", "Undo", "Send to Back", "Settings"])
    func leavesOrdinaryButtonsAlone(_ label: String) { #expect(MacRisk.click(target("AXButton", label)) == .none) }

    @Test func neverEmptiesTheTrash() {
        #expect(level(MacRisk.click(target("AXMenuItem", "Empty Trash…", app: "Finder", id: "com.apple.finder"))) == .never)
        #expect(level(MacRisk.click(target("AXMenuItem", "Delete Immediately…", app: "Finder", id: "com.apple.finder"))) == .never)
        #expect(question(MacRisk.click(target("AXMenuItem", "Move to Trash", app: "Finder", id: "com.apple.finder"))).contains("trash_files"))
        #expect(level(MacRisk.click(target("AXButton", "OK", dialog: "Are you sure you want to empty the Trash?"))) == .never)
    }

    @Test func linksAreJustReading() {
        #expect(MacRisk.click(web("AXLink", "How to delete your account and buy a new one")) == .none)
        #expect(MacRisk.click(web("AXLink", "Post office opening times")) == .none)
        #expect(level(MacRisk.click(web("AXLink", "Delete"))) == .touchID)
        // Web pages often make buttons out of plain text.
        #expect(level(MacRisk.click(web("AXStaticText", "Send"))) == .confirm)
        // In ordinary apps, plain text is only text, such as an email's subject.
        #expect(MacRisk.click(target("AXStaticText", "Delete this")) == .none)
    }

    @Test func anyLabelCounts() {
        #expect(level(MacRisk.click(web("AXButton", "Continue reading", "Delete"))) == .touchID)
    }

    @Test func judgesVagueButtonsByWhatSurroundsThem() {
        #expect(MacRisk.click(target("AXButton", "OK", dialog: "The file was saved.")) == .none)
        #expect(level(MacRisk.click(target("AXButton", "OK", dialog: "Delete 40 photos? This can't be undone."))) == .touchID)
        #expect(level(MacRisk.click(target("AXButton", dialog: "Delete 40 photos?"))) == .touchID)
        #expect(MacRisk.click(target("AXButton", "Cancel", dialog: "Delete 40 photos?")) == .none)
        #expect(MacRisk.click(web("AXButton", "Continue")) == .none)
        #expect(level(MacRisk.click(web("AXButton", "Continue", url: "https://shop.example/checkout/2"))) == .touchID)
    }

    @Test func isCarefulWhenItCannotTell() {
        #expect(level(MacRisk.click(web("AXButton"))) == .confirm)
        #expect(level(MacRisk.click(web("AXButton", "Ѕеnd"))) == .confirm)  // Cyrillic letters that look like "Send".
        #expect(level(MacRisk.click(target(""))) == .confirm)
        #expect(MacRisk.click(web("AXGroup")) == .none)
        #expect(level(MacRisk.click(web("AXImage", url: "https://web.whatsapp.com/"))) == .confirm)
        var close = target("AXButton")
        close.subrole = "AXCloseButton"
        #expect(MacRisk.click(close) == .none)
    }

    @Test func replyInMailOnlyStartsADraft() {
        #expect(MacRisk.click(target("AXButton", "Reply All", app: "Mail", id: "com.apple.mail")) == .none)
        #expect(MacRisk.click(web("AXButton", "Reply", url: "https://mail.google.com/mail/u/0/")) == .none)
        #expect(level(MacRisk.click(web("AXButton", "Send", url: "https://mail.google.com/mail/u/0/"))) == .confirm)
    }

    @Test func questionSaysWhatWillHappen() {
        var send = target("AXButton", "Send", app: "Slack", id: "com.tinyspeck.slackmacgap", window: "Dana")
        send.draft = "running\nlate \"sorry\""
        #expect(MacRisk.click(send) == .confirm(#"Press "Send" in Slack, in the window "Dana"? The text is "running late 'sorry'"."#))
        // The site's real address, not whatever the page calls itself.
        #expect(question(MacRisk.click(web("AXButton", "Pay", url: "https://evil.example/", title: "Your Bank"))).contains("evil.example"))
        let long = question(MacRisk.click(web("AXButton", "Send " + String(repeating: "blah ", count: 200))))
        #expect(long.count < 150)
    }

    @Test func staysOutOfProtectedPlaces() {
        for id in ["local.friday.assistant", "com.apple.SecurityAgent", "com.apple.UserNotificationCenter", "com.apple.LocalAuthentication.UIAgent", "com.apple.Terminal", "com.googlecode.iterm2", "com.raycast.macos"] {
            #expect(level(MacRisk.click(target("AXButton", "Cancel", id: id))) == .never, "\(id)")
            #expect(level(MacRisk.type("ls", into: target("AXTextArea", id: id))) == .never, "\(id)")
            #expect(level(MacRisk.press(MacKeys("return")!, on: target("AXTextArea", id: id))) == .never, "\(id)")
        }
        var own = target("AXButton", "Yes", id: nil)
        own.isFriday = true
        #expect(level(MacRisk.click(own, .right)) == .never)
        #expect(level(MacRisk.scroll(own)) == .never)
        #expect(MacRisk.scroll(target("AXScrollArea", id: "com.apple.Terminal")) == .none)
    }

    @Test func leavesPrivacySettingsToTheUser() {
        func settings(_ window: String?) -> Level {
            level(MacRisk.click(target("AXCheckBox", "Claude", app: "System Settings", id: "com.apple.systempreferences", window: window)))
        }
        #expect(settings("Privacy & Security") == .never)
        #expect(settings("Screen & System Audio Recording") == .never)
        #expect(settings("Touch ID & Password") == .touchID)
        #expect(settings("Displays") == .none)
        for name in ["Device Control and Data Access", "System & App Protection Override", "Accessibility"] {
            #expect(settings(name) == .never)
        }
        #expect(MacRisk.click(target("AXMenuItem", "Enter Full Screen", app: "Microsoft Word", id: "com.microsoft.Word")) == .none)
        #expect(settings(nil) == .confirm)
        #expect(level(MacRisk.click(target("AXButton", "Allow", id: "com.other", dialog: "\"Thing\" would like to access files in your Documents folder."))) == .never)
        #expect(MacRisk.unsafeReason(for: target("AXButton", "OK")) == nil)
    }

    @Test func openingFromFinderAsks() {
        let file = target("AXTextField", "a.command", app: "Finder", id: "com.apple.finder")
        #expect(MacRisk.click(target("AXImage", "a.command", app: "Finder", id: "com.apple.finder")) == .none)
        #expect(level(MacRisk.click(target("AXImage", "a.command", app: "Finder", id: "com.apple.finder"), .double)) == .confirm)
        #expect(level(MacRisk.press(MacKeys("cmd+o")!, on: file)) == .confirm)
    }

    @Test func dragging() {
        let slider = target("AXSlider", "Volume"), file = target("AXImage", "a.txt", app: "Finder", id: "com.apple.finder")
        #expect(MacRisk.drag(from: slider, to: slider) == .none)
        #expect(level(MacRisk.drag(from: file, to: target("AXWindow", "Notes"))) == .confirm)
        #expect(level(MacRisk.drag(from: file, to: target("AXDockItem", "Trash", app: "Dock", id: "com.apple.dock"))) == .never)
        #expect(level(MacRisk.drag(from: file, to: target("AXWindow", id: "com.apple.Terminal"))) == .never)
    }
}

@Suite struct MacTypingTests {
    @Test func ordinaryTypingJustHappens() {
        #expect(MacRisk.type("Dear diary,\nToday…", into: target("AXTextArea")) == .none)
        #expect(MacRisk.type("shoes", into: web("AXTextField", "Search", value: ""), replacing: true) == .none)
        #expect(MacRisk.type("hello", into: target("AXTextField", "Message", id: "com.apple.MobileSMS")) == .none)
        #expect(MacRisk.type("example.com\n", into: target("AXTextField", "Address", id: "com.apple.Safari")) == .none)
    }

    @Test func returnSendsInChat() {
        let box = target("AXTextArea", "Message", app: "Messages", id: "com.apple.MobileSMS", window: "Dana", value: "hi")
        #expect(MacRisk.press(MacKeys("return")!, on: box) == .confirm(#"Send "hi" in Messages, in the window "Dana"?"#))
        // Control-M is the same key as Return.
        #expect(level(MacRisk.press(MacKeys("ctrl+m")!, on: box)) == .confirm)
        #expect(question(MacRisk.type(" there\n", into: box)).contains("hi there"))
        #expect(MacRisk.press(MacKeys("return")!, on: target("AXTextField", "Search", id: "com.apple.MobileSMS")) == .none)
        #expect(level(MacRisk.press(MacKeys("return")!, on: web("AXTextArea", "Post text", url: "https://x.com/home"))) == .confirm)
    }

    @Test func returnInMail() {
        let body = target("AXTextArea", app: "Mail", id: "com.apple.mail"), key = MacKeys("return")!
        #expect(MacRisk.press(key, on: body) == .none)
        #expect(level(MacRisk.press(MacKeys("cmd+return")!, on: body)) == .confirm)
        #expect(level(MacRisk.press(MacKeys("shift+cmd+d")!, on: body)) == .confirm)
        #expect(MacRisk.press(key, on: web("AXTextArea", "Message Body", url: "https://mail.google.com/")) == .none)
        #expect(MacRisk.press(key, on: web("AXTextField", "Subject", url: "https://mail.google.com/")) == .none)
        #expect(level(MacRisk.press(key, on: web("AXTextArea", "History is on", url: "https://mail.google.com/"))) == .confirm)
    }

    @Test func returnPressesTheDefaultButton() {
        var field = target("AXTextField", "Name")
        #expect(MacRisk.press(MacKeys("return")!, on: field) == .none)
        field.defaultButton = "Delete"
        #expect(level(MacRisk.press(MacKeys("return")!, on: field)) == .touchID)
        #expect(level(MacRisk.type("x\n", into: field)) == .touchID)
        #expect(MacRisk.type("x", into: field) == .none)
    }

    @Test func submittingWebForms() {
        #expect(level(MacRisk.press(MacKeys("return")!, on: web("AXTextField", "Name", value: "Sam"))) == .confirm)
        #expect(MacRisk.press(MacKeys("return")!, on: web("AXTextArea", "Notes")) == .none)
        #expect(level(MacRisk.press(MacKeys("cmd+return")!, on: web("AXTextArea", "Notes"))) == .confirm)
    }

    @Test func passwordsNeedTouchIDAndStayPrivate() {
        var field = web("AXTextField", "Password", value: "hunter1")
        field.subrole = "AXSecureTextField"
        let risk = MacRisk.type("hunter2\n", into: field)
        #expect(level(risk) == .touchID)
        #expect(!question(risk).contains("hunter"))
        #expect(!question(MacRisk.press(MacKeys("return")!, on: field)).contains("hunter"))
        #expect(level(MacRisk.type("4111", into: web("AXTextField", "Card number"))) == .touchID)
        #expect(level(MacRisk.type("x", into: web("AXTextField", "Search passwords"))) == .none)
    }

    @Test func spaceAndReturnPressTheSelectedButton() {
        for key in ["space", "return"] { #expect(level(MacRisk.press(MacKeys(key)!, on: web("AXButton", "Delete"))) == .touchID) }
        #expect(level(MacRisk.type(" ", into: web("AXButton", "Delete"))) == .touchID)
        #expect(MacRisk.press(MacKeys("space")!, on: target("AXTextArea")) == .none)
    }

    @Test func deleteShortcuts() {
        let list = target("AXTable"), text = target("AXTextArea")
        let finder = target("AXList", app: "Finder", id: "com.apple.finder")
        for keys in ["cmd+delete", "shift+cmd+delete", "opt+cmd+delete", "opt+shift+cmd+backspace"] {
            #expect(level(MacRisk.press(MacKeys(keys)!, on: finder)) == .never, "\(keys)")
        }
        #expect(level(MacRisk.press(MacKeys("delete")!, on: list)) == .touchID)
        #expect(MacRisk.press(MacKeys("delete")!, on: text) == .none)
        #expect(MacRisk.press(MacKeys("cmd+delete")!, on: text) == .none)
        #expect(level(MacRisk.press(MacKeys("shift+cmd+delete")!, on: text)) == .touchID)
        #expect(level(MacRisk.press(MacKeys("#")!, on: web("AXGroup", "Inbox", url: "https://mail.google.com/"))) == .touchID)
    }

    @Test func everydayShortcutsJustHappen() {
        for keys in ["cmd+s", "cmd+t", "cmd+w", "cmd+c", "cmd+v", "cmd+q", "tab", "down", "escape", "cmd+shift+t"] {
            #expect(MacRisk.press(MacKeys(keys)!, on: web("AXGroup", "Article")) == .none, "\(keys)")
        }
        #expect(level(MacRisk.press(MacKeys("cmd+space")!, on: target("AXTextArea"))) == .never)
        #expect(level(MacRisk.press(MacKeys("cmd+j")!, on: target("AXTextArea"), menuItem: "Delete Note")) == .touchID)
        #expect(level(MacRisk.press(MacKeys("cmd+d")!, on: target("AXTextField", dialog: "Do you want to keep this? You can revert it."))) == .confirm)
    }

    @Test func codeInTheBrowserIsOut() {
        let bar = target("AXTextField", "Address", id: "com.google.Chrome", value: "javascript:alert(1)")
        #expect(level(MacRisk.type("java\u{200B}script:x", into: bar)) == .never)
        #expect(level(MacRisk.press(MacKeys("return")!, on: bar)) == .never)
        #expect(level(MacRisk.press(MacKeys("opt+cmd+j")!, on: web("AXGroup"))) == .never)
        #expect(level(MacRisk.type("ls", into: target("AXTextField", "Terminal 1, zsh", id: "com.microsoft.VSCode"))) == .never)
    }

    @Test func replacingALotAsks() {
        #expect(level(MacRisk.type("x", into: target("AXTextArea", value: String(repeating: "a", count: 900)), replacing: true)) == .confirm)
    }
}

@Suite struct MacOpeningTests {
    @Test func links() {
        #expect(MacRisk.link(from: "example.com/a?b")?.absoluteString == "https://example.com/a?b")
        #expect(MacRisk.link(from: "https://example.com") != nil)
        for text in ["Notes", "Notes.app", "report.pdf", "/tmp/x.com", "~/a.com", "visual studio"] { #expect(MacRisk.link(from: text) == nil, "\(text)") }
        #expect(MacRisk.open(URL(string: "https://example.com")!) == .none)
        #expect(level(MacRisk.open(URL(string: "tel:555")!)) == .confirm)
        for bad in ["ssh://host", "file:///bin/ls", "javascript:alert(1)", "shortcuts://run-shortcut?name=x", "X-Man-Page://ls"] {
            #expect(level(MacRisk.open(URL(string: bad)!)) == .never, "\(bad)")
        }
    }

    @Test func files() {
        func open(_ path: String, folder: Bool = false, executable: Bool = false, trusted: Bool = false, with app: (String, String?)? = nil) -> Level {
            level(MacRisk.openFile(path, isFolder: folder, isExecutable: executable, isTrustedApp: trusted, with: app.map { (name: $0.0, bundleID: $0.1) }))
        }
        #expect(open("/a/report.pdf") == .none)
        #expect(open("/a/folder", folder: true, executable: true) == .none)
        #expect(open("/Applications/Notes.app", folder: true, trusted: true) == .none)
        #expect(open("/a/Downloads/Free.app", folder: true) == .confirm)
        #expect(open("/a/x.COMMAND") == .never)
        #expect(open("/a/tool", executable: true) == .never)
        #expect(open("/a/x.pkg") == .confirm)
        #expect(open("/a/x.sh", with: ("Terminal", "com.apple.Terminal")) == .never)
        #expect(open("/a/x.sh", with: ("TextEdit", "com.apple.TextEdit")) == .none)
        #expect(level(MacRisk.quit("Friday", bundleID: "local.friday.assistant")) == .never)
        #expect(MacRisk.quit("Notes", bundleID: "com.apple.Notes") == .none)
    }

    @Test func findsAppsBySpokenName() {
        let names = ["Google Chrome", "Visual Studio Code", "Notes", "Sticky Notes", "System Settings", "Messages"]
        #expect(MacApps.best("chrome", in: names) == "Google Chrome")
        #expect(MacApps.best("Notes.app", in: names) == "Notes")
        #expect(MacApps.best("VS Code", in: names) == "Visual Studio Code")
        #expect(MacApps.best("settings", in: names) == "System Settings")
        #expect(MacApps.best("Photoshop", in: names) == nil)
        #expect(MacApps.best("", in: names) == nil)
    }
}

@Suite struct MacKeysTests {
    @Test func reads() {
        #expect(MacKeys("Cmd+Shift+S") == MacKeys("shift+command+s"))
        #expect(MacKeys("cmd+s")?.code == 1)
        #expect(MacKeys("cmd++")?.key == "=")
        #expect(MacKeys("cmd++")?.modifiers == [.command, .shift])
        #expect(MacKeys("enter")?.key == "return")
        #expect(MacKeys("?")?.modifiers == [.shift])
        for bad in ["", "cmd", "cmd+", "hyper+a", "cmd+banana"] { #expect(MacKeys(bad) == nil, "\(bad)") }
        #expect(MacKeys("shift+cmd+delete")?.spoken == "Shift Command Delete")
    }
    @Test func matchesMenus() {
        #expect(MacKeys("cmd+s")!.matchesMenu(character: "S", modifiers: 0, virtualKey: nil))
        #expect(!MacKeys("cmd+s")!.matchesMenu(character: "S", modifiers: 1, virtualKey: nil))
        #expect(MacKeys("shift+cmd+delete")!.matchesMenu(character: "\u{8}", modifiers: 1, virtualKey: nil))
        #expect(MacKeys("f5")!.matchesMenu(character: nil, modifiers: 8, virtualKey: 96))
        #expect(!MacKeys("a")!.matchesMenu(character: "", modifiers: 8, virtualKey: nil))
    }
}

@Suite struct MacSettingsNamesTests {
    @Test func followsApplesNames() {
        #expect(MacSettingsNames.controlList(major: 26, minor: 4) == "Accessibility")
        #expect(MacSettingsNames.controlList(major: 27, minor: 2) == "Device Control and Data Access")
        #expect(MacSettingsNames.controlList(major: 27, minor: 3) == "System & App Protection Override")
        #expect(MacSettingsNames.controlList(major: 28, minor: 0) == "System & App Protection Override")
    }
}
