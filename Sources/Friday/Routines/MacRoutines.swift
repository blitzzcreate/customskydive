import AppKit
import FridayCore

/// The Mac side of focus mode and the daily routines. Decisions are made in FridayCore.
struct MacRoutines: RoutineMac {
    private static let chrome = "com.google.Chrome"

    // MARK: - Apps

    @MainActor func runningApps() async -> [FocusApp] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(Self.describe)
    }

    @MainActor private static func describe(_ app: NSRunningApplication) -> FocusApp? {
        guard let id = app.bundleIdentifier else { return nil }
        let bundle = app.bundleURL.flatMap { Bundle(url: $0) }
        return FocusApp(
            id: id, name: app.localizedName ?? id, category: bundle?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String)
    }

    /// Never forces an app to quit, so one with unsaved work can still ask about it.
    @MainActor func quit(_ apps: [FocusApp]) async -> [FocusApp] {
        for app in apps { Self.running(app.id).forEach { $0.terminate() } }
        for _ in 0..<30 where !Task.isCancelled && apps.contains(where: { !Self.running($0.id).isEmpty }) {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return apps.filter { Self.running($0.id).isEmpty }
    }

    @MainActor private static func running(_ id: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
    }

    @MainActor func reopen(_ apps: [FocusApp]) async {
        for app in apps where Self.running(app.id).isEmpty {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) else { continue }
            NSWorkspace.shared.openApplication(at: url, configuration: Self.inBackground, completionHandler: nil)
        }
    }

    @MainActor private static var inBackground: NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return configuration
    }

    // MARK: - Chrome

    func chromeTabs() async -> [FocusTab] {
        guard await !Self.running(Self.chrome).isEmpty else { return [] }
        // Inside Chrome's own block "tab" means a browser tab, so the separator is made outside it.
        let output = await Self.script(
            """
            on run
                set gap to character id 9
                set output to ""
                tell application "Google Chrome"
                    repeat with w in windows
                        if mode of w is "normal" then
                            set tabIDs to id of every tab of w
                            set tabURLs to URL of every tab of w
                            repeat with i from 1 to count of tabIDs
                                set output to output & (item i of tabIDs) & gap & (item i of tabURLs) & linefeed
                            end repeat
                        end if
                    end repeat
                end tell
                return output
            end run
            """)
        return (output ?? "").split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            return parts.count == 2 ? FocusTab(id: String(parts[0]), url: String(parts[1])) : nil
        }
    }

    /// A page with unsaved work can still stop this with its own warning.
    func closeTabs(_ tabs: [FocusTab]) async -> [FocusTab] {
        guard !tabs.isEmpty, await !Self.running(Self.chrome).isEmpty else { return [] }
        _ = await Self.script(
            """
            on run argv
                tell application "Google Chrome"
                    repeat with windowID in (id of every window)
                        try
                            set w to window id (contents of windowID)
                            repeat with i from (count of tabs of w) to 1 by -1
                                if argv contains ((id of tab i of w) as text) then close tab i of w
                            end repeat
                        end try
                    end repeat
                end tell
            end run
            """, tabs.map(\.id))
        try? await Task.sleep(for: .milliseconds(300))
        let open = Set(await chromeTabs().map(\.id))
        return tabs.filter { !open.contains($0.id) }
    }

    @MainActor func openInChrome(_ urls: [String]) async {
        // If Chrome was quit in the meantime, opening it again would be a surprise.
        guard !Self.running(Self.chrome).isEmpty, let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.chrome)
        else { return }
        let pages = urls.compactMap { URL(string: $0) }.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        guard !pages.isEmpty else { return }
        NSWorkspace.shared.open(pages, withApplicationAt: chrome, configuration: Self.inBackground, completionHandler: nil)
    }

    func sight() async -> FocusSight? {
        guard let app = await Self.frontApp() else { return nil }
        guard app.id == Self.chrome else { return FocusSight(app: app) }
        let url = await Self.script(#"tell application "Google Chrome" to get URL of active tab of front window"#, limit: 4)
        return FocusSight(app: app, url: url?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @MainActor private static func frontApp() -> FocusApp? { NSWorkspace.shared.frontmostApplication.flatMap(describe) }

    // MARK: - Shortcuts and appearance

    func shortcuts() async -> Set<String> {
        let output = await RoutineProcess.run("/usr/bin/shortcuts", ["list"]) ?? ""
        return Set(output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    func runShortcut(_ name: String) async -> Bool {
        await RoutineProcess.run("/usr/bin/shortcuts", ["run", name], limit: 30) != nil
    }

    func isDark() async -> Bool? {
        let output = await Self.script(#"tell application "System Events" to tell appearance preferences to get dark mode"#)
        return output.map { $0.contains("true") }
    }

    func setDark(_ dark: Bool) async -> Bool {
        await Self.script(
            """
            on run argv
                tell application "System Events" to tell appearance preferences to set dark mode to (item 1 of argv is "on")
            end run
            """, [dark ? "on" : "off"]) != nil
    }

    /// Values are always passed as arguments, never put into the script. The limit leaves time to answer
    /// macOS the first time it asks whether Friday may control an app.
    private static func script(_ source: String, _ arguments: [String] = [], limit: Double = 60) async -> String? {
        await RoutineProcess.run("/usr/bin/osascript", ["-e", source] + arguments, limit: limit)
    }

    // MARK: - Where Friday can speak

    func audioOutput() async -> AudioOutput? { HeadphoneCheck.currentOutput() }

    func router() async -> String? {
        guard let address = NetworkCheck.routerAddress(), let output = await RoutineProcess.run("/usr/sbin/arp", ["-n", address]) else { return nil }
        return RouterAddress.parse(output)
    }
}
