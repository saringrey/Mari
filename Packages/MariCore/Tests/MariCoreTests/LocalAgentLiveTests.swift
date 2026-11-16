import XCTest
@testable import MariCore

/// Live agent tool-use proof against a real local model + real `opencode serve`.
/// Run with: MARI_LOCAL_LIVE=1 MARI_LOCAL_MODEL=Qwen3.8-27B-Abliterated-MXFP4 swift test --filter LocalAgentLiveTests
/// Loads the named MLX model, registers it as the mari-local provider exactly as the app does,
/// then asks the agent to write and read back a file, gating every permission with ExecutionPolicy.
final class LocalAgentLiveTests: XCTestCase {
    func testLocalAgentWritesAndExecutesWithTools() async throws {
        guard ProcessInfo.processInfo.environment["MARI_LOCAL_LIVE"] == "1" else {
            throw XCTSkip("set MARI_LOCAL_LIVE=1 to run a real local agent")
        }
        let wanted = ProcessInfo.processInfo.environment["MARI_LOCAL_MODEL"] ?? "Qwen3.8-27B-Abliterated-MXFP4"
        let models = LocalModelScanner().scan()
        guard let model = models.first(where: { $0.runtime == .mlx && $0.name == wanted && $0.sizeBytes > 0 }) else {
            throw XCTSkip("MLX model not installed: \(wanted)")
        }
        guard let executable = LocalRuntimeLocator().locateAll()[.mlx] else {
            throw XCTSkip("no MLX runtime on this machine")
        }

        let dir = NSTemporaryDirectory() + "mari-agent-live-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let profile = URL(fileURLWithPath: dir).appendingPathComponent("profile")

        let server = LocalModelServer(loadTimeout: 300)
        defer { server.emergencyStop() }
        let started = Date()
        let endpoint = try await server.load(model, options: LoadOptions(), executable: executable)
        print("LOADED \(model.name) in \(Int(Date().timeIntervalSince(started)))s at \(endpoint.baseURL)")

        let supervisor = OpenCodeSupervisor()
        defer { Task { await supervisor.stop() } }
        var environment = try HarnessLocalProvider.environment(
            for: endpoint, name: model.name, contextLength: 32768, outputLimit: 2048,
            instructions: "You are Mari's coding agent. Use your tools to inspect and modify the project. "
                + "Write files with the write tool and run commands with the bash tool. Report what you did.")
        environment.merge(HarnessLocalProvider.privateProfileEnvironment(root: profile)) { _, new in new }
        let client = try await supervisor.start(extraEnv: environment)
        print("opencode version:", try await client.info().version)

        let policy = ExecutionPolicy(mode: .autonomous, trustedDirectories: [dir])
        let session = try await client.createSession(.init(
            title: "Local tool proof", model: HarnessLocalProvider.model,
            directory: dir, permissions: policy.harnessRuleset()))

        let collector = ToolCollector()
        let consumer = Task {
            do {
                for try await event in client.events() {
                    guard event.sessionID == session.id else { continue }
                    await collector.append(event)
                    if case .permissionAsked(let request) = event.payload {
                        let decision = policy.evaluate(action: request.action, resources: request.resources)
                        print("PERMISSION \(request.action) \(request.resources) -> \(decision)")
                        // A surfaced ask means the gate wanted a human; refuse it in an unattended test.
                        try await client.replyPermission(sessionID: session.id, requestID: request.id,
                                                         decision: decision == .allow ? .once : .reject)
                    }
                }
            } catch {}
        }
        defer { consumer.cancel() }

        let expected = "mari-27b-tool-proof"
        try await client.prompt(sessionID: session.id, text:
            "Use the write tool to create a file named proof.txt in the project root containing exactly "
            + "this line: \(expected). Then use the bash tool to run `cat proof.txt` and report its output.")

        let deadline = Date().addingTimeInterval(420)
        while Date() < deadline {
            if await collector.finished { break }
            if await collector.failure != nil { break }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        let failure = await collector.failure
        let tools = await collector.toolNames
        let text = await collector.text
        let reasoning = await collector.reasoningLength
        print("TOOLS \(tools)")
        print("REASONING chars \(reasoning)")
        print("REPLY \(text.prefix(400))")
        XCTAssertNil(failure, "agent execution failed: \(failure ?? "-")")
        let finished = await collector.finished
        XCTAssertTrue(finished, "agent did not reach idle within 420s")
        XCTAssertTrue(tools.contains("write"), "agent never called the write tool: \(tools)")
        XCTAssertTrue(tools.contains("bash"), "agent never called the bash tool: \(tools)")

        let written = try String(contentsOfFile: dir + "/proof.txt", encoding: .utf8)
        XCTAssertEqual(written.trimmingCharacters(in: .whitespacesAndNewlines), expected)
        let diffs = try await client.diff(sessionID: session.id)
        XCTAssertTrue(diffs.contains { $0.file.hasSuffix("proof.txt") }, "no diff recorded for proof.txt")
        print("DIFFS \(diffs.map(\.file))")

        await server.unload()
    }
}

private actor ToolCollector {
    private(set) var toolNames: [String] = []
    private(set) var text = ""
    private(set) var reasoningLength = 0
    private(set) var finished = false
    private(set) var failure: String?

    func append(_ event: HarnessEvent) {
        switch event.payload {
        case .toolCalled(let toolID, _): toolNames.append(toolID)
        case .textDelta(_, let delta): text += delta
        case .reasoningDelta(_, let delta): reasoningLength += delta.count
        case .sessionIdle: finished = true
        case .executionFailed(let error): failure = error ?? "execution failed"
        default: break
        }
    }
}