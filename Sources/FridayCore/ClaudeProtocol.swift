import Foundation

public enum BrainEvent: Equatable, Sendable {
    case text(String)
    /// Claude started using a tool, such as "WebSearch" or "mcp__friday__open_app".
    case usingTool(String)
    case usage(PlanUsage)
    /// The turn is over. `error` is set if it failed.
    case finished(error: String?)
}

/// The JSON lines that Claude Code reads and writes in `--input-format stream-json` mode.
enum ClaudeProtocol {
    static func user(_ text: String) -> Data {
        line(["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]])
    }

    static func interrupt(id: String) -> Data {
        line(["type": "control_request", "request_id": id, "request": ["subtype": "interrupt"]])
    }

    static func setModel(_ model: String, id: String) -> Data {
        line(["type": "control_request", "request_id": id, "request": ["subtype": "set_model", "model": model]])
    }

    /// Claude asking to use a tool that isn't Friday's own, such as a Gmail connector.
    struct PermissionRequest: Equatable { var id: String, tool: String, input: JSON }

    static func permissionRequest(from line: Data) -> PermissionRequest? {
        guard let message = JSON(data: line), message["type"].string == "control_request",
            message["request"]["subtype"].string == "can_use_tool", let id = message["request_id"].string,
            let tool = message["request"]["tool_name"].string
        else { return nil }
        return PermissionRequest(id: id, tool: tool, input: message["request"]["input"])
    }

    static func permissionAnswer(_ request: PermissionRequest, refusal: String?) -> Data {
        let decision: JSON = refusal.map { ["behavior": "deny", "message": .string($0)] }
            ?? ["behavior": "allow", "updatedInput": request.input]
        let answer: JSON = [
            "type": "control_response",
            "response": ["subtype": "success", "request_id": .string(request.id), "response": decision],
        ]
        return answer.data + [0x0A]
    }

    private static func line(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()
        data.append(0x0A)
        return data
    }

    /// Unknown lines give no events, so new message types in later versions are harmless.
    static func events(from line: Data) -> [BrainEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let type = object["type"] as? String
        else { return [] }
        switch type {
        case "stream_event":
            guard let event = object["event"] as? [String: Any] else { return [] }
            if let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                let text = delta["text"] as? String
            {
                return [.text(text)]
            }
            if let block = event["content_block"] as? [String: Any] {
                if block["type"] as? String == "tool_use" { return [.usingTool(block["name"] as? String ?? "")] }
                // Keeps text before and after a search from running together.
                if block["type"] as? String == "text" { return [.text("\n")] }
            }
            return []
        case "rate_limit_event":
            guard let info = object["rate_limit_info"] as? [String: Any],
                let windows = info["unifiedWindows"] as? [String: Any]
            else { return [] }
            return windows.keys.sorted().compactMap { name in
                guard let window = windows[name] as? [String: Any],
                    let fraction = (window["utilization"] as? NSNumber)?.doubleValue
                else { return nil }
                let resets = (window["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                return .usage(PlanUsage(window: name, fraction: fraction, resetsAt: resets))
            }
        case "result":
            guard object["is_error"] as? Bool == true else { return [.finished(error: nil)] }
            let message = (object["result"] as? String) ?? (object["errors"] as? [String])?.first
            return [.finished(error: message ?? "Claude ran into a problem.")]
        default:
            return []
        }
    }
}

/// Joins raw output into complete lines.
struct LineBuffer {
    private var pending = Data()

    mutating func feed(_ data: Data) -> [Data] {
        pending.append(data)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            if !line.isEmpty { lines.append(Data(line)) }
            pending = Data(pending[pending.index(after: newline)...])
        }
        return lines
    }
}
