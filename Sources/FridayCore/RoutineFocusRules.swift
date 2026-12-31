import Foundation

public struct FocusApp: Codable, Hashable, Sendable {
    /// The bundle identifier, such as "com.hnc.Discord".
    public var id: String
    public var name: String
    /// The app's own category, such as "public.app-category.social-networking".
    public var category: String?

    public init(id: String, name: String, category: String? = nil) {
        self.id = id
        self.name = name
        self.category = category
    }
}

public struct FocusTab: Codable, Hashable, Sendable {
    public var id: String
    public var url: String
    public init(id: String, url: String) {
        self.id = id
        self.url = url
    }
    var host: String { FocusList.host(url) ?? "" }
}

/// What the user is looking at: the app in front, and the page if that's Chrome.
public struct FocusSight: Equatable, Sendable {
    public var app: FocusApp
    public var url: String?
    public init(app: FocusApp, url: String? = nil) {
        self.app = app
        self.url = url
    }
}

/// What counts as a distraction, from a Markdown file the user can edit.
struct FocusList: Equatable, Sendable {
    static let fileName = "Focus list.md"
    static let standard = """
        # Focus list

        Friday closes these when focus mode starts. Games and social apps are caught by their type, even if they aren't listed.
        Add or remove lines as you like.

        ## Apps

        - Discord
        - Messages
        - WhatsApp
        - Telegram
        - Signal
        - Messenger
        - TV
        - Netflix
        - Steam
        - Epic Games Launcher
        - Roblox
        - Minecraft

        ## Websites

        - youtube.com
        - netflix.com
        - twitch.tv
        - hulu.com
        - disneyplus.com
        - primevideo.com
        - max.com
        - hbomax.com
        - tiktok.com
        - instagram.com
        - facebook.com
        - messenger.com
        - x.com
        - twitter.com
        - reddit.com
        - snapchat.com
        - threads.net
        - threads.com
        - pinterest.com
        - tumblr.com
        - bsky.app
        - discord.com
        - web.whatsapp.com
        - web.telegram.org
        - messages.google.com
        - roblox.com
        - chess.com
        - coolmathgames.com
        - poki.com

        ## Always allowed

        - music.youtube.com
        - studio.youtube.com
        - Spotify
        - Music

        """

    enum Kind: String, CaseIterable { case apps = "Apps", websites = "Websites", allowed = "Always allowed" }

    var apps: [String], websites: [String], allowed: [String]

    init(_ text: String) {
        let page = RoutineSections(text)
        func items(_ kind: Kind) -> [String] {
            page.sections.filter { RoutineText.key($0.title) == RoutineText.key(kind.rawValue) }.flatMap(\.items)
        }
        apps = items(.apps)
        websites = items(.websites)
        allowed = items(.allowed)
    }

