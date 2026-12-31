import Foundation

/// How much say the user gets before something happens. The text is a short question Friday
/// asks out loud, naming exactly what will happen: "Send this email to Dana about Friday's lunch?"
public enum Risk: Equatable, Sendable {
    /// Goes ahead without asking.
    case none
    /// A spoken yes or a click is enough. For small risks, like sending an email.
    case confirm(String)
    /// Needs Touch ID or the Mac's password. For deleting, buying and passwords.
    case touchID(String)
    /// Never allowed. The text tells Claude why.
    case never(String)
}

public struct ToolResult: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case text(String)
        case image(Data, mimeType: String)
    }
    public var content: [Content]
    public var isError: Bool

    public init(_ content: [Content], isError: Bool = false) {
        self.content = content
        self.isError = isError
    }
    public static func text(_ text: String) -> ToolResult { ToolResult([.text(text)]) }
    public static func error(_ text: String) -> ToolResult { ToolResult([.text(text)], isError: true) }
}

/// Something Claude can do through Friday.
public struct Tool: Sendable {
    public var name: String
    public var description: String
    /// JSON Schema for the input. Always an object.
    public var schema: JSON
    /// Decides whether to ask first. Runs on the real input, right before `run` gets that same input.
    public var risk: @Sendable (JSON) async -> Risk
    public var run: @Sendable (JSON) async throws -> ToolResult

    public init(
        _ name: String, _ description: String, properties: [String: JSON] = [:], required: [String] = [],
        risk: @escaping @Sendable (JSON) async -> Risk = { _ in .none },
        run: @escaping @Sendable (JSON) async throws -> ToolResult
    ) {
        self.name = name
        self.description = description
        self.schema = [
            "type": "object", "properties": .object(properties), "required": .array(required.map(JSON.string)),
            "additionalProperties": false,
        ]
        self.risk = risk
        self.run = run
    }
}

/// Asks the user. The app shows buttons and listens for a yes, or asks for Touch ID.
public protocol Approver: Sendable {
    /// `risk` is only ever `.confirm` or `.touchID`.
    func approve(_ risk: Risk) async -> Bool
}

public enum Approval {
    /// Turns a risk into a decision. Returns nil to go ahead, or the reason not to.
    static func refusal(for risk: Risk, approver: Approver) async -> String? {
        switch risk {
        case .none: nil
        case .never(let reason): "Not allowed: \(reason)"
        case .confirm, .touchID:
            await approver.approve(risk) ? nil : "The user said no. Don't try again or look for another way to do it."
        }
    }
}
