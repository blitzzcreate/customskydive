import AppKit
import FridayCore
import ServiceManagement
import SwiftUI

@main
@MainActor
enum Main {
    static let delegate = AppDelegate()

    static func main() {
        // Writing to a Claude process that just quit shouldn't take Friday down too.
        signal(SIGPIPE, SIG_IGN)
        // Claude starts this second copy to reach the running app.
        if let index = CommandLine.arguments.firstIndex(of: "--bridge"), index + 1 < CommandLine.arguments.count {
            ToolBridge.run(path: CommandLine.arguments[index + 1])
        }
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--self-test") {
            Task { await SelfTest.run() }
            app.run()
        }
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}

/// Floats above everything without taking focus from the app you're using.
final class OrbPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Right-clicking the orb opens the full menu, because the menu bar icon can be hidden in full screen or
/// behind the notch.
final class OrbHost: NSHostingView<RootView> {
    var orbMenu: NSMenu?

    override func rightMouseDown(with event: NSEvent) {
        let point = event.locationInWindow
        guard let orbMenu, point.y < 112, abs(point.x - bounds.midX) < 56 else { return super.rightMouseDown(with: event) }
        NSMenu.popUpContextMenu(orbMenu, with: event, for: self)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let friday = FridayController()
    private var panel: OrbPanel!
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        closeOtherCopies()
        makePanel()
        makeMenu()
        NotificationCenter.default.addObserver(
            self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        watchLayout()
        Task { await friday.start() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Otherwise quitting mid-sentence would leave the music turned down. But a music app that isn't
        // answering, or is waiting on a permission prompt, mustn't keep Friday open.
        Task {
            await MusicDucker.shared.finish()
            quit()
        }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            quit()
        }
        return .terminateLater
    }

    private var hasQuit = false
    private func quit() {
        guard !hasQuit else { return }
        hasQuit = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    /// After an update the old copy may still be running, and two orbs would both answer.
    private func closeOtherCopies() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: id)
        where other.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            other.forceTerminate()
        }
    }

    private func makePanel() {
        panel = OrbPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = OrbHost(rootView: RootView(friday: friday))
        host.orbMenu = menu
        host.sizingOptions = []
        panel.contentView = host
        place()
        panel.orderFrontRegardless()
    }

    /// Bottom center, above the Dock. Only as big as it needs to be, so it doesn't block clicks.
    @objc private func place() {
        guard let screen = NSScreen.main else { return }
        let expanded = !friday.bubble.isEmpty || friday.isTyping || friday.buttonTitle != nil || friday.approval != nil
        let size = expanded ? NSSize(width: 440, height: 420) : NSSize(width: 120, height: 112)
        let area = screen.visibleFrame
        panel.setFrame(
            NSRect(x: area.midX - size.width / 2, y: area.minY + 6, width: size.width, height: size.height), display: true)
    }

    private func watchLayout() {
        withObservationTracking {
            _ = (friday.bubble.isEmpty, friday.isTyping, friday.buttonTitle, friday.approval)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.place()
                if self.friday.isTyping { self.panel.makeKey() }
                self.watchLayout()
            }
        }
    }

    // MARK: - Menu

    private func makeMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "circle.hexagongrid.fill", accessibilityDescription: "Friday")
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Hold Right Option to talk", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        add("Type to Friday…", #selector(type), to: menu)
        add("Forget This Conversation", #selector(forget), to: menu)
        menu.addItem(.separator())
        add("Speak Replies Aloud", #selector(toggleSpeech), to: menu).state = friday.speaksAloud ? .on : .off
        let voices = NSMenu()
        for voice in FridayVoice.allCases {
            let item = add(voice.title, #selector(pickVoice), to: voices)
            item.representedObject = voice.rawValue
            item.state = friday.voice == voice ? .on : .off
        }
        let voiceItem = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        voiceItem.submenu = voices
        menu.addItem(voiceItem)
        add("Listen for “Okay Friday” or “Hey Friday”", #selector(toggleWake), to: menu).state = friday.wake.isEnabled ? .on : .off
        if friday.wake.isEnabled { menu.addItem(withTitle: friday.wake.status.title, action: nil, keyEquivalent: "") }
        add(friday.voiceLock.isEnrolled ? "Learn My Voice Again…" : "Only Answer to My Voice…", #selector(learnVoice), to: menu)
        if friday.voiceLock.isEnrolled { add("Forget My Voice", #selector(forgetVoice), to: menu) }
        menu.addItem(.separator())
        add("Your Name…", #selector(changeName), to: menu)
        add("Friday’s Files…", #selector(showFiles), to: menu)
        add("Open at Login", #selector(toggleLogin), to: menu).state = switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .mixed
        default: .off
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Friday", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func type() { friday.beginTyping() }
    @objc private func forget() { friday.forgetConversation() }
    @objc private func toggleSpeech() { friday.speaksAloud.toggle() }

    @objc private func showFiles() { friday.services.showFiles() }
    @objc private func toggleWake() { friday.wake.isEnabled.toggle() }
    @objc private func learnVoice() { friday.learnVoice() }
    @objc private func forgetVoice() { friday.forgetVoice() }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            // Turned off in System Settings, so only the user can turn it back on there.
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Friday couldn't change that setting."
            alert.informativeText = "You can add Friday yourself in System Settings > General > Login Items.\n\n\(error.localizedDescription)"
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func pickVoice(_ item: NSMenuItem) {
        if let voice = (item.representedObject as? String).flatMap(FridayVoice.init), voice != friday.voice {
            friday.voice = voice
        }
    }

    @objc private func changeName() {
        let alert = NSAlert()
        alert.messageText = "What's your first name?"
        alert.informativeText = "Friday mixes it in with Sir and Boss. Leave it empty to use only those."
        let field = NSTextField(string: friday.firstName)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn { friday.firstName = field.stringValue }
    }
}
