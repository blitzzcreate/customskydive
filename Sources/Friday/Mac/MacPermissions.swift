import AppKit
import FridayCore

/// The two permissions Friday needs before it can control the Mac. macOS only lets the user turn them on.
enum MacPermissions {
    enum Kind: String, CaseIterable, Sendable {
        case accessibility, screenRecording

        /// What System Settings calls it.
        var title: String {
            guard self == .accessibility else { return "Screen & System Audio Recording" }
            let version = ProcessInfo.processInfo.operatingSystemVersion
            return MacSettingsNames.controlList(major: version.majorVersion, minor: version.minorVersion)
        }

        /// Forgets the answer for an older copy of Friday. After an update its switch still looks on but does
        /// nothing, and macOS won't ask again while it's there. This can't turn anything on.
        func forgetOldCopy() async {
            guard let id = Bundle.main.bundleIdentifier else { return }
            let service = self == .accessibility ? "Accessibility" : "ScreenCapture"
            _ = await ClaudeSetup.run(URL(fileURLWithPath: "/usr/bin/tccutil"), ["reset", service, id], environment: [:], limit: 10)
        }

        var isAllowed: Bool {
            switch self {
            case .accessibility: AXIsProcessTrusted()
            case .screenRecording: CGPreflightScreenCaptureAccess()
            }
        }

        /// Shows macOS's own prompt. It only appears the first time, so offer `openSettings` as well.
        func ask() {
            switch self {
            case .accessibility: _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            case .screenRecording: _ = CGRequestScreenCaptureAccess()
            }
        }

        @MainActor func openSettings() {
            let page = self == .accessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)")!)
        }

        var problem: MacError {
            MacError(
                "I need permission first. Turn on Friday in System Settings, Privacy & Security, \(title). If it already looks on, remove it with the minus button first"
                    + (self == .screenRecording ? ", then quit and reopen me." : ", then ask me again."))
        }
    }

    static func require(_ kind: Kind) throws {
        guard kind.isAllowed else {
            kind.ask()
            throw kind.problem
        }
    }
}
