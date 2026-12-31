import Foundation
import Testing

@testable import FridayCore

actor StubApprover: Approver {
    let answer: Bool
    private(set) var asked: [Risk] = []
    init(_ answer: Bool) { self.answer = answer }
    func approve(_ risk: Risk) async -> Bool {
        asked.append(risk)
        return answer
    }
}

@Suite struct ToolServerTests {
    static let trash = Tool(
        "trash", "Trash a file", properties: ["path": ["type": "string"]], required: ["path"],
        risk: { $0["path"].string == "/system" ? .never("it's protected") : .touchID("Trash \($0["path"].string ?? "")?") },
        run: { .text("trashed \($0["path"].string ?? "")") })

    @Test func asksBeforeRiskyThings() async {
        let yes = StubApprover(true), no = StubApprover(false)
        let allowed = ToolServer(approver: yes), refused = ToolServer(approver: no)
        await allowed.add([Self.trash])
        await refused.add([Self.trash])
        #expect(await allowed.call("trash", ["path": "a"]) == .text("trashed a"))
        #expect(await yes.asked == [.touchID("Trash a?")])
        #expect(await refused.call("trash", ["path": "a"]).isError)
        #expect(await allowed.call("trash", ["path": "/system"]).isError)
        #expect(await yes.asked.count == 1)
        #expect(await allowed.call("trash", [:]) == .error("Missing path."))
        #expect(await allowed.call("nope", [:]).isError)
    }

    @Test func stops() async {
        let server = ToolServer(approver: StubApprover(true))
        await server.add([Tool("wait", "") { _ in try await Task.sleep(for: .seconds(20)); return .text("late") }])
        async let result = server.call("wait", [:])
        try? await Task.sleep(for: .milliseconds(100))
        await server.cancelAll()
        #expect(await result == .error("The user stopped this."))
    }

    @Test func speaksMCP() async throws {
        let server = ToolServer(approver: StubApprover(true))
        await server.add([Self.trash, Tool("look", "") { _ in ToolResult([.image(Data([1]), mimeType: "image/png")]) }])
        func ask(_ json: JSON) async -> JSON { await server.respond(to: json.data).flatMap(JSON.init(data:)) ?? .null }
        #expect(await ask(["id": 0, "method": "initialize", "params": ["protocolVersion": "x"]])["result"]["protocolVersion"] == "x")
        #expect(await ask(["method": "notifications/initialized"]) == .null)
        let list = await ask(["id": "a", "method": "tools/list"])
        #expect(list["id"] == "a" && list["result"]["tools"].array?.count == 2)
        let image = await ask(["id": 3, "method": "tools/call", "params": ["name": "look"]])
        #expect(image["result"]["content"] == [["type": "image", "data": "AQ==", "mimeType": "image/png"]])
        #expect(await ask(["id": 4, "method": "odd"])["error"]["code"] == -32601)
    }

    @Test func socketNeedsTheToken() async throws {
        let path = "/tmp/friday-\(UInt32.random(in: 0...9_999_999)).sock"
        let server = ToolServer(approver: StubApprover(true))
        await server.add([Self.trash])
        try ToolBridge.listen(path: path, token: "right", server: server)
        for (token, works) in [("right", true), ("wrong", false)] {
            let script = """
                import socket;s=socket.socket(socket.AF_UNIX);s.settimeout(5);s.connect('\(path)')
                s.sendall(b'\(token)\\n{"id":1,"method":"ping"}\\n')
                try: print(s.recv(999).decode())
                except OSError: pass
                """
            let result = await ClaudeSetup.run(
                URL(fileURLWithPath: "/usr/bin/python3"), ["-c", script], environment: [:], limit: 10)
            #expect(result.output.contains("result") == works)
        }
    }
}

@Suite struct PermissionTests {
    let request = #"{"type":"control_request","request_id":"r","request":{"subtype":"can_use_tool","tool_name":"mcp__x__send","input":{"n":1}}}"#

    @Test func readsAndAnswers() throws {
        let parsed = try #require(ClaudeProtocol.permissionRequest(from: Data(request.utf8)))
        #expect(parsed == .init(id: "r", tool: "mcp__x__send", input: ["n": 1]))
        let yes = try #require(JSON(data: ClaudeProtocol.permissionAnswer(parsed, refusal: nil)))
        #expect(yes["response"]["response"] == ["behavior": "allow", "updatedInput": ["n": 1]])
        let no = try #require(JSON(data: ClaudeProtocol.permissionAnswer(parsed, refusal: "No")))
        #expect(no["response"]["response"] == ["behavior": "deny", "message": "No"])
    }
}
