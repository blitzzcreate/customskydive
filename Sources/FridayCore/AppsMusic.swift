import Foundation

/// Tools for the Music and Spotify apps on this Mac.
public enum AppsMusic {
    struct Status: Equatable, Sendable {
        var app: AppsApp
        var state: String
        var volume: Int
        var title = "", artist = "", album = ""
        var position = 0, length = 0

        init?(_ app: AppsApp, _ row: [String]) {
            guard row.count >= 7, let volume = Int(row[1]) else { return nil }
            self.app = app
            self.volume = volume
            state = row[0]
            title = AppsText.clean(row[2])
            artist = AppsText.clean(row[3])
            album = AppsText.clean(row[4])
            position = Int(row[5]) ?? 0
            length = Int(row[6]) ?? 0
        }

        var description: String {
            func clock(_ seconds: Int) -> String { "\(seconds / 60):\(seconds % 60 < 10 ? "0" : "")\(seconds % 60)" }
            var text = "\(app.rawValue) is \(state), volume \(volume)"
            if !title.isEmpty { text += ": \(AppsText.quoted(title))" + (artist.isEmpty ? "" : " by \(artist)") }
            if !album.isEmpty { text += ", from \(album)" }
            return text + (length > 0 ? ", \(clock(position)) of \(clock(length))" : "") + "."
        }
    }

    /// The app the user asked for, or the one that's playing, or the only one open.
    static func choose(_ requested: String?, open: [Status], installed: [AppsApp]) throws -> AppsApp {
        if let app = requested.flatMap({ name in [AppsApp.music, .spotify].first { $0.rawValue.lowercased() == name.lowercased() } }) { return app }
        let playing = open.filter { $0.state == "playing" }
        if playing.count == 1 { return playing[0].app }
        if open.count == 1 { return open[0].app }
        if open.isEmpty, installed.count == 1 { return installed[0] }
        throw AppsError("I can't tell whether to use Music or Spotify. Ask the user, then pass it as \"app\".")
    }

    /// Accepts a spotify: address or an open.spotify.com link, and nothing else.
    static func spotifyURI(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = URLComponents(string: text), link.scheme == "https", link.host == "open.spotify.com" {
            let parts = link.path.split(separator: "/").filter { !$0.hasPrefix("intl-") }
            text = "spotify:" + parts.joined(separator: ":")
        }
        let pattern = #"^spotify:(track|album|artist|playlist|episode|show):[A-Za-z0-9]{22}$"#
        return text.range(of: pattern, options: .regularExpression) == nil ? nil : text
    }

    struct Song: Equatable, Sendable { var id: String, title: String, artist: String, album: String }

    /// Prefers an exact title, then one that starts the same way, such as "Hello (Live)".
    static func best(_ songs: [Song], title: String, artist: String?) -> Song? {
        let title = AppsText.folded(title), artist = artist.map(AppsText.folded)
        let possible = songs.filter { song in artist.map { AppsText.folded(song.artist).contains($0) } ?? true }
        return possible.first { AppsText.folded($0.title) == title }
            ?? possible.first { AppsText.folded($0.title).hasPrefix(title) } ?? possible.first
    }

    static func status(_ app: AppsApp, _ host: AppsHost) async throws -> Status? {
        guard host.isRunning(app) else { return nil }
        return try await host.run(app, statusScript(app)).first.flatMap { Status(app, $0) }
    }

