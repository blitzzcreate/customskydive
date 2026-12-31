import AppKit
import FridayCore

/// What Claude can do with the Mac: apps, the screen, mouse, keyboard and files.
enum MacTools {
    static func all() -> [Tool] {
        let home = NSHomeDirectory()
        let paths = MacPaths(home: home, own: [Bundle.main.bundlePath, home + "/Library/Application Support/Friday"])
        let files = MacFiles.tools(
            paths: paths,
            trash: { path in try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) },
            readDocument: { path in MacFinding.documentText(path) })
        let screen = MacScreen()
        return [open(paths), quit()] + looking(screen) + MacActions(screen: screen).tools() + [find(paths)] + files
    }

    static let app: JSON = ["type": "string", "description": "An open app's name. Leave out for the app in front."]

    // MARK: - Apps

    private enum Opening: Sendable {
        case app(URL, String)
        case link(URL)
        case file(String, with: URL?)
    }

    private static func open(_ paths: MacPaths) -> Tool {
        MacTool.checked(
            "open_item",
            "Opens an app, a website, or a file or folder, and brings it to the front. Also how to switch to an app that's already open. "
                + "System Settings pages work too, such as x-apple.systempreferences:com.apple.Displays-Settings.extension.",
            properties: [
                "item": ["type": "string", "description": "An app's name, a web address, or a full path."],
                "with_app": ["type": "string", "description": "Opens a file in this app instead of the usual one."],
            ], required: ["item"],
            check: { input -> (Risk, Opening) in
                let item = input["item"].string ?? ""
                if let link = MacRisk.link(from: item) { return (MacRisk.open(link), .link(link)) }
                if item.hasPrefix("/") || item.hasPrefix("~") {
                    return try await judge(paths.resolve(item), with: input["with_app"].string, paths: paths)
                }
                let (name, link) = try await installed(item)
                let path = try paths.resolve(link.path)
                return (MacRisk.openFile(path, isFolder: true, isExecutable: false, isTrustedApp: MacFinding.isTrusted(path)), .app(link, name))
            },
            run: { opening, _ in
                let options = NSWorkspace.OpenConfiguration()
                switch opening {
                case .app(let link, let name):
                    _ = try await NSWorkspace.shared.openApplication(at: link, configuration: options)
                    return .text("\(name) is open.")
                case .link(let link):
                    _ = try await NSWorkspace.shared.open(link, configuration: options)
                    return .text("Opened it.")
                case .file(let path, let app):
                    guard try paths.resolve(path) == path else { throw MacError.changed }
                    let file = URL(fileURLWithPath: path)
                    if let app {
                        _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: options)
                    } else {
                        _ = try await NSWorkspace.shared.open(file, configuration: options)
                    }
                    return .text("Opened \(file.lastPathComponent).")
                }
            })
    }

    private static func installed(_ name: String) async throws -> (String, URL) {
        let apps = await MacFinding.apps()
        guard let match = MacApps.best(name, in: Array(apps.keys)), let link = apps[match] else {
            throw MacError("I can't find an app called \(name). For a file, use find_files to get its path.")
        }
        return (match, link)
    }

    private static func judge(_ path: String, with name: String?, paths: MacPaths) async throws -> (Risk, Opening) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { throw MacError("There's nothing at that path.") }
        var chosen: URL?, handler: (name: String, bundleID: String?)?
        if let name {
            let (match, link) = try await installed(name)
            chosen = link
            handler = (name: match, bundleID: Bundle(url: link)?.bundleIdentifier)
        }
        let isExecutable = FileManager.default.isExecutableFile(atPath: path)
        let opening = MacRisk.openFile(
            path, isFolder: isFolder.boolValue, isExecutable: isExecutable, isTrustedApp: MacFinding.isTrusted(path), with: handler)
        var risk = MacRisk.stricter(paths.reading(path), opening)
        // The user's usual app for this kind of file could be a terminal.
        if chosen == nil, !path.lowercased().hasSuffix(".app"), let usual = NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: path)),
            MacApps.runsCommands(Bundle(url: usual)?.bundleIdentifier)
        {
            let app = usual.deletingPathExtension().lastPathComponent
            risk = MacRisk.stricter(risk, .never("\(app) would run it. Use with_app to pick another app"))
        }
        return (risk, .file(path, with: chosen))
    }

    private static func quit() -> Tool {
        MacTool.checked(
            "quit_app", "Quits an app the normal way, so it can still ask about unsaved work.", properties: ["app": app], required: ["app"],
            check: { input -> (Risk, pid_t) in
                let pid = try await MacScreen.app(named: input["app"].string)
                let target = MacTarget(pid: pid)
                return (MacRisk.quit(target.appName, bundleID: target.bundleID), pid)
            },
            run: { pid, _ in
                guard let app = NSRunningApplication(processIdentifier: pid) else { return .text("It's already closed.") }
                let name = app.localizedName ?? "The app"
                _ = app.terminate()
                for _ in 0..<30 {
                    // `isTerminated` only updates on the main thread, so this asks the system.
                    if kill(pid, 0) != 0 { return .text("\(name) has quit.") }
                    try await Task.sleep(for: .milliseconds(100))
                }
                return .text("\(name) hasn't quit yet. It may be asking about unsaved work, which is for the user to answer.")
            })
    }

    // MARK: - Looking

    private static func looking(_ screen: MacScreen) -> [Tool] {
        [
            Tool("list_windows", "Lists open apps and their windows. Press a window's id to bring it forward.", run: { _ in .text(try await screen.list()) }),
            Tool(
                "read_screen",
                "Reads the front window of an app as a text outline, with an id for everything you can press or type in. Use this first to see what's on screen; "
                    + "it's faster than a picture. Ids work until that part of the window changes.",
                properties: ["app": app, "find": ["type": "string", "description": "Only shows things containing these words."]],
                run: { input in .text(try await screen.read(app: input["app"].string, find: input["find"].string)) }),
            Tool(
                "look_at_screen", "Takes a picture of the front window. Use it when read_screen isn't enough, such as for images, charts, video or drawings.",
                properties: ["app": app, "whole_screen": ["type": "boolean", "description": "Shows the whole display instead of one window."]],
                run: { input in try await screen.look(app: input["app"].string, wholeScreen: input["whole_screen"].bool ?? false) }),
        ]
    }

    private static func find(_ paths: MacPaths) -> Tool {
        Tool(
            "find_files", "Finds files and folders by name with Spotlight, newest first. Returns full paths.",
            properties: [
                "name": ["type": "string", "description": "Part of the name."],
                "folder": ["type": "string", "description": "Where to look. Defaults to the home folder."],
            ], required: ["name"],
            run: { input in
                let name = (input["name"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { throw MacError("Tell me part of the file's name.") }
                let folder = try paths.resolve(input["folder"].string ?? "~")
                var found: [(date: Date, line: String)] = []
                for path in try await MacFinding.files(named: name, in: folder, paths: paths).prefix(1_000) {
                    if let info = MacFiles.describe(path) { found.append((info.date, "\(path)\(info.isFolder ? "/" : "")  \(info.details)")) }
                }
                guard !found.isEmpty else { return .text("Nothing found with that name.") }
                found.sort { $0.date > $1.date }
                let more = found.count > 40 ? "\n…and \(found.count - 40) more. Use a longer name to narrow it down." : ""
                return .text(found.prefix(40).map(\.line).joined(separator: "\n") + more)
            })
    }
}
