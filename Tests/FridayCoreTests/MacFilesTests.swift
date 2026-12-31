import Foundation
import Testing

@testable import FridayCore

/// A pretend home folder with its own Trash.
private final class Home: @unchecked Sendable {
    let path: String
    let trash: String
    let paths: MacPaths
    let approver = StubApprover(true)
    let server: ToolServer

    init() async throws {
        path = "/tmp/friday-home-\(UInt32.random(in: 0 ... .max))"
        trash = path + "-trash"
        let manager = FileManager.default
        for folder in ["Documents", "Downloads", ".ssh", "Library/Application Support/Friday", "Library/Mobile Documents/com~apple~CloudDocs"] {
            try manager.createDirectory(atPath: "\(path)/\(folder)", withIntermediateDirectories: true)
        }
        try manager.createDirectory(atPath: trash, withIntermediateDirectories: true)
        paths = MacPaths(home: path, own: ["\(path)/Library/Application Support/Friday", "/Applications/Friday.app"])
        server = ToolServer(approver: approver)
        let trash = trash
        await server.add(MacFiles.tools(paths: paths, trash: { try FileManager.default.moveItem(atPath: $0, toPath: "\(trash)/\(UUID().uuidString)-\(($0 as NSString).lastPathComponent)") }))
    }
    deinit { for folder in [path, trash] { try? FileManager.default.removeItem(atPath: folder) } }

    func write(_ name: String, _ text: String = "x") throws { try text.write(toFile: "\(path)/\(name)", atomically: false, encoding: .utf8) }
    func text(_ name: String) -> String? { try? String(contentsOfFile: "\(path)/\(name)", encoding: .utf8) }
    func trashed() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: trash)) ?? []).map { String($0.dropFirst(37)) }.sorted() }
}

private func isNever(_ risk: Risk) -> Bool { if case .never = risk { true } else { false } }
private func isTouchID(_ risk: Risk) -> Bool { if case .touchID = risk { true } else { false } }

