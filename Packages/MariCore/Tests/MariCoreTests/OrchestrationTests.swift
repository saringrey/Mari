import XCTest
@testable import MariCore

// MARK: - Mock driver

actor MockDriver: HarnessDriver {
    private(set) var created: [OpenCodeClient.CreateSessionRequest] = []
    private(set) var prompts: [(sessionID: String, text: String)] = []
    private(set) var interrupts: [String] = []
    private(set) var permissionReplies: [(sessionID: String, requestID: String, decision: PermissionDecision)] = []
    var failCreate = false
    private var counter = 0
    private var continuation: AsyncThrowingStream<HarnessEvent, Error>.Continuation?
    private var buffer: [HarnessEvent] = []

    func createSession(_ request: OpenCodeClient.CreateSessionRequest) async throws -> HarnessSession {
        if failCreate { throw HarnessError.spawnFailed("mock create failure") }
        counter += 1
        created.append(request)
        return HarnessSession(id: "mock-\(counter)", title: request.title, directory: request.location?.directory)
    }

    func prompt(sessionID: String, text: String) async throws {
        prompts.append((sessionID, text))
    }

    func interrupt(sessionID: String) async throws {
        interrupts.append(sessionID)
    }

    func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws {
        permissionReplies.append((sessionID, requestID, decision))
    }

    nonisolated func events() -> AsyncThrowingStream<HarnessEvent, Error> {
        AsyncThrowingStream { continuation in
            Task { await self.register(continuation) }
        }
    }

    private func register(_ c: AsyncThrowingStream<HarnessEvent, Error>.Continuation) {
        continuation = c
        for event in buffer { c.yield(event) }
        buffer.removeAll()
    }

    func emit(_ type: String, sessionID: String, extra: [String: JSONValue] = [:]) {
        var data: [String: JSONValue] = ["sessionID": .string(sessionID)]
        for (key, value) in extra { data[key] = value }
        let event = HarnessEvent(json: .object(["type": .string(type), "data": .object(data)]))!
        if let continuation { continuation.yield(event) } else { buffer.append(event) }
    }
}

private func waitUntil(_ description: String, timeout: TimeInterval = 5, condition: @escaping () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTFail("timed out waiting for: \(description)")
}

// MARK: - Orchestrator tests

final class OrchestratorTests: XCTestCase {
    private var dir: String!
    private var driver: MockDriver!
    private var orchestrator: Orchestrator!

    override func setUp() async throws {
        dir = NSTemporaryDirectory() + "mari-orch-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        driver = MockDriver()
        orchestrator = Orchestrator(
            driver: driver, projectDirectory: dir,
            model: HarnessModelRef(id: "test-model", providerID: "venice"),
            maxConcurrent: 2)
    }

    override func tearDown() async throws {
        await orchestrator.stop()
        try? FileManager.default.removeItem(atPath: WorktreeManager().worktreeRoot(forRepo: dir).path)
        try? FileManager.default.removeItem(atPath: dir)
    }

    func testSubmitRunsAndSucceedsWithRoleBrief() async throws {
        await orchestrator.start()
        let task = try await orchestrator.submit(role: .researcher, title: "Probe", prompt: "Find the docs.")
        try await waitUntil("prompt sent") { await self.driver.prompts.count == 1 }
        let prompt = await driver.prompts[0]
        XCTAssertTrue(prompt.text.contains("RESEARCHER"))
        XCTAssertTrue(prompt.text.contains("Find the docs."))

        let sessionID = prompt.sessionID
        await driver.emit("session.text.delta", sessionID: sessionID, extra: ["delta": .string("Docs found.")])
        await driver.emit("session.idle", sessionID: sessionID)
        try await waitUntil("task succeeded") { await self.orchestrator.tasks[task.id]?.status == .succeeded }
        let finished = await orchestrator.tasks[task.id]
        XCTAssertEqual(finished?.resultSummary, "Docs found.")
        XCTAssertEqual(finished?.attempts, 1)
    }

    func testDependencyWaitsAndReceivesHandoff() async throws {
        await orchestrator.start()
        let a = try await orchestrator.submit(role: .planner, title: "Plan", prompt: "Make a plan.")
        let b = try await orchestrator.submit(role: .reviewer, title: "Review", prompt: "Review the plan.", dependsOn: [a.id])

        try await waitUntil("A prompt sent") { await self.driver.prompts.count == 1 }
        let bStatus = await orchestrator.tasks[b.id]?.status
        XCTAssertEqual(bStatus, .queued, "dependent must wait")

        let sessionA = await driver.prompts[0].sessionID
        await driver.emit("session.text.delta", sessionID: sessionA, extra: ["delta": .string("Plan: step 1, step 2.")])
        await driver.emit("session.idle", sessionID: sessionA)

        try await waitUntil("B prompt sent") { await self.driver.prompts.count == 2 }
        let promptB = await driver.prompts[1]
        XCTAssertTrue(promptB.text.contains("Plan: step 1, step 2."), "handoff must include A's result")
        XCTAssertTrue(promptB.text.contains("REVIEWER"))
    }

