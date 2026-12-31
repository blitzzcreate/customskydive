import AppKit
import FridayCore

/// The two permissions Friday needs before it can control the Mac. macOS only lets the user turn them on.
enum MacPermissions {
    enum Kind: String, CaseIterable, Sendable {
        case accessibility = "Accessibility"
        case screenRecording = "Screen & System Audio Recording"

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
                "I need permission first. Turn on Friday in System Settings, Privacy & Security, \(rawValue)"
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
