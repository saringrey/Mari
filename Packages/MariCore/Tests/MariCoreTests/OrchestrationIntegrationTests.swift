import XCTest
@testable import MariCore

/// Live orchestration tests against a real `opencode serve` subprocess.
/// Run with: MARI_INTEGRATION=1 swift test --filter OrchestrationIntegrationTests
/// Without VENICE_API_KEY the tasks are expected to FAIL (provider auth) — that
/// still exercises session creation, prompt delivery, and failure-event routing.
final class OrchestrationIntegrationTests: XCTestCase {
    private var supervisor: OpenCodeSupervisor!
    private var repo: String!

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MARI_INTEGRATION"] == "1", "set MARI_INTEGRATION=1 to run")
        supervisor = OpenCodeSupervisor()
        repo = NSTemporaryDirectory() + "mari-orch-live-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try git(["init", "-q", repo])
        try git(["-C", repo, "config", "user.email", "test@mari.local"])
        try git(["-C", repo, "config", "user.name", "Mari Test"])
        try "base".write(toFile: repo + "/README.md", atomically: true, encoding: .utf8)
        try git(["-C", repo, "add", "."])
        try git(["-C", repo, "commit", "-qm", "init"])
    }

    override func tearDown() async throws {
        if let supervisor { await supervisor.stop() }
        if let repo {
            try? FileManager.default.removeItem(atPath: WorktreeManager().worktreeRoot(forRepo: repo).path)
            try? FileManager.default.removeItem(atPath: repo)
        }
    }

    func testResearcherTaskReachesTerminalState() async throws {
        let client = try await supervisor.start(veniceAPIKey: ProcessInfo.processInfo.environment["VENICE_API_KEY"])
        let orchestrator = Orchestrator(
            driver: client, projectDirectory: repo,
            model: HarnessModelRef(id: "z-ai-glm-5-3-flash", providerID: "venice"))
        await orchestrator.start()
        defer { Task { await orchestrator.stop() } }

        let task = try await orchestrator.submit(role: .researcher, title: "Live probe", prompt: "Reply with exactly: OK")
        let finished = try await waitForTerminal(orchestrator, id: task.id, seconds: 90)
        XCTAssertNotNil(finished.sessionID, "a real harness session must have been created")
        print("live researcher task:", finished.status.rawValue, "error:", finished.errorMessage ?? "none", "summary:", (finished.resultSummary ?? "").prefix(120))
        if ProcessInfo.processInfo.environment["VENICE_API_KEY"] != nil {
            XCTAssertEqual(finished.status, .succeeded)
            XCTAssertFalse((finished.resultSummary ?? "").isEmpty)
        } else {
            XCTAssertEqual(finished.status, .failed, "without a key the provider must reject the prompt")
            XCTAssertNotNil(finished.errorMessage)
        }
    }

    func testBuilderTaskRunsInIsolatedWorktree() async throws {
        let client = try await supervisor.start(veniceAPIKey: ProcessInfo.processInfo.environment["VENICE_API_KEY"])
        let orchestrator = Orchestrator(
            driver: client, projectDirectory: repo,
            model: HarnessModelRef(id: "z-ai-glm-5-3-flash", providerID: "venice"))
        await orchestrator.start()
        defer { Task { await orchestrator.stop() } }

        let task = try await orchestrator.submit(role: .builder, title: "Live builder", prompt: "Reply with exactly: OK")
        // Worktree attachment happens before the prompt; wait for it independently of inference.
        let deadline = Date().addingTimeInterval(30)
        var worktreePath: String?
        while Date() < deadline {
            if let path = await orchestrator.tasks[task.id]?.worktreePath { worktreePath = path; break }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        let path = try XCTUnwrap(worktreePath, "builder task must get a worktree")
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/README.md"))
        XCTAssertNotEqual(path, repo)
        let branch = await orchestrator.tasks[task.id]?.worktreeBranch
        XCTAssertTrue((branch ?? "").hasPrefix("mari/"))

        let finished = try await waitForTerminal(orchestrator, id: task.id, seconds: 90)
        print("live builder task:", finished.status.rawValue, "worktree:", path)
        // Main tree must be untouched regardless of inference outcome.
        let mainContent = try String(contentsOfFile: repo + "/README.md", encoding: .utf8)
        XCTAssertEqual(mainContent, "base")
    }

    private func waitForTerminal(_ orchestrator: Orchestrator, id: UUID, seconds: Double) async throws -> AgentTask {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let task = await orchestrator.tasks[id], task.isTerminal { return task }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw HarnessError.readinessTimeout(seconds: seconds)
    }

    private func git(_ args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
    }
}