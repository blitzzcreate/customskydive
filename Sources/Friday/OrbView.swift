import FridayCore
import SwiftUI

extension OrbState {
    /// Main and accent colors.
    var colors: (Color, Color) {
        switch self {
        case .loading: (Color(red: 0.45, green: 0.52, blue: 0.62), Color(red: 0.7, green: 0.76, blue: 0.85))
        case .idle: (Color(red: 0.35, green: 0.5, blue: 0.7), Color(red: 0.7, green: 0.85, blue: 1))
        case .listening: (Color(red: 0.05, green: 0.45, blue: 1), Color(red: 0.3, green: 0.9, blue: 1))
        case .thinking: (Color(red: 0.5, green: 0.2, blue: 1), Color(red: 0.95, green: 0.45, blue: 1))
        case .speaking: (Color(red: 1, green: 0.6, blue: 0.1), Color(red: 1, green: 0.88, blue: 0.45))
        case .needsApproval: (Color(red: 0.95, green: 0.1, blue: 0.2), Color(red: 1, green: 0.5, blue: 0.45))
        case .error: (Color(red: 0.75, green: 0.2, blue: 0.15), Color(red: 1, green: 0.55, blue: 0.3))
        }
    }

    var spin: Double { self == .thinking ? 2.4 : self == .loading ? 1.2 : 0.5 }
}

struct OrbView: View {
    var state: OrbState
    var level: Double

    var body: some View {
        // Idle runs slowly to save battery.
        TimelineView(.animation(minimumInterval: state == .idle ? 1 / 12 : 1 / 60)) { timeline in
            OrbFrame(state: state, level: level, time: timeline.date.timeIntervalSinceReferenceDate)
        }
        .animation(.easeInOut(duration: 0.35), value: state)
        .accessibilityElement()
        .accessibilityLabel("Friday, \(state.rawValue)")
        .accessibilityAddTraits(.isButton)
    }
}

/// One frame of the orb.
struct OrbFrame: View {
    var state: OrbState
    var level: Double
    var time: Double

    var body: some View {
        let (main, accent) = state.colors
        let breath = 0.5 + 0.5 * sin(time * 1.6)
        let size = (state == .idle ? 0.8 : 0.9) + 0.04 * breath + 0.22 * level
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [main.opacity(0.55 + 0.3 * level), .clear], center: .center, startRadius: 14, endRadius: 50))
                .frame(width: 100, height: 100)
            ZStack {
                Circle().fill(RadialGradient(colors: [main, main.opacity(0.85), .black.opacity(0.75)], center: .center, startRadius: 2, endRadius: 30))
                ForEach(0..<4, id: \.self) { index in
                    let angle = time * state.spin * (index.isMultiple(of: 2) ? 1 : -0.7) + Double(index) * .pi / 2
                    Ellipse()
                        .fill(index.isMultiple(of: 2) ? accent : main)
                        .frame(width: 30, height: 20 + 14 * level)
                        .rotationEffect(.radians(angle))
                        .offset(x: cos(angle) * 11, y: sin(angle * 1.3) * 11)
                        .blur(radius: 7)
                        .opacity(0.8)
                }
                .blendMode(.screen)
                Circle().fill(RadialGradient(colors: [.white.opacity(0.85), .clear], center: .center, startRadius: 0, endRadius: 8 + 10 * level))
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.7), accent.opacity(0.15)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .frame(width: 54, height: 54)
            .clipShape(Circle())
        }
        .scaleEffect(size)
        .opacity(state == .idle ? 0.75 : 1)
        .frame(width: 110, height: 110)
    }
}

struct BubbleView: View {
    var text: String
    var isUser: Bool

    var body: some View {
        Group {
            // A scroll view always fills the space it's given, so only long replies get one.
            if text.count < 420 {
                label
            } else {
                ScrollView { label }
                    .defaultScrollAnchor(.bottom)
                    .frame(height: 230)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.15)))
    }

    private var label: some View {
        Text(text)
            .font(.system(size: 14))
            .italic(isUser)
            .foregroundStyle(isUser ? .secondary : .primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
    }
}

/// Has its own colors because standard buttons fade out in a window that isn't in front, and Friday's never is.
struct SetupButtonStyle: ButtonStyle {
    var color = Color(red: 0.05, green: 0.45, blue: 1)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(color.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}

struct RootView: View {
    @Bindable var friday: FridayController
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if !friday.bubble.isEmpty { BubbleView(text: friday.bubble, isUser: friday.bubbleIsUser) }
            if let title = friday.buttonTitle {
                Button(title) { friday.pressButton() }
                    .buttonStyle(SetupButtonStyle())
                    .padding(.top, 10)
            }
            if let question = friday.approval {
                ApprovalButtons(question: question) { friday.answerApproval($0) }
            }
            if friday.isTyping {
                TextField("Ask Friday", text: $friday.draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .padding(12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .focused($typing)
                    .onAppear { typing = true }
                    .onSubmit { friday.submitDraft() }
                    .onExitCommand { friday.escape() }
            }
            OrbView(state: friday.state, level: friday.level)
                .contentShape(Circle())
                .onTapGesture { friday.orbClicked() }
                // The menu bar icon can be hidden in full screen or behind the notch.
                .contextMenu { Button("Quit Friday") { NSApp.terminate(nil) } }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
