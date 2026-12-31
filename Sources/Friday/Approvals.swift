import FridayCore
import LocalAuthentication
import SwiftUI

/// A question waiting for a yes or no.
struct ApprovalQuestion: Equatable {
    var text: String
    var needsTouchID: Bool
}

/// Passes questions from tools to the controller, one at a time.
final class ControllerApprover: Approver {
    @MainActor weak static var controller: FridayController?
    private let queue = Queue()

    func approve(_ risk: Risk) async -> Bool {
        await queue.enter()
        let answer = Task.isCancelled ? false : await Self.controller?.ask(risk) ?? false
        await queue.leave()
        return answer
    }

    private actor Queue {
        private var busy = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func enter() async {
            if busy { await withCheckedContinuation { waiting.append($0) } }
            busy = true
        }
        func leave() {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
    }
}

enum TouchID {
    /// Falls back to the Mac's password when Touch ID isn't available, such as with the lid closed.
    static func confirm(_ reason: String) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return await withTaskCancellationHandler {
            (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        } onCancel: {
            context.invalidate()
        }
    }
}

struct ApprovalButtons: View {
    var question: ApprovalQuestion
    var answer: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button("No") { answer(false) }
                .buttonStyle(SetupButtonStyle(color: Color(white: 0.35)))
            Button(question.needsTouchID ? "Yes, use Touch ID" : "Yes") { answer(true) }
                .buttonStyle(SetupButtonStyle(color: Color(red: 0.8, green: 0.1, blue: 0.2)))
        }
        .padding(.top, 10)
    }
}
