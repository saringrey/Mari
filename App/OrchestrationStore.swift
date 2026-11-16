import SwiftUI
import MariCore

/// Main-actor mirror of the Orchestrator actor: task list, permission asks, commands.
/// Recreated when the server endpoint or project directory changes; model switches
/// are applied in place so running tasks are never disturbed.
@MainActor
@Observable
final class OrchestrationStore {
    private(set) var tasks: [AgentTask] = []
    private(set) var pendingPermissions: [HarnessPermissionRequest] = []
    var errorMessage: String?
    var selectedTaskID: UUID?

    private let persistence: PersistenceStore?
    private var orchestrator: Orchestrator?
    private var configKey: String?
    private var pollTask: Task<Void, Never>?

    init(persistence: PersistenceStore?) {
        self.persistence = persistence
    }

    var isConfigured: Bool { orchestrator != nil }

    // MARK: - Configuration

    func configure(client: OpenCodeClient?, projectDirectory: String?, modelID: String) async {
        guard let client, let projectDirectory, !projectDirectory.isEmpty else { return }
        let model = HarnessModelRef(id: modelID, providerID: "venice")
        let key = "\(client.baseURL.port ?? 0)|\(projectDirectory)"
        if key != configKey {
            let isReconfigure = configKey != nil
            await orchestrator?.stop()
            let fresh = Orchestrator(driver: client, projectDirectory: projectDirectory, model: model, persistence: persistence)
            orchestrator = fresh
            configKey = key
            await fresh.restore(runningTaskError: isReconfigure
                ? "Server or project directory changed while task was running. Retry to run it again."
                : "App restarted while task was running. Retry to run it again.")
            await fresh.start()
        } else {
            await orchestrator?.updateModel(model)
        }
        await refresh()
        ensurePolling()
    }

    // MARK: - Commands

    func submit(role: AgentRole, title: String, prompt: String, dependsOn: [UUID]) async {
        guard let orchestrator else {
            errorMessage = "Start the agent server and open a project directory first."
            return
        }
        do {
            let task = try await orchestrator.submit(role: role, title: title, prompt: prompt, dependsOn: dependsOn)
            selectedTaskID = task.id
            errorMessage = nil
            await refresh()
            ensurePolling()
        } catch let error as OrchestrationError {
            errorMessage = switch error {
            case .unknownDependency: "A selected dependency no longer exists."
            case .taskNotFound: "Task not found."
            case .notRetryable: "Only finished tasks can be retried or removed."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancel(_ id: UUID) async {
        try? await orchestrator?.cancel(id)
        await refresh()
    }

    func retry(_ id: UUID) async {
        try? await orchestrator?.retry(id)
        await refresh()
        ensurePolling()
    }

    func remove(_ id: UUID) async {
        try? await orchestrator?.remove(id)
        if selectedTaskID == id { selectedTaskID = nil }
        await refresh()
    }

    func reply(to request: HarnessPermissionRequest, decision: PermissionDecision) async {
        await orchestrator?.replyPermission(requestID: request.id, decision: decision)
        await refresh()
    }

    // MARK: - State mirror

    func refresh() async {
        guard let orchestrator else { return }
        tasks = await orchestrator.orderedTasks
        pendingPermissions = await orchestrator.pendingPermissions
    }

    /// Poll while work is in flight; the loop exits when everything is terminal.
    private func ensurePolling() {
        guard pollTask == nil, orchestrator != nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self else { return }
                await self.refresh()
                let active = self.tasks.contains { !$0.isTerminal } || !self.pendingPermissions.isEmpty
                if !active { break }
            }
            self?.pollTask = nil
        }
    }
}