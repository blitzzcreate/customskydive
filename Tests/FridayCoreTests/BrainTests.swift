import Foundation
import Testing

@testable import FridayCore

/// Runs ClaudeBrain against small stand-in scripts, so these tests need no account.
@Suite struct BrainTests {
    func brain(_ script: String) throws -> ClaudeBrain {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("claude")
        try ("#!/bin/sh\n" + script).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return ClaudeBrain(
            executable: file, environment: ["PATH": "/usr/bin:/bin", "ANTHROPIC_API_KEY": "secret"], workspace: folder)
    }

    static func text(_ value: String) -> String {
        #"echo '{"type":"stream_event","event":{"delta":{"type":"text_delta","text":""# + value + #""}}}'"#
    }
    static let done = #"echo '{"type":"result","is_error":false}'"#

    func collect(_ stream: AsyncStream<BrainEvent>) async -> [BrainEvent] {
        var events: [BrainEvent] = []
        for await event in stream { events.append(event) }
        return events
    }

    @Test func answersAndSwitchesModel() async throws {
        let brain = try brain("""
            while read -r line; do case "$line" in
            *opus*set_model*) m=opus;;
            *'"user"'*) \(Self.text("model $m").replacingOccurrences(of: "$m", with: "'$m'")); \(Self.done);;
            esac; done
            """)
        #expect(await collect(try await brain.ask("a", tier: .fast)) == [.text("model "), .finished(error: nil)])
        #expect(await collect(try await brain.ask("b", tier: .deep)) == [.text("model opus"), .finished(error: nil)])
    }

    @Test func interruptDropsTheOldAnswer() async throws {
        let brain = try brain("""
            while read -r line; do case "$line" in
            *interrupt*) \(Self.text("stale")); \(Self.done);;
            *second*) \(Self.text("fresh")); \(Self.done);;
            *first*) \(Self.text("start"));;
            esac; done
            """)
        let first = try await brain.ask("first", tier: .fast)
        let second = try await brain.ask("second", tier: .fast)
        #expect(await collect(second) == [.text("fresh"), .finished(error: nil)])
        #expect(await !collect(first).contains(.text("stale")))
    }

    @Test func repeatsAnInterruptThatWasMissed() async throws {
        let brain = try brain("""
            n=0; while read -r line; do case "$line" in
            *interrupt*) n=$((n+1)); [ $n = 2 ] && \(Self.done);;
            *second*) \(Self.text("fresh")); \(Self.done);;
            esac; done
            """)
        _ = try await brain.ask("first", tier: .fast)
        let started = ContinuousClock.now
        #expect(await collect(try await brain.ask("second", tier: .fast)) == [.text("fresh"), .finished(error: nil)])
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    @Test func recoversWhenClaudeIgnoresAnInterrupt() async throws {
        let brain = try brain("""
            while read -r line; do case "$line" in
            *second*) \(Self.text("fresh")); \(Self.done);;
            esac; done
            """)
        _ = try await brain.ask("first", tier: .fast)
        #expect(await collect(try await brain.ask("second", tier: .fast)) == [.text("fresh"), .finished(error: nil)])
    }

    @Test func reportsACrashThenRestarts() async throws {
        let brain = try brain("read -r line; echo 'it broke' >&2; sleep 0.2; exit 1")
        for _ in 0..<2 {
            let events = await collect(try await brain.ask("hi", tier: .fast))
            #expect(events == [.finished(error: "it broke")])
        }
    }

    @Test func neverPassesAnAPIKey() async throws {
        let brain = try brain("""
            while read -r line; do \(Self.text("key:'$ANTHROPIC_API_KEY'")); \(Self.done); done
            """)
        #expect(await collect(try await brain.ask("hi", tier: .fast)).first == .text("key:"))
    }
}

/// Talks to the real Claude Code. Off unless FRIDAY_LIVE_TEST=1, because it uses your plan.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FRIDAY_LIVE_TEST"] == "1"), .serialized)
struct LiveTests {
    @Test(.timeLimit(.minutes(2))) func talksToClaude() async throws {
        let found = try #require(ClaudeLocator.find())
        let brain = ClaudeBrain(
            executable: found.executable, environment: found.environment,
            workspace: FileManager.default.temporaryDirectory.appendingPathComponent("friday-live"))
        let questions = ["Remember the word teal. What's seven times eight?", "Explain why the sky is blue."]
        for question in questions {
            let started = Date()
            var first: TimeInterval?
            var chunker = SentenceChunker(), spoken: [String] = []
            for await event in try await brain.ask(
                Persona.message(question, honorific: "Boss"), tier: ModelRouter.tier(for: question))
            {
                switch event {
                case .text(let text):
                    let ready = chunker.feed(text)
                    if first == nil, !ready.isEmpty { first = Date().timeIntervalSince(started) }
                    spoken += ready
                case .finished(let error): #expect(error == nil)
                default: break
                }
            }
            spoken += chunker.flush()
            print("Q:", question, "\n   first sentence:", first ?? -1, "total:", Date().timeIntervalSince(started), "\n  ", spoken)
            #expect(!spoken.isEmpty)
        }
        // Interrupt early, before any text, then carry on.
        _ = try await brain.ask("Tell me a very long story.", tier: .fast)
        let started = Date()
        var reply = ""
        for await event in try await brain.ask("What word did I ask you to remember?", tier: .fast) { if case .text(let text) = event { reply += text } }
        print("after interrupt:", reply, Date().timeIntervalSince(started))
        #expect(reply.lowercased().contains("teal"))
        await brain.reset()
    }