@Suite struct MacPathsTests {
    @Test func followsLinksAndDots() async throws {
        let home = try await Home()
        let manager = FileManager.default
        try manager.createSymbolicLink(atPath: home.path + "/Documents/sneaky", withDestinationPath: home.path + "/Library/Application Support/Friday")
        try manager.createSymbolicLink(atPath: home.path + "/Documents/broken", withDestinationPath: "/nowhere/at/all")
        #expect(try home.paths.resolve("~/Documents/../Downloads/./new.txt") == home.path + "/Downloads/new.txt")
        #expect(try home.paths.resolve("~/Documents/sneaky/x") == home.path + "/Library/Application Support/Friday/x")
        // ".." after a link means the parent of where the link leads.
        #expect(try home.paths.resolve("~/Documents/sneaky/../x") == home.path + "/Library/Application Support/x")
        #expect(try home.paths.resolve("~/Documents/sneaky", followLast: false) == home.path + "/Documents/sneaky")
        #expect(throws: MacError.self) { try home.paths.resolve("~/Documents/broken") }
        for bad in ["", "Documents/a", "../a"] { #expect(throws: MacError.self) { try home.paths.resolve(bad) } }
        #expect(throws: MacError.self) { try home.paths.resolve("~/Documents/..", followLast: false) }
        #expect(isNever(home.paths.reading(try home.paths.resolve("~/Documents/sneaky/bridge"))))
    }

    @Test func protectsTheSystemAndFriday() async throws {
        let home = try await Home()
        let paths = home.paths
        for path in [
            "/", "/System/x", "/Library/x", "/etc/hosts", "/usr/local/bin/x", "/Users", home.path, home.path + "/Documents", home.path + "/Library", home.path + "/library/LaunchAgents/x.plist",
            home.path + "/.zshrc", home.path + "/.ssh/config", home.path + "/Library/Application Support/friday/x", "/Applications", "/Applications/Friday.app", "/Applications/Friday.app/Contents/x",
            "/Volumes/Disk", home.path + "/Library/Preferences/local.friday.assistant.plist",
        ] { #expect(isNever(paths.changing(path)), "\(path)") }
        for path in [home.path + "/Documents/a.txt", home.path + "/Projects", "/Volumes/Disk/a", "/Users/Shared/a", home.path + "/Library/Mobile Documents/com~apple~CloudDocs/a"] {
            #expect(paths.changing(path) == .none, "\(path)")
        }
        #expect(paths.changing("/Applications/Other.app") != .none)
        #expect(try paths.resolve("/System/Volumes/Data/Users/x") == "/Users/x")
    }

    @Test func secretsNeedTouchID() async throws {
        let home = try await Home()
        for path in ["/.ssh/id_ed25519", "/code/.env", "/Library/Keychains/login.keychain-db", "/a/server.pem", "/Library/Application Support/Google/Chrome/Default/Login Data"] {
            #expect(isTouchID(home.paths.reading(home.path + path)), "\(path)")
        }
        #expect(home.paths.reading(home.path + "/Documents/keynote.txt") == .none)
        #expect(isNever(home.paths.reading("/dev/zero")))
    }
}

@Suite struct MacFilesTests {
    @Test func writesWithoutAskingUnlessItReplaces() async throws {
        let home = try await Home()
        #expect(await !home.server.call("write_file", ["path": "~/Documents/a.txt", "text": "one"]).isError)
        #expect(await home.approver.asked.isEmpty)
        #expect(await !home.server.call("write_file", ["path": "~/Documents/a.txt", "text": "two"]).isError)
        #expect(await home.approver.asked == [.confirm("Replace \"a.txt\" in Documents? The old version goes to the Trash.")])
        #expect(home.text("Documents/a.txt") == "two" && home.trashed() == ["a.txt"])
        #expect(await home.server.call("write_file", ["path": "~/.zshrc", "text": "x"]).isError)
        #expect(await home.server.call("write_file", ["path": "~/Documents", "text": "x"]).isError)
    }

    @Test func sayingNoChangesNothing() async throws {
        let home = try await Home()
        try home.write("Documents/a.txt", "one")
        let server = ToolServer(approver: StubApprover(false))
        await server.add(MacFiles.tools(paths: home.paths, trash: { _ in Issue.record("trashed") }))
        #expect(await server.call("write_file", ["path": "~/Documents/a.txt", "text": "two"]).isError)
        #expect(await server.call("trash_files", ["paths": ["~/Documents/a.txt"]]).isError)
        #expect(home.text("Documents/a.txt") == "one")
    }

    @Test func trashNamesEverything() async throws {
        let home = try await Home()
        try home.write("Documents/a.txt")
        try FileManager.default.createDirectory(atPath: home.path + "/Documents/Old", withIntermediateDirectories: true)
        try home.write("Documents/Old/b.txt")
        #expect(await !home.server.call("trash_files", ["paths": ["~/Documents/a.txt", "~/Documents/Old"]]).isError)
        #expect(await home.approver.asked == [.touchID("Move \"a.txt\" in Documents and the folder \"Old\" in Documents with 1 item to the Trash?")])
        #expect(home.trashed() == ["Old", "a.txt"])
        for bad in ["~", "~/Documents", "~/Library/Application Support/Friday", "~/Documents/nothing"] {
            #expect(await home.server.call("trash_files", ["paths": [.string(bad)]]).isError, "\(bad)")
        }
        #expect(await home.approver.asked.count == 1)
        #expect(await home.server.call("trash_files", ["paths": .array(Array(repeating: "~/Documents/a", count: 21))]).isError)
    }

    @Test func trashingALinkLeavesWhatItPointsTo() async throws {
        let home = try await Home()
        try home.write("Documents/real.txt")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/Documents/link", withDestinationPath: home.path + "/Documents/real.txt")
        #expect(await !home.server.call("trash_files", ["paths": ["~/Documents/link"]]).isError)
        #expect(home.trashed() == ["link"] && home.text("Documents/real.txt") == "x")
    }

    @Test func stopsIfTheFileChangedWhileAsking() async throws {
        let home = try await Home()
        try home.write("Documents/a.txt", "one")
        struct Swapper: Approver {
            let change: @Sendable () -> Void
            func approve(_ risk: Risk) async -> Bool { change(); return true }
        }
        let server = ToolServer(approver: Swapper { try? home.write("Documents/a.txt", "something else") })
        await server.add(MacFiles.tools(paths: home.paths, trash: { _ in Issue.record("trashed") }))
        #expect(await server.call("trash_files", ["paths": ["~/Documents/a.txt"]]).isError)
    }

    @Test func movesAndCopies() async throws {
        let home = try await Home()
        try home.write("Downloads/a.txt", "a")
        try home.write("Documents/b.txt", "b")
        func move(_ from: String, _ to: String, copy: Bool = false) async -> ToolResult {
            await home.server.call("move_files", ["items": [["from": .string(from), "to": .string(to)]], "copy": .bool(copy)])
        }
        #expect(await !move("~/Downloads/a.txt", "~/Documents/a.txt").isError)
        #expect(await !move("~/Documents/a.txt", "~/Documents/c.txt", copy: true).isError)
        #expect(await home.approver.asked.isEmpty)
        #expect(home.text("Documents/a.txt") == "a" && home.text("Documents/c.txt") == "a" && home.text("Downloads/a.txt") == nil)
        #expect(await !move("~/Documents/a.txt", "~/Documents/b.txt").isError)
        #expect(await home.approver.asked.count == 1)
        #expect(home.text("Documents/b.txt") == "a" && home.trashed() == ["b.txt"])
        // Into a folder needs the name too, so nothing lands somewhere surprising.
        #expect(await move("~/Documents/b.txt", "~/Downloads").isError)
        #expect(await move("~/Documents/b.txt", "~/.ssh/b").isError)
        #expect(await move("~/Documents/b.txt", "~/Documents/b.txt").isError)
    }

    @Test func copyingASecretAsks() async throws {
        let home = try await Home()
        try home.write(".ssh/id_rsa", "key")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/Documents/innocent", withDestinationPath: home.path + "/.ssh/id_rsa")
        for source in ["~/.ssh/id_rsa", "~/Documents/innocent"] {
            _ = await home.server.call("move_files", ["items": [["from": .string(source), "to": .string("~/Documents/k\(source.count)")]], "copy": true])
        }
        #expect(await home.approver.asked.allSatisfy(isTouchID))
        #expect(await home.approver.asked.count == 2)
    }

    @Test func manyFilesAskOnce() async throws {
        let home = try await Home()
        var items: [JSON] = []
        for index in 0..<12 {
            try home.write("Downloads/\(index).txt")
            items.append(["from": .string("~/Downloads/\(index).txt"), "to": .string("~/Documents/\(index).txt")])
        }
        #expect(await !home.server.call("move_files", ["items": .array(items)]).isError)
        #expect(await home.approver.asked == [.confirm("Move 12 items to Documents? That's more than 10 files altogether.")])
        #expect(home.text("Documents/11.txt") == "x")
    }

    @Test func manySmallChangesAddUp() async throws {
        let home = try await Home()
        for index in 0..<11 { _ = await home.server.call("write_file", ["path": .string("~/Documents/\(index).txt"), "text": "x"]) }
        #expect(await home.approver.asked.count == 1)
    }

    @Test func readsInParts() async throws {
        let home = try await Home()
        try home.write("Documents/long.txt", (1...9_000).map { "line \($0)" }.joined(separator: "\r\n"))
        guard case .text(let first)? = await home.server.call("read_file", ["path": "~/Documents/long.txt"]).content.first else { return }
        #expect(first.hasPrefix("line 1\nline 2\n") && first.contains("Continue with start_line"))
        #expect(await home.server.call("read_file", ["path": "~/Documents/long.txt", "start_line": 9_000]) == .text("line 9000\n"))
        try Data([1, 0, 2]).write(to: URL(fileURLWithPath: home.path + "/Documents/data"))
        #expect(await home.server.call("read_file", ["path": "~/Documents/data"]).isError)
        #expect(await home.server.call("read_file", ["path": "~/Documents"]).isError)
        #expect(await home.server.call("read_file", ["path": "~/Library/Application Support/Friday/x"]).isError)
    }

    @Test func listsAndMakesFolders() async throws {
        let home = try await Home()
        #expect(await !home.server.call("make_folder", ["path": "~/Documents/One/Two"]).isError)
        try home.write("Documents/One/note.txt", "hello")
        guard case .text(let text)? = await home.server.call("list_folder", ["path": "~/Documents/One"]).content.first else { return }
        #expect(text.contains("Two/") && text.contains("note.txt  5 bytes"))
        #expect(await home.server.call("make_folder", ["path": "/Library/x"]).isError)
        #expect(await home.server.call("list_folder", ["path": "~/Library/Application Support/Friday"]).isError)
    }
}
