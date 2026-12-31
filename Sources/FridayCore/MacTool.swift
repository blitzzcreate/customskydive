import Foundation

public struct MacError: LocalizedError, Equatable {
    public var errorDescription: String?
    public init(_ text: String) { errorDescription = text }

    public static let changed = MacError("The screen changed before I could do that. Read the screen again, then retry.")
    public static let stale = MacError("That element id is out of date. Read the screen again and use a new one.")
}

public enum MacTool {
    /// A tool whose `run` gets exactly the target that `check` judged, so nothing can be swapped in while the user decides.
    ///
    /// The server judges and runs a call in one task, so the task says which judgement belongs to which run.
    /// Without a matching judgement, nothing runs.
    public static func checked<Target: Sendable>(
        _ name: String, _ description: String, properties: [String: JSON] = [:], required: [String] = [],
        check: @escaping @Sendable (JSON) async throws -> (Risk, Target),
        run: @escaping @Sendable (Target, Risk) async throws -> ToolResult
    ) -> Tool {
        let plans = Plans<Target>()
        return Tool(
            name, description, properties: properties, required: required,
            risk: { input in
                let key = PlanKey(input)
                do {
                    let (risk, target) = try await check(input)
                    await plans.keep(.success(.init(risk: risk, target: target)), for: key)
                    return risk
                } catch {
                    // Nothing will happen, so there's nothing to ask. `run` reports the problem.
                    await plans.keep(.failure(error), for: key)
                    return .none
                }
            },
            run: { input in
                guard let plan = await plans.take(PlanKey(input)) else { throw MacError.changed }
                let ready = try plan.get()
                return try await run(ready.target, ready.risk)
            })
    }

    /// Call right before acting, with a fresh judgement of the same target.
    public static func requireSame(_ approved: Risk, _ now: Risk) throws {
        guard approved == now else { throw MacError.changed }
    }
}

private struct PlanKey: Hashable, Sendable {
    let task: Int
    let input: JSON
    init(_ input: JSON) {
        self.input = input
        task = withUnsafeCurrentTask { $0?.hashValue ?? 0 }
    }
}

private actor Plans<Target: Sendable> {
    struct Plan: Sendable {
        let risk: Risk
        let target: Target
    }
    private var plans: [PlanKey: Result<Plan, Error>] = [:]
    private var order: [PlanKey] = []

    func keep(_ plan: Result<Plan, Error>, for key: PlanKey) {
        order.removeAll { $0 == key }
        order.append(key)
        plans[key] = plan
        // Refused calls never collect theirs.
        if order.count > 64 { plans[order.removeFirst()] = nil }
    }

    func take(_ key: PlanKey) -> Result<Plan, Error>? {
        order.removeAll { $0 == key }
        return plans.removeValue(forKey: key)
    }
}

/// Lets one thing at a time use the mouse and keyboard.
public actor MacTurn {
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func run<Output: Sendable>(_ body: @Sendable () async throws -> Output) async throws -> Output {
        if isBusy { await withCheckedContinuation { waiting.append($0) } } else { isBusy = true }
        defer { if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() } }
        try Task.checkCancellation()
        return try await body()
    }
}

extension Risk {
    private var level: Int {
        switch self {
        case .none: 0
        case .confirm: 1
        case .touchID: 2
        case .never: 3
        }
    }
    /// The more careful of the two. Keeps the first when they're equal.
    func or(_ other: Risk) -> Risk { other.level > level ? other : self }
}

enum MacText {
    /// Makes text from the screen safe to read aloud inside a question: one line, short, in quotes.
    static func quoted(_ text: String, limit: Int = 60) -> String { "\"\(short(text, limit: limit))\"" }

    static func short(_ text: String, limit: Int) -> String {
        let clean = visible(text).replacingOccurrences(of: "\"", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return clean.count > limit ? clean.prefix(limit) + "…" : clean
    }

    /// Drops characters that can't be seen and could disguise a word.
    static func visible(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .format && ($0.properties.generalCategory != .control || $0.properties.isWhitespace)
        }))
    }

    /// Lowercase words without accents or punctuation. "Don't Save…" becomes ["dont", "save"].
    static func words(_ text: String) -> [String] {
        visible(text).precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