    public static func tools(_ host: AppsHost, ducker: AppsDucker) -> [Tool] {
        let app = JSON.choice(["Music", "Spotify"], "Leave out to use whichever is playing.")

        /// What's open now, with the volume the user chose rather than the one Friday lowered it to.
        @Sendable func open() async throws -> [Status] {
            var found: [Status] = []
            var problem: Error?
            for app in [AppsApp.music, .spotify] {
                do {
                    guard var status = try await status(app, host) else { continue }
                    if let volume = ducker.chosenVolume(app) { status.volume = volume }
                    found.append(status)
                } catch is CancellationError { throw CancellationError() } catch { problem = error }
            }
            if found.isEmpty, let problem { throw problem }
            return found
        }
        @Sendable func target(_ input: JSON) async throws -> AppsApp {
            if let name = input.text("app") { return try choose(name, open: [], installed: []) }
            return try choose(nil, open: try await open(), installed: [AppsApp.music, .spotify].filter(host.isInstalled))
        }

        return [
            Tool("music_status", "Says what's playing in the Mac's Music and Spotify apps, and their volume.") { _ in
                let lines = try await open().map(\.description)
                return .text(lines.isEmpty ? "Neither Music nor Spotify is open." : lines.joined(separator: "\n"))
            },
            Tool(
                "music_control", "Plays, pauses or skips in the Mac's Music or Spotify app. To pick something to play, use music_play or spotify_play.",
                properties: ["action": .choice(["play", "pause", "next", "previous"], "What to do."), "app": app], required: ["action"]
            ) { input in
                guard let action = input["action"].string, ["play", "pause", "next", "previous"].contains(action) else {
                    return .error("The action has to be play, pause, next or previous.")
                }
                let app = try await target(input)
                // Only playing is worth opening an app for.
                guard action == "play" || host.isRunning(app) else { return .error("\(app.rawValue) isn't open.") }
                _ = try await host.run(app, controlScript(app), [action])
                return .text("Done in \(app.rawValue).")
            },
            Tool(
                "music_volume", "Sets the volume of the Music or Spotify app, not the whole Mac. For \"a bit quieter\", check music_status first.",
                properties: ["volume": .field("integer", "0 to 100."), "app": app], required: ["volume"]
            ) { input in
                guard let volume = input["volume"].int, (0...100).contains(volume) else { return .error("The volume has to be from 0 to 100.") }
                let app = try await target(input)
                guard host.isRunning(app) else { return .error("\(app.rawValue) isn't open.") }
                // While the music is lowered for talking, the new volume waits until that's over.
                if !ducker.choose(volume, for: app) { _ = try await host.run(app, volumeScript(app), [String(volume)]) }
                return .text("\(app.rawValue) is set to \(volume).")
            },
            Tool(
                "music_play",
                "Finds a song or playlist in the user's own Music library and plays it. It can't search all of Apple Music. Give a song or a playlist, not both.",
                properties: [
                    "song": .field("string", "The song's title only."), "artist": .field("string", "Narrows down the song."),
                    "playlist": .field("string", "A playlist's name."),
                ]
            ) { input in
                if let name = input.text("playlist") {
                    guard let row = try await host.run(.music, playlistScript, [name]).first, !row[0].isEmpty else {
                        return .error("There's no playlist called \(AppsText.gist(name, limit: 60)) in Music.")
                    }
                    return .text("Playing the playlist \(row[0]) in Music.")
                }
                guard let title = input.text("song") else { return .error("Give a song or a playlist.") }
                let songs = try await host.run(.music, searchScript, [title]).filter { $0.count >= 4 }
                    .map { Song(id: $0[0], title: $0[1], artist: $0[2], album: $0[3]) }
                guard let song = best(songs, title: title, artist: input.text("artist")) else { return .error("That song isn't in the user's Music library.") }
                try Task.checkCancellation()
                _ = try await host.run(.music, playSongScript, [song.id])
                return .text("Playing \(AppsText.quoted(song.title)) by \(song.artist) in Music.")
            },
            Tool(
                "spotify_play",
                "Plays something in the Mac's Spotify app from its Spotify address. It can't search, so find the address with the Spotify connector if there is one, or use spotify_search_page.",
                properties: ["uri": .field("string", "Like spotify:track:… or an open.spotify.com link. Never make one up.")], required: ["uri"]
            ) { input in
                guard let uri = spotifyURI(input["uri"].string ?? "") else { return .error("That isn't a Spotify address for a song, album, artist, playlist, episode or show.") }
                _ = try await host.run(.spotify, spotifyPlayScript, [uri])
                return .text("Spotify is playing it.")
            },
            Tool(
                "spotify_search_page", "Opens Spotify's search page with the words filled in, so the user can pick. Use only when the Spotify connector isn't available.",
                properties: ["query": .field("string", "What to search for.")], required: ["query"]
            ) { input in
                guard host.isInstalled(.spotify) else { return .error("Spotify isn't installed on this Mac.") }
                guard let query = input.text("query")?.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                    let page = URL(string: "spotify:search:\(query)")
                else { return .error("That can't be searched for.") }
                try await host.open(page)
                return .text("The search is open in Spotify. Nothing is playing yet.")
            },
        ]
    }

