import Foundation

/// Offers Friday's tools to Claude using MCP, and asks the user before anything risky.
/// Every call goes through here, so no tool can skip the check.
public actor ToolServer {
    private let approver: Approver
    private var tools: [String: Tool] = [:]
    private var order: [String] = []
    private var running: [UUID: Task<ToolResult, Error>] = [:]

    public init(approver: Approver) { self.approver = approver }

    public func add(_ new: [Tool]) {
        for tool in new {
            if tools.updateValue(tool, forKey: tool.name) == nil { order.append(tool.name) }
        }
    }

    /// Stops whatever is running. Used by Escape and "that's good".
    public func cancelAll() { running.values.forEach { $0.cancel() } }

    /// Runs one tool, asking first if needed.
    public func call(_ name: String, _ input: JSON) async -> ToolResult {
        guard let tool = tools[name] else { return .error("There's no tool called \(name).") }
        for case .string(let key) in tool.schema["required"].array ?? [] where input[key] == .null {
            return .error("Missing \(key).")
        }
        let approver = approver
        let task = Task {
            if let refusal = await Approval.refusal(for: tool.risk(input), approver: approver) {
                return ToolResult.error(refusal)
            }
            try Task.checkCancellation()
            return try await tool.run(input)
        }
        let id = UUID()
        running[id] = task
        defer { running[id] = nil }
        do { return try await task.value } catch is CancellationError {
            return .error("The user stopped this.")
        } catch { return .error(error.localizedDescription) }
    }

    /// Answers one MCP message. Returns nil when no answer is expected.
    public func respond(to line: Data) async -> Data? {
        guard let message = JSON(data: line), let method = message["method"].string else { return nil }
        let id = message["id"]
        guard id != .null else { return nil }
        let params = message["params"]
        let result: JSON
        switch method {
        case "initialize":
            result = [
                "protocolVersion": params["protocolVersion"], "capabilities": ["tools": [:]],
                "serverInfo": ["name": "friday", "version": "1"],
            ]
        case "ping": result = [:]
        case "tools/list":
            result = [
                "tools": .array(
                    order.compactMap { tools[$0] }.map {
                        ["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.schema]
                    })
            ]
        case "tools/call":
            let output = await call(params["name"].string ?? "", params["arguments"] == .null ? [:] : params["arguments"])
            result = [
                "content": .array(
                    output.content.map {
                        switch $0 {
                        case .text(let text): ["type": "text", "text": .string(text)]
                        case .image(let data, let type):
                            ["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(type)]
                        }
                    }),
                "isError": .bool(output.isError),
            ]
        default:
            return Self.reply(id, ["error": ["code": -32601, "message": "Unknown method"]])
        }
        return Self.reply(id, ["result": result])
    }

    private static func reply(_ id: JSON, _ body: [String: JSON]) -> Data {
        JSON.object(body.merging(["jsonrpc": "2.0", "id": id]) { $1 }).data
    }
}