    func testBoundedParallelExecution() async throws {
        // Real git repo so worktree isolation is effective.
        try makeGitRepo(at: dir)
        await orchestrator.start()
        let a = try await orchestrator.submit(role: .builder, title: "A", prompt: "a")
        let b = try await orchestrator.submit(role: .builder, title: "B", prompt: "b")
        let c = try await orchestrator.submit(role: .builder, title: "C", prompt: "c")

        try await waitUntil("two running") {
            await self.orchestrator.tasks.values.filter { $0.status == .running }.count == 2
        }
        let cStatus = await orchestrator.tasks[c.id]?.status
        XCTAssertEqual(cStatus, .queued, "third task must wait for a slot")
        try await waitUntil("two prompts sent") { await self.driver.prompts.count == 2 }
        let aWorktree = await orchestrator.tasks[a.id]?.worktreePath
        XCTAssertNotNil(aWorktree, "builder must run in a worktree")
        XCTAssertNotEqual(aWorktree, dir)

        let sessionA = await driver.prompts.first { $0.text.contains("Task: A") }?.sessionID
        XCTAssertNotNil(sessionA)
        await driver.emit("session.idle", sessionID: sessionA!)
        try await waitUntil("C starts after slot frees") { await self.orchestrator.tasks[c.id]?.status == .running }
        _ = b
    }

    func testSharedWorkspaceSerializes() async throws {
        // Non-git dir: isolation impossible, shared tasks must serialize.
        await orchestrator.start()
        let a = try await orchestrator.submit(role: .researcher, title: "A", prompt: "a")
        let b = try await orchestrator.submit(role: .researcher, title: "B", prompt: "b")
        try await waitUntil("A prompt sent") { await self.driver.prompts.count == 1 }
        let bStatus = await orchestrator.tasks[b.id]?.status
        XCTAssertEqual(bStatus, .queued, "second shared-workspace task must wait")

        let sessionA = await driver.prompts[0].sessionID
        await driver.emit("session.idle", sessionID: sessionA)
        try await waitUntil("B starts") { await self.orchestrator.tasks[b.id]?.status == .running }
    }

    func testCancelInterruptsSession() async throws {
        await orchestrator.start()
        let task = try await orchestrator.submit(role: .builder, title: "Long", prompt: "work")
        try await waitUntil("prompt sent") { await self.driver.prompts.count == 1 }
        let sessionID = await driver.prompts[0].sessionID
        try await orchestrator.cancel(task.id)
        try await waitUntil("interrupt sent") { await self.driver.interrupts.contains(sessionID) }
        let status = await orchestrator.tasks[task.id]?.status
        XCTAssertEqual(status, .cancelled)
    }

    func testRetryRequeuesFailedTask() async throws {
        await orchestrator.start()
        let task = try await orchestrator.submit(role: .tester, title: "Tests", prompt: "run tests")
        try await waitUntil("prompt sent") { await self.driver.prompts.count == 1 }
        let sessionID = await driver.prompts[0].sessionID
        await driver.emit("session.execution.failed", sessionID: sessionID, extra: ["error": .string("boom")])
        try await waitUntil("failed") { await self.orchestrator.tasks[task.id]?.status == .failed }

        try await orchestrator.retry(task.id)
        try await waitUntil("second attempt") { await self.driver.prompts.count == 2 }
        let retried = await orchestrator.tasks[task.id]
        XCTAssertEqual(retried?.attempts, 2)
        XCTAssertNil(retried?.errorMessage)
    }

    func testFailureCascadesToDependents() async throws {
        await orchestrator.start()
        let a = try await orchestrator.submit(role: .planner, title: "Plan", prompt: "plan")
        let b = try await orchestrator.submit(role: .builder, title: "Build", prompt: "build", dependsOn: [a.id])
        try await waitUntil("A prompt sent") { await self.driver.prompts.count == 1 }
        let sessionA = await driver.prompts[0].sessionID
        await driver.emit("session.execution.failed", sessionID: sessionA, extra: ["error": .string("no plan")])
        try await waitUntil("B cascade-failed") { await self.orchestrator.tasks[b.id]?.status == .failed }
        let bError = await orchestrator.tasks[b.id]?.errorMessage
        XCTAssertEqual(bError, "Dependency \"Plan\" failed.")
    }

    func testUnknownDependencyRejected() async throws {
        do {
            _ = try await orchestrator.submit(role: .builder, title: "X", prompt: "x", dependsOn: [UUID()])
            XCTFail("expected unknownDependency")
        } catch OrchestrationError.unknownDependency {}
    }

