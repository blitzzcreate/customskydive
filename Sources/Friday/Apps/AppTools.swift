import AppKit
import FridayCore

/// Everything Claude can do with the Mac's own apps, plus the weather.
///
/// The tools themselves are in FridayCore, where they can be tested. This connects them to the Mac.
enum AppTools {
    static func all() -> [Tool] {
        let contacts = ContactLookup()
        return AppsCalendar.tools(CalendarStore()) + AppsMail.tools(host)
            + AppsMessages.tools(host) { try await contacts.find($0) }
            + AppsNotes.tools(host) + AppsMusic.tools(host, ducker: MusicDucker.shared) + [weather]
    }

    static let host = AppsHost(
        isInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil },
        isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty },
        script: { app, source, arguments in try await AppsScript.run(app, source, arguments) },
        open: { url in
            guard NSWorkspace.shared.open(url) else { throw AppsError("That wouldn't open.") }
        })

    private static var weather: Tool {
        AppsWeather.tool(fahrenheit: Locale.current.measurementSystem == .us) { url in
            let request = URLRequest(url: url, timeoutInterval: 15)
            return try await URLSession.shared.data(for: request).0
        }
    }
}

/// Lowers Spotify or Music while someone is talking. Call `MusicDucker.shared.begin()` and `end()`
/// in pairs from anywhere; they return at once. Before quitting, wait for `finish()`.
enum MusicDucker {
    static let shared = AppsDucker(players: [
        AppsDucker.player(.spotify, host: AppTools.host), AppsDucker.player(.music, host: AppTools.host),
    ])
}
