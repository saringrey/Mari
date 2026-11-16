import Foundation

/// The harness surface the orchestrator needs. OpenCodeClient conforms; tests mock it.
public protocol HarnessDriver: Sendable {
    func createSession(_ request: OpenCodeClient.CreateSessionRequest) async throws -> HarnessSession
    func prompt(sessionID: String, text: String) async throws
    func interrupt(sessionID: String) async throws
    func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws
    func events() -> AsyncThrowingStream<HarnessEvent, Error>
}

extension OpenCodeClient: HarnessDriver {
    public func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws {
        try await replyPermission(sessionID: sessionID, requestID: requestID, decision: decision, message: nil)
    }
}

public enum OrchestrationError: Error, Equatable {
    case unknownDependency(UUID)
    case taskNotFound(UUID)
    case notRetryable
}

/// Dependency-aware, bounded-parallel task orchestration over harness sessions.
/// Mutating roles run in isolated git worktrees; shared-workspace tasks serialize.
public actor Orchestrator {
    public private(set) var tasks: [UUID: AgentTask] = [:]
    public private(set) var order: [UUID] = []
    public private(set) var pendingPermissions: [HarnessPermissionRequest] = []

    private let driver: HarnessDriver
    private let projectDirectory: String
    private var model: HarnessModelRef
    private let worktrees: WorktreeManager
    private let maxConcurrent: Int
    private let persistence: PersistenceStore?
    private var eventTask: Task<Void, Never>?
    private var sessionText: [String: String] = [:]
    private let summaryCap = 4000
    private var started = false

    public init(
        driver: HarnessDriver,
        projectDirectory: String,
        model: HarnessModelRef,
        worktrees: WorktreeManager = WorktreeManager(),
        maxConcurrent: Int = 2,
        persistence: PersistenceStore? = nil
    ) {
        self.driver = driver
        self.projectDirectory = projectDirectory
        self.model = model
        self.worktrees = worktrees
        self.maxConcurrent = max(1, maxConcurrent)
        self.persistence = persistence
    }

    public var orderedTasks: [AgentTask] { order.compactMap { tasks[$0] } }

    // MARK: - Lifecycle

    public func start() {
        guard !started else { return }
        started = true
        eventTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    for try await event in await self.driver.events() {
                        await self.handle(event)
                    }
                } catch {
                    if Task.isCancelled { return }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
        pump()
    }

    public func stop() {
        started = false
        eventTask?.cancel()
        eventTask = nil
    }

    /// Reload persisted tasks. Running tasks from a previous launch are failed
    /// explicitly — their sessions died with the old server.
    public func restore(runningTaskError: String = "App restarted while task was running. Retry to run it again.") async {
        guard let persistence, let saved = try? await persistence.loadAgentTasks() else { return }
        for var task in saved {
            if task.status == .running {
                task.status = .failed
                task.errorMessage = runningTaskError
                task.updatedAt = Date()
            }
            tasks[task.id] = task
            order.append(task.id)
        }
        pump()
    }

    /// Switch the model for future launches without disturbing running tasks.
    public func updateModel(_ newModel: HarnessModelRef) {
        model = newModel
    }

    // MARK: - Commands

    @discardableResult
    public func submit(role: AgentRole, title: String, prompt: String, dependsOn: [UUID] = [], isolateInWorktree: Bool? = nil) throws -> AgentTask {
        for dep in dependsOn where tasks[dep] == nil { throw OrchestrationError.unknownDependency(dep) }
        let task = AgentTask(role: role, title: title, prompt: prompt, dependsOn: dependsOn, isolateInWorktree: isolateInWorktree)
        tasks[task.id] = task
        order.append(task.id)
        persist(task)
        pump()
        return task
    }

    public func cancel(_ id: UUID) throws {
        guard var task = tasks[id] else { throw OrchestrationError.taskNotFound(id) }
        guard !task.isTerminal else { return }
        if task.status == .running, let sessionID = task.sessionID {
            let driver = driver
            Task { try? await driver.interrupt(sessionID: sessionID) }
        }
        rejectPendingPermissions(sessionID: task.sessionID)
        task.status = .cancelled
        task.updatedAt = Date()
        tasks[id] = task
        persist(task)
        cascadeFailure(from: id, reason: "Dependency \"\(task.title)\" was cancelled.")
        pump()
    }

    /// Answer a surfaced permission ask. Model output never grants authorization;
    /// this is the user's decision, relayed to the harness.
    public func replyPermission(requestID: String, decision: PermissionDecision) async {
        guard let request = pendingPermissions.first(where: { $0.id == requestID }) else { return }
        pendingPermissions.removeAll { $0.id == requestID }
        try? await driver.replyPermission(sessionID: request.sessionID, requestID: requestID, decision: decision)
    }

    public func retry(_ id: UUID) throws {
        guard var task = tasks[id] else { throw OrchestrationError.taskNotFound(id) }
        guard task.isTerminal else { throw OrchestrationError.notRetryable }
        task.status = .queued
        task.sessionID = nil
        task.errorMessage = nil
        task.resultSummary = nil
        task.updatedAt = Date()
        tasks[id] = task
        persist(task)
        pump()
    }

    public func remove(_ id: UUID) throws {
        guard let task = tasks[id] else { throw OrchestrationError.taskNotFound(id) }
        guard task.isTerminal else { throw OrchestrationError.notRetryable }
        tasks.removeValue(forKey: id)
        order.removeAll { $0 == id }
        if let persistence {
            Task { try? await persistence.deleteAgentTask(id: id) }
        }
    }

    // MARK: - Scheduling

    private func pump() {
        guard started else { return }
        let running = tasks.values.filter { $0.status == .running }
        var slots = maxConcurrent - running.count
        guard slots > 0 else { return }
        var sharedRunning = running.contains { !effectiveIsolation($0) }
        for id in order {
            guard slots > 0, let task = tasks[id], task.status == .queued else { continue }
            guard task.dependsOn.allSatisfy({ tasks[$0]?.status == .succeeded }) else { continue }
            let isolated = effectiveIsolation(task)
            if !isolated && sharedRunning { continue }
            if !isolated { sharedRunning = true }
            slots -= 1
            launch(id)
        }
    }

    private func effectiveIsolation(_ task: AgentTask) -> Bool {
        task.isolateInWorktree && worktrees.isGitRepo(projectDirectory)
    }

    private func launch(_ id: UUID) {
        guard var task = tasks[id] else { return }
        task.status = .running
        task.attempts += 1
        task.updatedAt = Date()
        tasks[id] = task
        persist(task)

        let driver = driver
        let model = model
        let projectDirectory = projectDirectory
        let worktrees = worktrees
        let brief = task.role.responsibilityBrief
        let handoff = handoffContext(for: task)
        let policy = ExecutionPolicy(mode: task.role.defaultPolicyMode, trustedDirectories: [projectDirectory])
        Task { [weak self] in
            guard let self else { return }
            do {
                var directory = projectDirectory
                if task.isolateInWorktree, worktrees.isGitRepo(projectDirectory) {
                    let worktree = try worktrees.create(repoPath: projectDirectory, taskID: task.id)
                    directory = worktree.path
                    let stillRunning = await self.attachWorktree(id, path: worktree.path, branch: worktree.branch)
                    if !stillRunning {
                        try? worktrees.remove(repoPath: projectDirectory, worktreePath: worktree.path)
                        return
                    }
                }
                let session = try await driver.createSession(.init(
                    title: "\(task.role.displayName): \(task.title)",
                    parentID: task.parentSessionID,
                    model: model,
                    directory: directory,
                    permissions: policy.harnessRuleset()
                ))
                let accepted = await self.attachSession(id, sessionID: session.id)
                guard accepted else {
                    try? await driver.interrupt(sessionID: session.id)
                    return
                }
                let text = "\(brief)\n\nTask: \(task.title)\n\(task.prompt)\(handoff)"
                try await driver.prompt(sessionID: session.id, text: text)
            } catch {
                await self.fail(id, message: String(describing: error))
            }
        }
    }

    private func handoffContext(for task: AgentTask) -> String {
        let deps = task.dependsOn.compactMap { tasks[$0] }
        guard !deps.isEmpty else { return "" }
        let sections = deps.map { dep in
            "--- \(dep.title) (\(dep.role.displayName)) ---\n\(dep.resultSummary ?? "(no output captured)")"
        }
        return "\n\nResults from prerequisite tasks:\n" + sections.joined(separator: "\n\n")
    }

    private func attachWorktree(_ id: UUID, path: String, branch: String) -> Bool {
        guard var task = tasks[id], task.status == .running else { return false }
        task.worktreePath = path
        task.worktreeBranch = branch
        tasks[id] = task
        persist(task)
        return true
    }

    private func attachSession(_ id: UUID, sessionID: String) -> Bool {
        guard var task = tasks[id], task.status == .running else { return false }
        task.sessionID = sessionID
        tasks[id] = task
        persist(task)
        pump()
        return true
    }

    private func fail(_ id: UUID, message: String) {
        guard var task = tasks[id], task.status == .running else { return }
        task.status = .failed
        task.errorMessage = message
        task.updatedAt = Date()
        tasks[id] = task
        persist(task)
        cascadeFailure(from: id, reason: "Dependency \"\(task.title)\" failed.")
        pump()
    }

    private func cascadeFailure(from id: UUID, reason: String) {
        for (dependentID, var dependent) in tasks where dependent.status == .queued && dependent.dependsOn.contains(id) {
            dependent.status = .failed
            dependent.errorMessage = reason
            dependent.updatedAt = Date()
            tasks[dependentID] = dependent
            persist(dependent)
            cascadeFailure(from: dependentID, reason: reason)
        }
    }

    // MARK: - Events

    private func handle(_ event: HarnessEvent) {
        guard let sessionID = event.sessionID,
              let id = tasks.first(where: { $0.value.sessionID == sessionID })?.key,
              var task = tasks[id], task.status == .running else { return }
        switch event.payload {
        case .textDelta(_, let delta):
            var text = sessionText[sessionID, default: ""] + delta
            if text.count > summaryCap { text = String(text.suffix(summaryCap)) }
            sessionText[sessionID] = text
        case .executionSucceeded, .sessionIdle:
            task.status = .succeeded
            task.resultSummary = sessionText[sessionID]
            task.updatedAt = Date()
            tasks[id] = task
            sessionText.removeValue(forKey: sessionID)
            persist(task)
            pump()
        case .executionFailed(let error):
            task.status = .failed
            task.errorMessage = error ?? "Execution failed."
            task.resultSummary = sessionText[sessionID]
            task.updatedAt = Date()
            tasks[id] = task
            sessionText.removeValue(forKey: sessionID)
            rejectPendingPermissions(sessionID: sessionID)
            persist(task)
            cascadeFailure(from: id, reason: "Dependency \"\(task.title)\" failed.")
            pump()
        case .executionInterrupted:
            task.status = .cancelled
            task.updatedAt = Date()
            tasks[id] = task
            sessionText.removeValue(forKey: sessionID)
            rejectPendingPermissions(sessionID: sessionID)
            persist(task)
            pump()
        case .permissionAsked(let request):
            let policy = ExecutionPolicy(
                mode: task.role.defaultPolicyMode,
                trustedDirectories: [projectDirectory, task.worktreePath].compactMap { $0 })
            switch policy.evaluate(action: request.action, resources: request.resources) {
            case .allow:
                let driver = driver
                Task { try? await driver.replyPermission(sessionID: request.sessionID, requestID: request.id, decision: .once) }
            case .deny:
                let driver = driver
                Task { try? await driver.replyPermission(sessionID: request.sessionID, requestID: request.id, decision: .reject) }
            case .ask:
                if !pendingPermissions.contains(where: { $0.id == request.id }) {
                    pendingPermissions.append(request)
                }
            }
        case .permissionReplied(let requestID):
            pendingPermissions.removeAll { $0.id == requestID }
        default:
            break
        }
    }

    /// A task that is no longer running must not leave the harness blocked on an ask.
    private func rejectPendingPermissions(sessionID: String?) {
        guard let sessionID else { return }
        let stale = pendingPermissions.filter { $0.sessionID == sessionID }
        pendingPermissions.removeAll { $0.sessionID == sessionID }
        let driver = driver
        for request in stale {
            Task { try? await driver.replyPermission(sessionID: sessionID, requestID: request.id, decision: .reject) }
        }
    }

    // MARK: - Helpers

    private func persist(_ task: AgentTask) {
        guard let persistence else { return }
        Task { try? await persistence.saveAgentTask(task) }
    }
}