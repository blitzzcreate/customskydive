import AppKit
import FridayCore
import SwiftUI

/// Covers a display without ever taking a click or focus.
private final class TeachPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Otherwise macOS may push it below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Draws on top of the screen to show the user where to look, and notices when they've done it.
@MainActor
final class TeachOverlay: NSObject, TeachSurface {
    /// Above menus, so it can point at a menu item.
    static let level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    nonisolated static let fade = 0.3

    /// Turn this on while Friday is asking permission for something. Nothing is drawn until it's off again,
    /// so no mark can point at, or cover, the question.
    var isAskingPermission = false {
        didSet { if isAskingPermission { hide() } else if !marks.isEmpty, lifetime > 0 { present() } }
    }

    private let model = TeachModel()
    private var panels: [TeachPanel] = []
    private var marks: [TeachMark] = []
    private var progress = TeachProgress()
    private var nextKey = TeachNextKey()
    /// How long marks stay up by themselves. Zero once they've faded.
    private var lifetime = 0.0
    private var seconds = 30.0
    private var fading: Task<Void, Never>?
    private var monitors: [Any] = []
    /// Goes up with every new set of marks, so a slow look at the old ones is ignored.
    private var generation = 0
    /// Goes up when the marks are cleared, so a waiting lesson knows to stop.
    private var clears = 0
    private var usualOrbLevel: NSWindow.Level?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(displaysChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// See `TeachTools.tools` for what the closures should return.
    static func tools(
        overlay: TeachOverlay,
        resolveElement: @escaping @Sendable (String) async throws -> CGRect,
        resolveImageRect: @escaping @Sendable (CGRect) async throws -> CGRect
    ) -> [Tool] {
        TeachTools.tools(surface: overlay, resolveElement: resolveElement, resolveImageRect: resolveImageRect)
    }

    // MARK: - Showing

    func show(_ new: [TeachMark], seconds: Double) async -> TeachShown {
        generation += 1
        marks = new
        progress = TeachProgress()
        self.seconds = seconds
        let hidden = arrange()
        guard !model.placed.isEmpty else {
            takeDown()
            return TeachShown(hidden: hidden)
        }
        model.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.shownAt = Date()
        present()
        fadeLater()
        watch()
        // What things look like now, to compare with later.
        Task { await look() }
        return TeachShown(
            hidden: hidden, unlabeled: model.placed.filter { $0.mark.hasCaption && $0.caption == nil }.map(\.index))
    }

    func clear() {
        clears += 1
        takeDown()
    }

    private func takeDown() {
        generation += 1
        marks = []
        lifetime = 0
        fading?.cancel()
        stopWatching()
        hide()
    }

    private func fadeLater() {
        lifetime = seconds
        fading?.cancel()
        fading = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.seconds ?? 0))
            guard !Task.isCancelled, let self else { return }
            // The marks are kept, in case a lesson still wants to wait for them.
            self.lifetime = 0
            self.stopWatching()
            self.hide()
        }
    }

    /// Works out where everything goes, and returns the marks that can't be shown.
    private func arrange() -> [Int] {
        let displays = NSScreen.screens
        guard let first = displays.first else {
            model.placed = []
            return Array(marks.indices)
        }
        let flip = TeachFlip(mainHeight: first.frame.height)
        let home = orbPanel?.screen ?? first
        model.screens = displays.map {
            TeachScreen(
                frame: flip($0.frame), topInset: $0.safeAreaInsets.top,
                visibleWithFriday: $0 == home ? flip($0.visibleFrame) : nil)
        }
        let result = TeachLayout.arrange(marks, on: model.screens, measure: TeachCaption.size)
        model.placed = result.placed
        return result.hidden
    }

    private func present() {
        guard !isAskingPermission else { return }
        let displays = NSScreen.screens
        while panels.count > displays.count { panels.removeLast().orderOut(nil) }
        while panels.count < displays.count { panels.append(makePanel(panels.count)) }
        for (index, panel) in panels.enumerated() {
            panel.setFrame(displays[index].frame, display: true)
            if model.placed.contains(where: { $0.screen == index }) { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        }
        // Friday's own words always stay on top of the marks.
        if let orb = orbPanel, usualOrbLevel == nil {
            usualOrbLevel = orb.level
            orb.level = NSWindow.Level(rawValue: Self.level.rawValue + 1)
        }
        model.isVisible = true
    }

    private func hide() {
        model.isVisible = false
        if let usualOrbLevel { orbPanel?.level = usualOrbLevel }
        usualOrbLevel = nil
        guard !isAskingPermission else { return panels.forEach { $0.orderOut(nil) } }
        Task {
            try? await Task.sleep(for: .seconds(Self.fade + 0.05))
            if !model.isVisible { panels.forEach { $0.orderOut(nil) } }
        }
    }

    private func makePanel(_ index: Int) -> TeachPanel {
        let panel = TeachPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = Self.level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: TeachScreenView(model: model, index: index))
        host.sizingOptions = []
        // Otherwise everything shifts down on a Mac with a camera notch.
        host.safeAreaRegions = []
        panel.contentView = host
        return panel
    }

    private var orbPanel: NSWindow? { NSApp.windows.first { $0 is OrbPanel } }

    @objc private func displaysChanged() {
        guard !marks.isEmpty else { return }
        _ = arrange()
        if model.isVisible { present() }
    }

    // MARK: - Waiting

    func wait(mark: Int?, seconds: Double, locate: @escaping @Sendable (String) async throws -> CGRect) async throws
        -> TeachProgress.Outcome
    {
        if let mark, !marks.indices.contains(mark) { throw TeachError.noSuchMark }
        if marks.isEmpty { progress = TeachProgress() }
        let clearsBefore = clears
        fading?.cancel()
        if !marks.isEmpty {
            lifetime = self.seconds
            if !model.isVisible { present() }
        }
        watch()
        defer { if marks.isEmpty { stopWatching() } else { fadeLater() } }

        let deadline = Self.now + seconds
        while Self.now < deadline {
            try Task.checkCancellation()
            if clears != clearsBefore { return .cleared }
            if !isAskingPermission {
                await follow(locate)
                await look()
                try Task.checkCancellation()
                if clears != clearsBefore { return .cleared }
                if let outcome = progress.outcome(for: mark, at: Self.now) {
                    // Gives the app a moment to react, so Claude's next look isn't too early.
                    try await Task.sleep(for: .seconds(0.5))
                    if clears != clearsBefore { return .cleared }
                    await look()
                    progress.moveOn(from: outcome)
                    if marks.count == 1 { takeDown() }
                    return outcome
                }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        return .timedOut
    }

    /// Keeps marks on things that moved, such as after scrolling.
    private func follow(_ locate: @Sendable (String) async throws -> CGRect) async {
        let current = generation
        var moved = false
        for (index, mark) in marks.enumerated() {
            guard let id = mark.element, let place = try? await locate(id) else { continue }
            guard current == generation else { return }
            if place.width > 0, place.height > 0, place != marks[index].target {
                marks[index].target = place
                moved = true
            }
        }
        guard moved else { return }
        _ = arrange()
        if model.isVisible { present() }
    }

    private func look() async {
        let current = generation
        // Friday itself is in front while you type to it. That says nothing about the lesson.
        guard let app = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            app != ProcessInfo.processInfo.processIdentifier
        else { return }
        var points: [Int: CGPoint] = [:]
        for (index, mark) in marks.enumerated() { points[index] = CGPoint(x: mark.target.midX, y: mark.target.midY) }
        let glance = await TeachEyes.glance(at: points, app: app)
        if current == generation { progress.look(glance, at: Self.now) }
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: - Clicks and keys

    private func watch() {
        guard monitors.isEmpty else { return }
        nextKey = TeachNextKey()
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .keyDown, .flagsChanged]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(monitor)
        }
        // Clicks on Friday itself don't count as doing the step.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) {
            monitors.append(monitor)
        }
    }

    private func stopWatching() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            if nextKey.modifiersChanged(keyCode: Int(event.keyCode), flags: event.modifierFlags.rawValue, at: Self.now) { progress.next() }
        case .keyDown:
            nextKey.interrupt()
            if event.keyCode == 53 { clear() }
        default:
            nextKey.interrupt()
            guard model.isVisible, let first = NSScreen.screens.first else { return }
            let point = TeachFlip(mainHeight: first.frame.height)(NSEvent.mouseLocation)
            progress.click(at: point, targets: marks.map(\.target))
        }
    }
}