    /// Losing one of these would hurt more than a distraction does.
    private static let untouchable: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.systempreferences", "com.google.chrome", "com.apple.safari", "local.friday.assistant",
        "com.apple.loginwindow", "com.apple.shortcuts", "com.apple.terminal",
    ]

    /// - Parameter work: What the user said they're working on. Never closed.
    func isDistraction(_ app: FocusApp, work: [String] = []) -> Bool {
        guard !Self.untouchable.contains(app.id.lowercased()) else { return false }
        let name = RoutineText.key(app.name)
        guard !name.isEmpty, !allowed.contains(where: { RoutineText.key($0) == name }), !Self.names(work, include: name) else { return false }
        if apps.contains(where: { RoutineText.key($0) == name || $0.lowercased() == app.id.lowercased() }) { return true }
        let category = app.category?.lowercased() ?? ""
        return category.contains("social-networking") || category.hasSuffix("games")
    }

    /// The listed site this page belongs to, such as "youtube.com".
    func distractingSite(_ url: String, work: [String] = []) -> String? {
        guard let host = Self.host(url) else { return nil }
        func best(_ sites: [String]) -> String? {
            sites.compactMap(Self.host).filter { host == $0 || host.hasSuffix(".\($0)") }.max { $0.count < $1.count }
        }
        guard let site = best(websites) else { return nil }
        // The more exact entry wins, so music.youtube.com can be allowed while youtube.com isn't.
        if let exception = best(allowed), exception.count >= site.count { return nil }
        return Self.names(work, include: RoutineText.key(Self.title(site))) ? nil : site
    }

    /// "https://www.YouTube.com/watch" and "youtube.com" both give "youtube.com".
    static func host(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let full = text.contains("://") ? text : "https://\(text)"
        guard let url = URL(string: full), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
            var host = url.host?.lowercased(), host.contains(".")
        else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// "youtube.com" is read aloud as "YouTube".
    static func title(_ site: String) -> String {
        if let title = titles[site] { return title }
        var parts = site.split(separator: ".").dropLast()
        // "bbc.co.uk" is BBC, not Co.
        if parts.count > 1, ["co", "com", "org", "ac"].contains(parts.last) { parts.removeLast() }
        return parts.last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? site
    }

    private static let titles = [
        "youtube.com": "YouTube", "tiktok.com": "TikTok", "x.com": "X", "twitter.com": "Twitter", "web.whatsapp.com": "WhatsApp",
        "web.telegram.org": "Telegram", "messages.google.com": "Google Messages", "disneyplus.com": "Disney Plus",
        "primevideo.com": "Prime Video", "bsky.app": "Bluesky", "chess.com": "Chess.com", "coolmathgames.com": "Coolmath Games",
    ]

    private static func names(_ work: [String], include name: String) -> Bool {
        work.contains { item in
            let item = RoutineText.key(host(item).map(title) ?? item)
            return item == name || (min(item.count, name.count) >= 4 && (item.contains(name) || name.contains(item)))
        }
    }

    /// Adds or removes one entry, keeping the rest of the file as it was.
    static func edit(_ text: String, add: Bool, _ item: String, to kind: Kind?) throws -> String {
        let site = item.contains(" ") ? nil : host(item)
        let item = site ?? String(RoutineText.oneLine(item).prefix(60))
        guard RoutineText.key(item).count >= 2 || site != nil else { throw RoutineError("Which app or website?") }
        let kind = kind ?? (site == nil ? .apps : .websites)
        var page = RoutineSections(text)
        func same(_ line: String) -> Bool {
            let entry = RoutineSections("## x\n\(line)").sections[0].items.first
            guard let entry else { return false }
            if RoutineText.key(host(entry) ?? entry) == RoutineText.key(item) { return true }
            // "YouTube" means youtube.com, but not music.youtube.com.
            guard site == nil, let page = host(entry), titles[page] != nil || page.split(separator: ".").count == 2 else { return false }
            return RoutineText.key(title(page)) == RoutineText.key(item)
        }
        // It can only be in one place at a time.
        var removed = false
        for index in page.sections.indices {
            let kept = page.sections[index].lines.filter { !same($0) }
            removed = removed || kept.count < page.sections[index].lines.count
            page.sections[index].lines = kept
        }
        if add {
            if let index = page.sections.firstIndex(where: { RoutineText.key($0.title) == RoutineText.key(kind.rawValue) }) {
                while page.sections[index].lines.last?.isEmpty == true { page.sections[index].lines.removeLast() }
                if page.sections[index].items.isEmpty { page.sections[index].lines.append("") }
                page.sections[index].lines.append("- \(item)")
            } else {
                page.sections.append(.init(title: kind.rawValue, lines: ["", "- \(item)"]))
            }
        } else if !removed {
            throw RoutineError("\(item) isn't on the focus list.")
        }
        return page.text
    }
}

/// One stretch of focus, saved as it goes so everything can be put back even after a restart.
struct FocusSession: Codable, Equatable, Sendable {
    var started: Date
    var ends: Date?
    var goal: String
    var work: [String]
    var quietedNotifications = false
    var closedApps: [FocusApp] = []
    var closedTabs: [String] = []
}

/// Decides when to nudge, and how often.
struct FocusGuard: Equatable, Sendable {
    static let firstNudgeGap: TimeInterval = 60
    static let repeatNudgeGap: TimeInterval = 300

    private var current: String?
    private var nudged: [String: Date] = [:]
    private var allowedUntil: [String: Date] = [:]
    private var count = 0
    private(set) var lastNudged: String?

    /// - Parameter name: The distraction in front, or nil when the user is working.
    mutating func see(_ name: String?, now: Date, honorific: String) -> String? {
        let arrived = name != current
        current = name
        guard let name else { return nil }
        if let end = allowedUntil[name] {
            if end > now { return nil }
            allowedUntil[name] = nil
            return nudge(name, now, "That's your few minutes on \(name), \(honorific). Shall we get back to it?")
        }
        if let last = nudged[name], now.timeIntervalSince(last) < (arrived ? Self.firstNudgeGap : Self.repeatNudgeGap) { return nil }
        let lines = [
            "I believe we were working, \(honorific). What's \(name) for?",
            "\(name), \(honorific)? What's the reason?",
            "A small detour to \(name), \(honorific). Is it for work?",
        ]
        return nudge(name, now, lines[count % lines.count])
    }

    private mutating func nudge(_ name: String, _ now: Date, _ line: String) -> String {
        nudged[name] = now
        lastNudged = name
        count += 1
        return line
    }

    /// Returns what was allowed. Falls back to the last nudge when the name isn't recognizable.
    mutating func allow(_ name: String?, until: Date) -> String? {
        let wanted = RoutineText.key(name.flatMap { FocusList.host($0).map(FocusList.title) } ?? name ?? "")
        let known = [current, lastNudged].compactMap { $0 }.first { RoutineText.key($0) == wanted }
        guard let allowed = known ?? (wanted.isEmpty ? lastNudged : name.map { FocusList.host($0).map(FocusList.title) ?? RoutineText.oneLine($0) }) else { return nil }
        allowedUntil[allowed] = until
        return allowed
    }
}
