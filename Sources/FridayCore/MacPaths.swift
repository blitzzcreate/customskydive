import Foundation

/// Works out where a path really leads and what Friday may do there.
public struct MacPaths: Sendable {
    let home: String
    /// Friday's app, settings and data.
    let own: [String]

    /// - Parameter own: Friday's own app and folders, which Claude can't open or change.
    public init(home: String, own: [String]) {
        self.home = (try? Self.real(home)) ?? home
        self.own = own.map { (try? Self.real($0)) ?? $0 }
    }

    // MARK: - Resolving

    /// Follows every link and "..", the same way the system will. New files keep their name inside a real folder.
    /// - Parameter followLast: False to act on a link itself rather than what it points to.
    public func resolve(_ path: String, followLast: Bool = true) throws -> String {
        var path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" || path.hasPrefix("~/") { path = home + path.dropFirst(1) }
        guard path.hasPrefix("/"), !path.contains("\0") else {
            throw MacError("I need the full path, starting with a slash or a tilde.")
        }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if !followLast {
            let last = (path as NSString).lastPathComponent
            guard ![".", "..", "/"].contains(last) else { throw MacError("I need the name of a file or folder.") }
            let folder = try Self.real((path as NSString).deletingLastPathComponent)
            return Self.join(folder, last)
        }
        return try Self.real(path)
    }

    private static func join(_ folder: String, _ name: String) -> String { folder == "/" ? "/" + name : folder + "/" + name }

    private static func real(_ path: String) throws -> String {
        var current = "/"
        for part in path.split(separator: "/").map(String.init) where part != "." {
            if part == ".." {
                current = (current as NSString).deletingLastPathComponent
                continue
            }
            let next = join(current, part)
            if let resolved = realpath(next, nil) {
                current = String(cString: resolved)
                free(resolved)
            } else if exists(next) {
                throw MacError("I can't open \(part). It may be a link to something that isn't there.")
            } else {
                current = next
            }
        }
        // Another name for the same disk.
        let data = "/System/Volumes/Data"
        if current.lowercased().hasPrefix(data.lowercased() + "/") { current = String(current.dropFirst(data.count)) }
        return current
    }

    /// True for links too, even broken ones.
    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    // MARK: - Rules

    /// macOS treats "library" and "Library" as the same folder, so comparisons do too.
    private static func plain(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
    private static func isInside(_ path: String, _ folder: String) -> Bool {
        let (path, folder) = (plain(path), plain(folder))
        return path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/")
    }
    /// Folder names below `folder`, lowercased. Nil if it's somewhere else.
    private static func parts(_ path: String, below folder: String) -> [String]? {
        guard isInside(path, folder) else { return nil }
        return plain(path).dropFirst(plain(folder).count).split(separator: "/").map(String.init)
    }

    /// Whether it's Friday's own app or data, or a folder that holds it.
    public func isOwn(_ path: String) -> Bool {
        own.contains { Self.isInside(path, $0) } || Self.plain((path as NSString).lastPathComponent).hasPrefix("local.friday.assistant")
    }

    private static let ownReason = "Friday's own app, settings and data can't be touched"

    public func reading(_ path: String) -> Risk {
        if isOwn(path) { return .never(Self.ownReason) }
        if ["/dev", "/.vol", "/proc", "/net"].contains(where: { Self.isInside(path, $0) }) { return .never("that isn't a normal file") }
        let parts = Self.plain(path).split(separator: "/").map(String.init), name = parts.last ?? ""
        let secretFolders: Set = [".ssh", ".gnupg", ".aws", ".kube", ".docker", "keychains", ".password-store", ".claude"]
        let secretNames: Set = [".netrc", ".env", ".npmrc", ".pypirc", ".git-credentials", ".pgpass", "login data", "cookies", "cookies.sqlite", "logins.json", "key4.db", ".claude.json", "credentials", "cookies.binarycookies"]
        let secretKinds: Set = ["pem", "key", "p12", "pfx", "kdbx", "keychain", "keychain-db", "ppk", "1pux", "agekey"]
        if !secretFolders.isDisjoint(with: parts) || secretNames.contains(name) || name.hasPrefix(".env.") || name.hasPrefix("id_rsa") || name.hasPrefix("id_ed25519")
            || secretKinds.contains((name as NSString).pathExtension)
        {
            return .touchID("Use \(Self.name(path)), which can hold passwords or keys?")
        }
        return .none
    }

    /// Adding or changing something at this exact path.
    public func changing(_ path: String) -> Risk {
        if isOwn(path) || own.contains(where: { Self.isInside($0, path) }) && !Self.isInside(home, path) { return .never(Self.ownReason) }
        let system = Risk.never("that's part of macOS or an app's own data")
        if Self.isInside(home, path) { return .never("that holds the whole home folder") }
        if let parts = Self.parts(path, below: home) {
            if parts[0].hasPrefix(".") { return .never("hidden files in the home folder control how apps and commands work") }
            if parts[0] == "library" {
                // iCloud Drive and other synced folders live here.
                guard parts.count >= 4, ["mobile documents", "cloudstorage"].contains(parts[1]) else { return system }
            } else if parts.count == 1, ["desktop", "documents", "downloads", "movies", "music", "pictures", "public", "applications"].contains(parts[0]) {
                return .never("that's one of the Mac's standard folders")
            }
            if parts.contains(where: { $0.hasPrefix(".") }) { return .confirm("Change \(Self.name(path)), which is normally hidden?") }
            return .none
        }
        if let parts = Self.parts(path, below: "/Applications") {
            return parts.isEmpty ? system : .confirm("Change \(Self.name(path)) in Applications?")
        }
        for shared in ["/Users/Shared", "/private/tmp", "/private/var/folders", "/tmp"] {
            if let parts = Self.parts(path, below: shared) { return parts.isEmpty ? system : .none }
        }
        // Other disks, but not the disk itself.
        if let parts = Self.parts(path, below: "/Volumes"), parts.count >= 2 { return .none }
        return system
    }

    /// Files taken back out of the Trash are fine to move, even though it's a hidden folder.
    func movingAway(_ path: String) -> Risk {
        if let parts = Self.parts(path, below: home), parts.count >= 2, parts[0] == ".trash" { return .none }
        return changing(path)
    }

    /// "report.pdf" in Downloads.
    static func name(_ path: String) -> String {
        let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let name = MacText.quoted((path as NSString).lastPathComponent, limit: 100)
        return folder.isEmpty || folder == "/" ? name : "\(name) in \(MacText.short(folder, limit: 50))"
    }

    /// "~/Documents/a.txt", for showing Claude.
    func short(_ path: String) -> String { Self.isInside(path, home) ? "~" + path.dropFirst(home.count) : path }
}