    // MARK: - Scripts

    /// `app` is always one of our own two, never text from outside.
    private static func statusScript(_ app: AppsApp) -> String {
        AppsScript.helpers + """
            on run argv
                if application id "\(app.bundleID)" is not running then return ""
                set {trackName, artistName, albumName, trackPosition, trackLength} to {"", "", "", 0, 0}
                tell application id "\(app.bundleID)"
                    set stateText to "stopped"
                    if player state is playing then set stateText to "playing"
                    if player state is paused then set stateText to "paused"
                    set theVolume to sound volume
                    if stateText is not "stopped" then
                        try
                            set trackName to name of current track
                            set artistName to artist of current track
                            set albumName to album of current track
                            set trackPosition to (player position) div 1
                            set trackLength to (duration of current track) div \(app == .spotify ? 1000 : 1)
                        end try
                    end if
                end tell
                return stateText & fieldMark & (theVolume as text) & fieldMark & trackName & fieldMark & artistName & fieldMark & albumName & fieldMark & (trackPosition as text) & fieldMark & (trackLength as text)
            end run
            """
    }

    private static func controlScript(_ app: AppsApp) -> String {
        """
        on run argv
            set theAction to item 1 of argv
            tell application id "\(app.bundleID)"
                if theAction is "play" then
                    play
                else if theAction is "pause" then
                    pause
                else if theAction is "next" then
                    next track
                else if theAction is "previous" then
                    previous track
                end if
            end tell
            return "done"
        end run
        """
    }

    private static func volumeScript(_ app: AppsApp) -> String {
        """
        on run argv
            set theVolume to (item 1 of argv) as integer
            tell application id "\(app.bundleID)" to set sound volume to theVolume
            return "done"
        end run
        """
    }

    private static let searchScript = AppsScript.helpers + """
        on run argv
            set theTitle to item 1 of argv
            set outText to ""
            tell application id "com.apple.Music"
                set foundTracks to search library playlist 1 for theTitle only names
                set lastIndex to count of foundTracks
                if lastIndex > 50 then set lastIndex to 50
                repeat with i from 1 to lastIndex
                    set oneTrack to item i of foundTracks
                    set outText to outText & (persistent ID of oneTrack) & fieldMark & (name of oneTrack) & fieldMark & (artist of oneTrack) & fieldMark & (album of oneTrack) & rowMark
                end repeat
            end tell
            return outText
        end run
        """

    private static let playSongScript = """
        on run argv
            set trackID to item 1 of argv
            tell application id "com.apple.Music" to play (first track of library playlist 1 whose persistent ID is trackID)
            return "done"
        end run
        """

    private static let playlistScript = """
        on run argv
            set wantedName to item 1 of argv
            tell application id "com.apple.Music"
                set foundLists to every playlist whose name is wantedName
                if (count of foundLists) is 0 then set foundLists to every playlist whose name contains wantedName
                if (count of foundLists) is 0 then return ""
                set oneList to item 1 of foundLists
                play oneList
                return (name of oneList) as text
            end tell
        end run
        """

    private static let spotifyPlayScript = """
        on run argv
            set theAddress to item 1 of argv
            tell application id "com.spotify.client" to play track theAddress
            return "done"
        end run
        """
}