    /// Pretend tools, reached the same way as the real ones.
    @Test(.timeLimit(.minutes(2))) func usesToolsAndRespectsANo() async throws {
        let found = try #require(ClaudeLocator.find())
        let approver = StubApprover(false), done = Recorder()
        let server = ToolServer(approver: approver)
        await server.add([
            Tool("open_app", "Opens an app.", properties: ["name": ["type": "string"]], required: ["name"]) {
                await done.add("open \($0["name"].string ?? "")")
                return .text("Opened.")
            },
            Tool(
                "send_email", "Sends an email.", properties: ["to": ["type": "string"], "body": ["type": "string"]],
                required: ["to", "body"], risk: { .confirm("Send this email to \($0["to"].string ?? "")?") }
            ) { _ in
                await done.add("sent")
                return .text("Sent.")
            },
        ])
        let path = "/tmp/friday-live-\(UInt32.random(in: 0...9_999_999)).sock"
        try ToolBridge.listen(path: path, token: "token", server: server)
        let bridge = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(UUID().uuidString)")
        try """
            #!/usr/bin/env python3
            import os,socket,sys,threading
            s=socket.socket(socket.AF_UNIX);s.connect(sys.argv[2]);s.sendall((os.environ["FRIDAY_BRIDGE_TOKEN"]+"\\n").encode())
            def back():
                while d:=s.recv(65536): os.write(1,d)
                os._exit(0)
            threading.Thread(target=back,daemon=True).start()
            while d:=os.read(0,65536): s.sendall(d)
            """.write(to: bridge, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bridge.path)
        let brain = ClaudeBrain(
            executable: found.executable, environment: found.environment,
            workspace: FileManager.default.temporaryDirectory.appendingPathComponent("friday-live"),
            toolConfiguration: ToolBridge.configuration(executable: bridge.path, path: path, token: "token"), approver: approver)
        for question in ["Open Safari and Notes.", "Email dana@example.com that lunch is at noon."] {
            var chunker = SentenceChunker(), spoken: [String] = []
            let started = Date()
            for await event in try await brain.ask(Persona.message(question, honorific: "Sir"), tier: .fast) {
                if case .text(let text) = event { spoken += chunker.feed(text) }
                if case .finished(let error) = event { #expect(error == nil) }
            }
            print("Q:", question, Date().timeIntervalSince(started), spoken + chunker.flush())
        }
        #expect(await done.items == ["open Safari", "open Notes"])
        #expect(await approver.asked == [.confirm("Send this email to dana@example.com?")])
        await brain.reset()
    }
}

actor Recorder {
    private(set) var items: [String] = []
    func add(_ item: String) { items.append(item) }
}