    func testObserveRoleAutoDeniesWrite() async throws {
        await orchestrator.start()
        _ = try await orchestrator.submit(role: .researcher, title: "Read", prompt: "read only")
        try await waitUntil("prompt sent") { await self.driver.prompts.count == 1 }
        let sessionID = await driver.prompts[0].sessionID
        await driver.emit("permission.asked", sessionID: sessionID, extra: [
            "id": .string("perm-1"), "action": .string("edit"),
            "resources": .array([.string(dir + "/file.txt")])
        ])
        try await waitUntil("auto-rejected") {
            await self.driver.permissionReplies.contains { $0.requestID == "perm-1" && $0.decision == .reject }
        }
        let pending = await orchestrator.pendingPermissions
        XCTAssertTrue(pending.isEmpty, "observe-role writes must never surface as asks")
    }

    func testBuildRoleCommandSurfacesAskAndUserReplies() async throws {
        await orchestrator.start()
        _ = try await orchestrator.submit(role: .builder, title: "Build", prompt: "build it")
        try await waitUntil("prompt sent") { await self.driver.prompts.count == 1 }
        let sessionID = await driver.prompts[0].sessionID
        await driver.emit("permission.asked", sessionID: sessionID, extra: [
            "id": .string("perm-2"), "action": .string("bash"),
            "resources": .array([.string("swift test")])
        ])
        try await waitUntil("ask surfaced") {
            await self.orchestrator.pendingPermissions.contains { $0.id == "perm-2" }
        }
        await orchestrator.replyPermission(requestID: "perm-2", decision: .once)
        try await waitUntil("reply relayed") {
            await self.driver.permissionReplies.contains { $0.requestID == "perm-2" && $0.decision == .once }
        }
        let pending = await orchestrator.pendingPermissions
        XCTAssertTrue(pending.isEmpty)
    }

    func testDestructiveCommandAlwaysAsks() async throws {
        await orchestrator.start()
        _ = try await orchestrator.submit(role: .builder, title: "Build", prompt: "build it")
        try await waitUntil("prompt sent") { await self.driver.prompts.count == 1 }
        let sessionID = await driver.prompts[0].sessionID
        await driver.emit("permission.asked", sessionID: sessionID, extra: [
            "id": .string("perm-3"), "action": .string("bash"),
            "resources": .array([.string("rm -rf /tmp/something")])
        ])
        try await waitUntil("destructive ask surfaced") {
            await self.orchestrator.pendingPermissions.contains { $0.id == "perm-3" }
        }
        let replies = await driver.permissionReplies
        XCTAssertFalse(replies.contains { $0.requestID == "perm-3" }, "destructive commands must not be auto-approved")
    }

    func testWorktreeEditAutoAllowed() async throws {
        try makeGitRepo(at: dir)
        await orchestrator.start()
        let task = try await orchestrator.submit(role: .builder, title: "Build", prompt: "build it")
        try await waitUntil("prompt sent") { await self.driver.prompts.count == 1 }
        let sessionID = await driver.prompts[0].sessionID
        try await waitUntil("worktree attached") { await self.orchestrator.tasks[task.id]?.worktreePath != nil }
        let worktree = await orchestrator.tasks[task.id]?.worktreePath
        await driver.emit("permission.asked", sessionID: sessionID, extra: [
            "id": .string("perm-4"), "action": .string("edit"),
            "resources": .array([.string(worktree! + "/file.txt")])
        ])
        try await waitUntil("auto-allowed in trusted worktree") {
            await self.driver.permissionReplies.contains { $0.requestID == "perm-4" && $0.decision == .once }
        }
    }

    func testCancelRejectsPendingPermissions() async throws {
        await orchestrator.start()
        let task = try await orchestrator.submit(role: .builder, title: "Build", prompt: "build it")
        try await waitUntil("prompt sent") { await self.driver.prompts.count == 1 }
        let sessionID = await driver.prompts[0].sessionID
        await driver.emit("permission.asked", sessionID: sessionID, extra: [
            "id": .string("perm-5"), "action": .string("bash"),
            "resources": .array([.string("swift build")])
        ])
        try await waitUntil("ask surfaced") {
            await self.orchestrator.pendingPermissions.contains { $0.id == "perm-5" }
        }
        try await orchestrator.cancel(task.id)
        try await waitUntil("stale ask rejected") {
            await self.driver.permissionReplies.contains { $0.requestID == "perm-5" && $0.decision == .reject }
        }
        let pending = await orchestrator.pendingPermissions
        XCTAssertTrue(pending.isEmpty)
    }

    func testCreateFailureMarksTaskFailed() async throws {
        await driver.setFailCreate(true)
        await orchestrator.start()
        let task = try await orchestrator.submit(role: .builder, title: "X", prompt: "x")
        try await waitUntil("failed") { await self.orchestrator.tasks[task.id]?.status == .failed }
        let error = await orchestrator.tasks[task.id]?.errorMessage
        XCTAssertNotNil(error)
    }

