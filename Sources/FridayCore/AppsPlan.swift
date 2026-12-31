import Foundation

/// Something worked out before asking, so what the user approves is exactly what then happens.
struct AppsPlan: Sendable {
    var risk: Risk
    var run: @Sendable () async throws -> ToolResult
}

extension Tool {
    /// Looks things up once, asks about what it found, then acts on that same answer. If a name or
    /// account changed in between, or can't be worked out, nothing happens.
    static func planned(
        _ name: String, _ description: String, properties: [String: JSON] = [:], required: [String] = [],
        plan: @escaping @Sendable (JSON) async throws -> AppsPlan
    ) -> Tool {
        let plans = AppsPlans()
        return Tool(
            name, description, properties: properties, required: required,
            risk: { input in
                do {
                    let plan = try await plan(input)
                    await plans.store(plan, for: input)
                    return plan.risk
                } catch is CancellationError {
                    return .never("the user stopped this.")
                } catch { return .never(error.localizedDescription) }
            },
            run: { input in
                guard let plan = await plans.take(input) else { return .error("Something changed. Try that again.") }
                return try await plan.run()
            })
    }
}

private actor AppsPlans {
    private var plans: [JSON: AppsPlan] = [:]
    func store(_ plan: AppsPlan, for input: JSON) { plans[input] = plan }
    func take(_ input: JSON) -> AppsPlan? { plans.removeValue(forKey: input) }
}

extension JSON {
    /// Text that isn't blank.
    func text(_ key: String) -> String? {
        self[key].string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
    /// A list of text, or a single one.
    func texts(_ key: String) -> [String] {
        (self[key].array?.compactMap(\.string) ?? text(key).map { [$0] } ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    static func field(_ type: String, _ description: String) -> JSON { ["type": .string(type), "description": .string(description)] }
    static func choice(_ options: [String], _ description: String) -> JSON {
        ["type": "string", "enum": .array(options.map(JSON.string)), "description": .string(description)]
    }
    static func textList(_ description: String) -> JSON {
        ["type": "array", "items": ["type": "string"], "description": .string(description)]
    }
}
