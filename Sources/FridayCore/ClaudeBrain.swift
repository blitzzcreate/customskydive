import Foundation

public enum BrainError: LocalizedError, Equatable {
    case claudeNotFound
    case stopped(String)

    public var errorDescription: String? {
        switch self {
        case .claudeNotFound: "I can't find Claude Code on this Mac. Install it, sign in, then restart me."
        case .stopped(let details): details.isEmpty ? "Claude Code stopped unexpectedly." : details
        }
    }
}

/// Keeps one Claude Code process running and talks to it, so each question starts fast
/// and the conversation is remembered until Friday quits.
///
/// Claude Code uses whichever Claude account you're signed in to. Friday never sees your login.
public actor ClaudeBrain {
    private let executable: URL
    private let environment: [String: String]
    private let workspace: URL
    private let toolConfiguration: String?
    private let connectorRisk: @Sendable (String, JSON) async -> Risk
    private let approver: Approver?

    private var process: Process?
    private var input: FileHandle?
    private var model: ModelTier = .fast
    private var processID = 0
    private var lastErrorOutput = ""
    private var turn: Turn?
    private var turnCount = 0

    private struct Turn {
        var id: Int
        var output: AsyncStream<BrainEvent>.Continuation
        var idleWaiters: [CheckedContinuation<Void, Never>] = []
    }

    /// - Parameters:
    ///   - toolConfiguration: From `ToolBridge.configuration`. Without it, Claude can only talk and search the web.
    ///   - connectorRisk: How risky a tool from the user's Claude connectors is. Friday's own tools decide for themselves.
    public init(
        executable: URL, environment: [String: String], workspace: URL, toolConfiguration: String? = nil,
        connectorRisk: @escaping @Sendable (String, JSON) async -> Risk = { _, _ in .never("that tool isn't set up") },
        approver: Approver? = nil
    ) {
        self.toolConfiguration = toolConfiguration
        self.connectorRisk = connectorRisk
        self.approver = approver
        self.executable = executable
        // An API key would quietly bill per use instead of using the Claude plan.
        self.environment = ClaudeSetup.withoutKeys(environment)
        self.workspace = workspace
    }

    static func arguments(model: ModelTier, toolConfiguration: String? = nil) -> [String] {
        var arguments = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--model", model.rawValue, "--effort", "medium",
            "--system-prompt", Persona.systemPrompt,
            // None of Claude Code's own file or command tools are available. Friday's are the only way to touch the Mac.
            "--tools", "WebSearch,ToolSearch", "--setting-sources", "", "--disable-slash-commands", "--no-session-persistence",
        ]
        if let toolConfiguration {
            // Friday's tools ask for approval themselves. Everything else comes to `handlePermission`.
            arguments += [
                "--allowedTools", "WebSearch,ToolSearch,mcp__friday", "--permission-prompt-tool", "stdio",
                "--mcp-config", toolConfiguration,
            ]
        } else {
            arguments += ["--allowedTools", "WebSearch", "--permission-prompts", "none", "--strict-mcp-config"]
        }
        return arguments
    }

    /// Starts Claude ahead of time so the first question isn't slow.
    public func start() throws {
        guard process?.isRunning != true else { return }
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let process = Process()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = executable
        process.arguments = Self.arguments(model: model, toolConfiguration: toolConfiguration)
        process.environment = environment
        process.currentDirectoryURL = workspace
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        processID += 1
        let id = processID
        lastErrorOutput = ""

        // One stream keeps output in order on its way into this actor.
        let (chunks, continuation) = AsyncStream<Data>.makeStream()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            Task { await self?.noteErrorOutput(text, from: id) }
        }
        try process.run()
        self.process = process
        self.input = stdin.fileHandleForWriting

        Task { [weak self] in
            var lines = LineBuffer()
            for await chunk in chunks {
                for line in lines.feed(chunk) {
                    if let request = ClaudeProtocol.permissionRequest(from: line) {
                        // Waits for the user, so it can't hold up reading.
                        Task { [weak self] in await self?.handlePermission(request, from: id) }
                    } else {
                        await self?.handle(ClaudeProtocol.events(from: line), from: id)
                    }
                }
            }
            // The reason for a crash arrives separately and can be a moment behind.
            try? await Task.sleep(for: .milliseconds(150))
            await self?.processEnded(id)
        }
    }

    /// Sends one message. Any answer still in progress is stopped first.
    public func ask(_ text: String, tier: ModelTier) async throws -> AsyncStream<BrainEvent> {
        await interrupt()
        try start()
        if tier != model {
            model = tier
            try write(ClaudeProtocol.setModel(tier.rawValue, id: UUID().uuidString))
        }
        turnCount += 1
        let (stream, output) = AsyncStream<BrainEvent>.makeStream()
        turn = Turn(id: turnCount, output: output)
        do {
            try write(ClaudeProtocol.user(text))
        } catch {
            endTurn(error: error.localizedDescription)
            throw error
        }
        return stream
    }

    /// Stops the current answer and waits until Claude is ready for the next message.
    public func interrupt() async {
        guard let current = turn else { return }
        turn?.output.finish()
        let id = current.id
        // An interrupt sent just before Claude picks up the message gets missed, so repeat it.
        let attempts = Task {
            for _ in 0..<8 {
                self.sendInterrupt(forTurn: id)
                try await Task.sleep(for: .seconds(0.5))
            }
            self.giveUp(onTurn: id)
        }
        await withCheckedContinuation { turn?.idleWaiters.append($0) }
        attempts.cancel()
    }

    /// Forgets the conversation.
    public func reset() {
        endTurn(error: nil)
        stopProcess()
    }

    // MARK: - Private

    private func write(_ data: Data) throws {
        guard let input, process?.isRunning == true else { throw BrainError.stopped(lastErrorOutput) }
        try input.write(contentsOf: data)
    }

    private func handle(_ events: [BrainEvent], from id: Int) {
        guard id == processID else { return }
        for event in events {
            if case .finished(let error) = event { endTurn(error: error) } else { turn?.output.yield(event) }
        }
    }

    private func handlePermission(_ request: ClaudeProtocol.PermissionRequest, from id: Int) async {
        var refusal: String? = "Not allowed."
        if let approver {
            refusal = await Approval.refusal(for: connectorRisk(request.tool, request.input), approver: approver)
        }
        guard id == processID else { return }
        try? write(ClaudeProtocol.permissionAnswer(request, refusal: refusal))
    }

    private func endTurn(error: String?) {
        guard let ended = turn else { return }
        turn = nil
        ended.output.yield(.finished(error: error))
        ended.output.finish()
        ended.idleWaiters.forEach { $0.resume() }
    }

    private func sendInterrupt(forTurn id: Int) {
        guard turn?.id == id else { return }
        try? write(ClaudeProtocol.interrupt(id: UUID().uuidString))
    }

    private func giveUp(onTurn id: Int) {
        guard turn?.id == id else { return }
        endTurn(error: nil)
        stopProcess()
    }

    private func stopProcess() {
        processID += 1
        try? input?.close()
        process?.terminate()
        process = nil
        input = nil
    }

    private func processEnded(_ id: Int) {
        guard id == processID else { return }
        process = nil
        input = nil
        endTurn(error: BrainError.stopped(lastErrorOutput).localizedDescription)
    }

    private func noteErrorOutput(_ text: String, from id: Int) {
        guard id == processID else { return }
        lastErrorOutput = String((lastErrorOutput + text).suffix(400)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