    func testRestoreFailsPreviouslyRunningTasks() async throws {
        let store = try PersistenceStore(url: URL(fileURLWithPath: dir).appendingPathComponent("test.sqlite"))
        var task = AgentTask(role: .builder, title: "Stale", prompt: "x", status: .running)
        task.sessionID = "old-session"
        try await store.saveAgentTask(task)
        let queued = AgentTask(role: .planner, title: "Queued", prompt: "y")
        try await store.saveAgentTask(queued)

        let restored = Orchestrator(driver: driver, projectDirectory: dir,
                                     model: HarnessModelRef(id: "m", providerID: "venice"), persistence: store)
        await restored.restore()
        let tasks = await restored.orderedTasks
        XCTAssertEqual(tasks.count, 2)
        XCTAssertEqual(tasks.first { $0.id == task.id }?.status, .failed)
        XCTAssertEqual(tasks.first { $0.id == queued.id }?.status, .queued)
        await restored.stop()
    }

    private func makeGitRepo(at path: String) throws {
        try run("git", ["init", "-q", path])
        try run("git", ["-C", path, "config", "user.email", "test@mari.local"])
        try run("git", ["-C", path, "config", "user.name", "Mari Test"])
        try "hello".write(toFile: path + "/README.md", atomically: true, encoding: .utf8)
        try run("git", ["-C", path, "add", "."])
        try run("git", ["-C", path, "commit", "-qm", "init"])
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = [tool] + args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "\(tool) \(args.joined(separator: " ")) failed")
    }
}

extension MockDriver {
    func setFailCreate(_ value: Bool) { failCreate = value }
}

// MARK: - Worktree tests

final class WorktreeManagerTests: XCTestCase {
    private var repo: String!
    private let manager = WorktreeManager()

    override func setUp() async throws {
        repo = NSTemporaryDirectory() + "mari-wt-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try run("git", ["init", "-q", repo])
        try run("git", ["-C", repo, "config", "user.email", "test@mari.local"])
        try run("git", ["-C", repo, "config", "user.name", "Mari Test"])
        try "base".write(toFile: repo + "/file.txt", atomically: true, encoding: .utf8)
        try run("git", ["-C", repo, "add", "."])
        try run("git", ["-C", repo, "commit", "-qm", "init"])
    }

    override func tearDown() async throws {
        let root = manager.worktreeRoot(forRepo: repo).path
        try? FileManager.default.removeItem(atPath: root)
        try? FileManager.default.removeItem(atPath: repo)
    }

    func testCreateIsolatesChangesAndRemoveKeepsBranch() throws {
        let taskID = UUID()
        let (path, branch) = try manager.create(repoPath: repo, taskID: taskID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/file.txt"))
        XCTAssertTrue(manager.isGitRepo(path))

        try "worktree edit".write(toFile: path + "/file.txt", atomically: true, encoding: .utf8)
        let mainContent = try String(contentsOfFile: repo + "/file.txt", encoding: .utf8)
        XCTAssertEqual(mainContent, "base", "worktree edit must not touch main tree")

        try run("git", ["-C", path, "add", "."])
        try run("git", ["-C", path, "commit", "-qm", "agent work"])

        try manager.remove(repoPath: repo, worktreePath: path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        let branches = try output("git", ["-C", repo, "branch", "--list", branch])
        XCTAssertTrue(branches.contains(branch), "branch must survive worktree removal")
    }

    func testDiscardDeletesBranch() throws {
        let (path, branch) = try manager.create(repoPath: repo, taskID: UUID())
        try manager.discard(repoPath: repo, worktreePath: path, branch: branch)
        let branches = try output("git", ["-C", repo, "branch", "--list", branch])
        XCTAssertFalse(branches.contains(branch))
    }

    func testIsGitRepoDetection() throws {
        XCTAssertTrue(manager.isGitRepo(repo))
        let plain = NSTemporaryDirectory() + "mari-plain-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: plain) }
        XCTAssertFalse(manager.isGitRepo(plain))
    }

    func testCreateFailsOnNonRepo() throws {
        let plain = NSTemporaryDirectory() + "mari-plain-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: plain)
            try? FileManager.default.removeItem(atPath: manager.worktreeRoot(forRepo: plain).path)
        }
        XCTAssertThrowsError(try manager.create(repoPath: plain, taskID: UUID()))
    }

    private func run(_ tool: String, _ args: [String]) throws {
        _ = try output(tool, args)
    }

    private func output(_ tool: String, _ args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = [tool] + args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "\(tool) \(args.joined(separator: " ")) failed")
        return String(data: data, encoding: .utf8) ?? ""
    }
}