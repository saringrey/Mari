import SwiftUI
import MariCore
import AppKit

/// A single OpenCode agent session, driven by harness events.
@MainActor
@Observable
final class AgentSession: Identifiable {
    struct Message: Identifiable, Equatable {
        let id: String
        var role: Role
        var text: String
        var isStreaming: Bool
        var reasoning: String = ""
        enum Role { case user, assistant, system }
    }

    struct ToolActivity: Identifiable, Equatable {
        let id: String
        var input: String
        var state: State
        var output: String?
        var startedAt: Date
        enum State { case running, success, failed }
    }

    let id: String
    let createdAt: Date
    var title: String
    var messages: [Message] = []
    var tools: [ToolActivity] = []
    var isRunning = false
    var costUSD: Double = 0
    var usage: HarnessUsage?
    var errorMessage: String?
    var diffs: [HarnessFileDiff] = []
    var directory: String?
    var unsentDraft = ""
    var memoryID: String?
    var modelID: String?
    var injectedSkillKeys: Set<String> = []
    /// Live record of what the model is doing, for the monitor pane. Not saved.
    let monitor = ModelMonitorLog()

    init(id: String, title: String, directory: String?, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.directory = directory
        self.createdAt = createdAt
    }

    func appendUserMessage(_ text: String) {
        if messages.isEmpty, title.hasPrefix("Session ") {
            title = String((text.split(whereSeparator: \.isNewline).first ?? Substring(text)).prefix(56))
        }
        messages.append(Message(id: "user-\(UUID().uuidString)", role: .user, text: text, isStreaming: false))
    }

    func appendSystemNote(_ text: String) {
        messages.append(Message(id: "sys-\(UUID().uuidString)", role: .system, text: text, isStreaming: false))
    }

    func applyTextDelta(messageID: String, delta: String) {
        if let index = messages.firstIndex(where: { $0.id == messageID }) {
            messages[index].text += delta
            messages[index].isStreaming = true
        } else {
            messages.append(Message(id: messageID, role: .assistant, text: delta, isStreaming: true))
        }
    }

    func applyReasoningDelta(messageID: String, delta: String) {
        if let index = messages.firstIndex(where: { $0.id == messageID }) {
            messages[index].reasoning += delta
            messages[index].isStreaming = true
        } else {
            messages.append(Message(id: messageID, role: .assistant, text: "", isStreaming: true, reasoning: delta))
        }
    }

    func finalizeStreaming() {
        for index in messages.indices where messages[index].isStreaming {
            messages[index].isStreaming = false
        }
    }
}

/// What runs an agent session: Mari's own tool loop, or the OpenCode program.
enum AgentEngine: String, CaseIterable, Identifiable {
    case mari, openCode

    var id: Self { self }

    var displayName: String {
        switch self {
        case .mari: return "Mari"
        case .openCode: return "OpenCode"
        }
    }

    var note: String {
        switch self {
        case .mari: return "Built in. Talks straight to the model with a short prompt, so small context windows go further. Needs nothing else installed."
        case .openCode: return "Runs sessions through the OpenCode program. Larger toolset and prompt (about 26,000 tokens before your first message)."
        }
    }

    /// Sessions keep the engine that created them; Mari's own carry this prefix.
    static let nativePrefix = "mari_"

    static func of(sessionID: String) -> AgentEngine {
        sessionID.hasPrefix(nativePrefix) ? .mari : .openCode
    }
}

/// Owns the agent engines, routes events to sessions, enforces execution policy.
@MainActor
@Observable
final class HarnessStore {
    private(set) var serverState: OpenCodeSupervisor.State = .stopped
    private(set) var serverError: String?
    private(set) var sessions: [AgentSession] = []
    var activeSessionID: String? {
        didSet {
            guard activeSessionID != oldValue, !isRestoring, let persistence, let activeSessionID else { return }
            Task { try? await persistence.setSetting(key: "activeAgentSessionID", value: activeSessionID) }
        }
    }
    private(set) var pendingPermissions: [HarnessPermissionRequest] = []
    var projectDirectory: String? {
        didSet {
            if let dir = projectDirectory {
                policy.trustedDirectories = [dir]
            }
            onProjectDirectoryChange?(projectDirectory)
        }
    }
    var policy = ExecutionPolicy(mode: .build)
    var selectedModelID: String = "z-ai-glm-5-3-flash"
    var persistence: PersistenceStore?
    var onProjectDirectoryChange: ((String?) -> Void)?
    private(set) var isPreparing = false
    private(set) var isRestoring = true
    var hasActiveWork: Bool { isPreparing || sessions.contains(where: \.isRunning) }
    /// Longest reply a local model may write in one agent step. Applies from the next message.
    var localReplyLimit: Int = UserDefaults.standard.object(forKey: "agentLocalReplyLimit") as? Int ?? HarnessLocalProvider.outputLimit {
        didSet { UserDefaults.standard.set(localReplyLimit, forKey: "agentLocalReplyLimit") }
    }
    /// Run the agent server apart from the user's OpenCode account, so that account's
    /// provider policy does not apply to it. Off unless the user turns it on.
    var usesPrivateProfile: Bool = UserDefaults.standard.bool(forKey: "agentPrivateProfile") {
        didSet {
            guard usesPrivateProfile != oldValue else { return }
            UserDefaults.standard.set(usesPrivateProfile, forKey: "agentPrivateProfile")
            providerBlocked = false
            // Restart now, so the next session is created in the profile it will run in.
            guard isServerRunning, !hasActiveWork else { return }
            Task { _ = try? await connect(veniceAPIKey: currentKey, environment: requestedEnvironment) }
        }
    }
    /// Set when OpenCode refused the selected provider, which is what an account policy does.
    private(set) var providerBlocked = false
    /// The engine new sessions are created with.
    var engine: AgentEngine = UserDefaults.standard.string(forKey: "agentEngine").flatMap(AgentEngine.init(rawValue:)) ?? .mari {
        didSet {
            guard engine != oldValue else { return }
            UserDefaults.standard.set(engine.rawValue, forKey: "agentEngine")
            if engine == .openCode, !isServerRunning, !hasActiveWork {
                Task { await startServer(veniceAPIKey: keyProvider?()) }
            }
        }
    }
    /// Whether a new session can be started right now.
    var isReady: Bool { engine == .mari || isServerRunning }
    var keyProvider: (() -> String?)?
    @ObservationIgnored private var nativeAgents: [String: NativeAgent] = [:]
    @ObservationIgnored private let nativeEvents = AsyncStream<HarnessEvent>.makeStream()
    @ObservationIgnored private var nativeEventTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<OpenCodeClient, Error>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private var currentEnvironment: [String: String] = [:]
    /// The model's own settings from the last start, before the profile directories are added.
    private var requestedEnvironment: [String: String] = [:]
    private var currentKey: String?

    private let supervisor = OpenCodeSupervisor()
    private(set) var client: OpenCodeClient?
    private var eventTask: Task<Void, Never>?
    private var stateTask: Task<Void, Never>?
    private var sessionCounter = 0

    var activeSession: AgentSession? {
        sessions.first { $0.id == activeSessionID }
    }

    var isServerRunning: Bool {
        if case .running = serverState { return true }
        return false
    }

    // MARK: - Server lifecycle

    func startServer(veniceAPIKey: String?) async {
        guard !hasActiveWork else { return }
        serverError = nil
        do {
            _ = try await connect(veniceAPIKey: veniceAPIKey, environment: [:])
        } catch {
            serverError = (error as? HarnessError)?.userMessage ?? error.localizedDescription
        }
    }

    private func connect(veniceAPIKey: String?, environment requested: [String: String]) async throws -> OpenCodeClient {
        let environment = effectiveEnvironment(requested)
        if let startTask {
            _ = try await startTask.value
        }
        if let client, isServerRunning, currentEnvironment == environment, currentKey == veniceAPIKey {
            return client
        }
        let task = Task {
            if client != nil || serverState != .stopped {
                eventTask?.cancel()
                stateTask?.cancel()
                await supervisor.stop()
                client = nil
            }
            serverState = .starting
            do {
                let connected = try await supervisor.start(veniceAPIKey: veniceAPIKey, extraEnv: environment)
                client = connected
                currentEnvironment = environment
                requestedEnvironment = requested
                currentKey = veniceAPIKey
                serverState = await supervisor.state
                serverError = nil
                subscribeEvents(connected)
                subscribeState()
                return connected
            } catch {
                serverState = await supervisor.state
                throw error
            }
        }
        startTask = task
        defer { startTask = nil }
        return try await task.value
    }

    /// What the server is actually launched with: the model's settings plus the private profile, if on.
    private func effectiveEnvironment(_ requested: [String: String]) -> [String: String] {
        guard usesPrivateProfile, let directory = AppPaths.dataDirectory else { return requested }
        let profile = HarnessLocalProvider.privateProfileEnvironment(
            root: directory.appendingPathComponent("opencode-profile"))
        return requested.merging(profile) { _, new in new }
    }

    func stopServer() async {
        eventTask?.cancel()
        stateTask?.cancel()
        await supervisor.stop()
        client = nil
        for session in sessions { session.isRunning = false; session.finalizeStreaming() }
    }

    func serverLog() async -> [String] {
        await supervisor.recentLog()
    }

    nonisolated func emergencyStop() {
        supervisor.emergencyStop()
    }

    private func subscribeState() {
        stateTask?.cancel()
        stateTask = Task { [weak self] in
            guard let self else { return }
            for await state in await supervisor.stateStream() {
                self.serverState = state
                switch state {
                case .failed(let message):
                    self.serverError = message
                case .running(let port):
                    // Auto-restart changes port/password; rebind client and events.
                    if self.client?.baseURL.port != port, let client = await supervisor.currentClient() {
                        self.client = client
                        self.serverError = nil
                        self.subscribeEvents(client)
                        for session in self.sessions where session.isRunning {
                            session.appendSystemNote("Agent server restarted; session reconnected.")
                        }
                    }
                case .starting, .stopped:
                    break
                }
            }
        }
    }

    private func subscribeEvents(_ client: OpenCodeClient) {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                do {
                    for try await event in client.events() {
                        attempt = 0
                        await self?.handle(event)
                    }
                } catch {
                    if Task.isCancelled { return }
                    attempt += 1
                    if attempt > 5 {
                        self?.serverError = "Event stream lost: \((error as? HarnessError)?.userMessage ?? error.localizedDescription)"
                        return
                    }
                    try? await Task.sleep(nanoseconds: UInt64(min(8.0, pow(2.0, Double(attempt))) * 1_000_000_000))
                }
            }
        }
    }

    // MARK: - Project & sessions

    func chooseProjectDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Project"
        panel.message = "Choose the repository the agent will work in."
        if panel.runModal() == .OK, let url = panel.url {
            projectDirectory = url.path
        }
    }

    @discardableResult
    func newSession() async -> AgentSession? {
        guard !isRestoring else { return nil }
        guard let directory = projectDirectory else {
            serverError = "Add a project first."
            return nil
        }
        if engine == .mari {
            sessionCounter += 1
            serverError = nil
            let session = AgentSession(id: AgentEngine.nativePrefix + UUID().uuidString.lowercased(),
                                       title: "Session \(sessionCounter)", directory: directory)
            sessions.append(session)
            activeSessionID = session.id
            persistSession(session)
            return session
        }
        guard let client, isServerRunning else {
            serverError = "OpenCode is not running yet. Start the agent server, or switch the engine to Mari in Models."
            return nil
        }
        sessionCounter += 1
        do {
            let info = try await client.createSession(.init(
                title: "Session \(sessionCounter)",
                agent: "build",
                directory: directory,
                permissions: Self.sessionPermissions(mode: policy.mode)
            ))
            let session = AgentSession(id: info.id, title: info.title ?? "Session \(sessionCounter)", directory: directory)
            sessions.append(session)
            activeSessionID = info.id
            persistSession(session)
            return session
        } catch {
            serverError = (error as? HarnessError)?.userMessage ?? error.localizedDescription
            return nil
        }
    }

    /// Removes a session from Mari's list, the agent server and the database.
    /// A running session is left alone until it stops.
    func deleteSession(_ session: AgentSession) async {
        guard !session.isRunning else { return }
        if AgentEngine.of(sessionID: session.id) == .openCode, let client {
            try? await client.deleteSession(sessionID: session.id)
        }
        sessions.removeAll { $0.id == session.id }
        nativeAgents[session.id] = nil
        if activeSessionID == session.id { activeSessionID = sessions.first?.id }
        try? await persistence?.deleteAgentSession(id: session.id)
    }

    @discardableResult
    func send(_ text: String, in session: AgentSession, app: AppState) async -> Bool {
        guard !isPreparing, !session.isRunning else { return false }
        isPreparing = true
        defer { isPreparing = false }
        session.errorMessage = nil
        if AgentEngine.of(sessionID: session.id) == .mari {
            return await sendNative(text, in: session, app: app)
        }
        do {
            let configured = try await app.agentConfiguration()
            let apiKey = configured.model.providerID == "venice" ? app.veniceAPIKey : nil
            if sessions.contains(where: \.isRunning),
               effectiveEnvironment(configured.environment) != currentEnvironment || apiKey != currentKey {
                throw HarnessError.transport("Wait for the other agent session to finish before changing model providers.")
            }
            let client = try await connect(veniceAPIKey: apiKey, environment: configured.environment)
            do {
                try await client.selectModel(sessionID: session.id, model: configured.model)
            } catch HarnessError.http(status: 404, message: _) {
                throw AppState.ChatRouteError.localUnavailable("This session was started under a different agent profile, so the agent server no longer has it. Start a new agent session to continue.")
            }
            try await client.setPermissions(sessionID: session.id, permissions: Self.sessionPermissions(mode: policy.mode))
            try await client.setInstruction(sessionID: session.id, key: "mari-workspace", text: AppState.agentInstructions)
            if policy.mode == .observe {
                // Without this a model keeps retrying edits that the read-only rules refuse.
                try await client.setInstruction(sessionID: session.id, key: "mari-mode", text: Self.observeInstructions)
            } else {
                try await client.removeInstruction(sessionID: session.id, key: "mari-mode")
            }
            let reference = app.knowledge.first { $0.id == session.memoryID }
            if let reference {
                try await client.setInstruction(sessionID: session.id, key: "mari-knowledge", text: reference.agentContext)
            } else {
                try await client.removeInstruction(sessionID: session.id, key: "mari-knowledge")
            }
            try await Self.syncSkills(app.skills.enabledSkills, session: session, client: client)
            session.modelID = configured.model.providerID + "/" + configured.model.id
            session.appendUserMessage(text)
            session.isRunning = true
            session.monitor.beginRun(model: app.currentModelName)
            persistSession(session)
            do {
                try await client.prompt(sessionID: session.id, text: text)
            } catch {
                session.isRunning = false
                session.monitor.endRun(failed: true, message: (error as? HarnessError)?.userMessage)
                throw error
            }
            return true
        } catch {
            session.errorMessage = (error as? HarnessError)?.userMessage
                ?? (error as? AppState.ChatRouteError)?.message ?? error.localizedDescription
            return false
        }
    }

    private static let observeInstructions = """
        This session is read-only. You may read and search the project, but you cannot edit or create
        files or run commands, and attempts to do so are refused. Do not retry them. Describe the change
        you would make, with the exact file and text, and tell the user to switch from Observe to Build
        if they want you to make it.
        """

    // MARK: - Mari's own engine

    private func nativeAgent(for session: AgentSession) -> NativeAgent? {
        if let existing = nativeAgents[session.id] { return existing }
        guard let directory = session.directory else { return nil }
        if nativeEventTask == nil {
            let stream = nativeEvents.stream
            nativeEventTask = Task { [weak self] in
                for await event in stream { self?.handle(event) }
            }
        }
        let continuation = nativeEvents.continuation
        let agent = NativeAgent(sessionID: session.id, directory: URL(fileURLWithPath: directory)) { event in
            continuation.yield(event)
        }
        nativeAgents[session.id] = agent
        return agent
    }

    private func nativeConfiguration(for session: AgentSession, app: AppState) async throws -> NativeAgentConfiguration {
        let route = try await app.nativeAgentRoute()
        let readOnly = policy.mode == .observe
        let reference = app.knowledge.first { $0.id == session.memoryID }
        let attachments = (reference.map { [$0.agentContext] } ?? []) + app.skills.enabledSkills.map(\.instructionText)
        let prompt = NativeAgentTools.systemPrompt(
            base: AppState.agentInstructions, directory: session.directory ?? "", readOnly: readOnly,
            attachments: attachments, dialect: route.dialect)
        var sampling = app.generation
        sampling.systemPrompt = ""
        return NativeAgentConfiguration(
            client: route.client, model: route.modelName, dialect: route.dialect, parameters: sampling,
            systemPrompt: prompt, contextLength: route.contextLength, readOnly: readOnly)
    }

    private func sendNative(_ text: String, in session: AgentSession, app: AppState) async -> Bool {
        do {
            guard let agent = nativeAgent(for: session) else {
                throw AppState.ChatRouteError.localUnavailable("This session has no project folder. Start a new session in a project.")
            }
            let configuration = try await nativeConfiguration(for: session, app: app)
            // A session restored from disk starts with its saved transcript; a live one ignores this.
            await agent.seed(session.messages.compactMap { message in
                guard message.role != .system, !message.text.isEmpty else { return nil }
                return ChatMessage(role: message.role == .user ? .user : .assistant, content: message.text)
            })
            session.modelID = (configuration.dialect == .venice ? "venice/" : "local/") + configuration.model
            session.appendUserMessage(text)
            session.isRunning = true
            session.monitor.beginRun(model: app.currentModelName)
            persistSession(session)
            await agent.send(text, configuration: configuration)
            return true
        } catch {
            session.errorMessage = (error as? AppState.ChatRouteError)?.message
                ?? (error as? VeniceError)?.userMessage ?? error.localizedDescription
            return false
        }
    }

    /// Inject enabled skills as named instruction entries; remove entries for skills turned off.
    private static func syncSkills(_ skills: [AgentSkill], session: AgentSession, client: OpenCodeClient) async throws {
        let desired = Set(skills.map(\.instructionKey))
        for key in session.injectedSkillKeys.subtracting(desired) {
            try await client.removeInstruction(sessionID: session.id, key: key)
        }
        for skill in skills {
            try await client.setInstruction(sessionID: session.id, key: skill.instructionKey, text: skill.instructionText)
        }
        session.injectedSkillKeys = desired
    }

    private static func sessionPermissions(mode: ExecutionMode) -> [HarnessPermissionRule] {
        let fallback = HarnessPermissionRule(action: "*", resource: "*", effect: mode == .observe ? "deny" : "ask")
        // Direct tools present ordinary file and shell arguments to the model and the approval UI.
        let unavailableTools = ["execute", "browser"].map {
            HarnessPermissionRule(action: $0, resource: "*", effect: "deny")
        }
        let modeRules = ExecutionPolicy(mode: mode == .observe ? .observe : .build).harnessRuleset()
        return [fallback] + modeRules + unavailableTools
    }

    func interrupt(_ session: AgentSession) async {
        if AgentEngine.of(sessionID: session.id) == .mari {
            await nativeAgents[session.id]?.interrupt()
            pendingPermissions.removeAll { $0.sessionID == session.id }
        } else {
            guard let client else { return }
            try? await client.interrupt(sessionID: session.id)
        }
        session.isRunning = false
        session.finalizeStreaming()
        session.monitor.endRun(failed: false, message: "Interrupted")
        session.appendSystemNote("Interrupted by user.")
    }

    func compact(_ session: AgentSession, app: AppState) async {
        if AgentEngine.of(sessionID: session.id) == .mari {
            guard !session.isRunning, let agent = nativeAgent(for: session) else { return }
            do {
                try await agent.compact(try await nativeConfiguration(for: session, app: app))
                session.appendSystemNote("Earlier context summarized.")
            } catch {
                session.errorMessage = (error as? AppState.ChatRouteError)?.message
                    ?? (error as? VeniceError)?.userMessage ?? error.localizedDescription
            }
            return
        }
        guard let client else { return }
        do {
            try await client.compact(sessionID: session.id)
            session.appendSystemNote("Compaction requested — context will be summarized at the next step boundary.")
        } catch {
            session.errorMessage = (error as? HarnessError)?.userMessage ?? error.localizedDescription
        }
    }

    func refreshDiff(_ session: AgentSession) async {
        if AgentEngine.of(sessionID: session.id) == .mari {
            if let agent = nativeAgents[session.id] { session.diffs = await agent.diffs() }
            return
        }
        guard let client else { return }
        session.diffs = (try? await client.diff(sessionID: session.id)) ?? []
    }

    // MARK: - Permissions

    func reply(to request: HarnessPermissionRequest, decision: PermissionDecision, announce: Bool = true) async {
        if AgentEngine.of(sessionID: request.sessionID) == .mari {
            await nativeAgents[request.sessionID]?.resolvePermission(id: request.id, decision: decision)
            pendingPermissions.removeAll { $0.id == request.id }
        } else {
            guard let client else { return }
            do {
                try await client.replyPermission(sessionID: request.sessionID, requestID: request.id, decision: decision)
                pendingPermissions.removeAll { $0.id == request.id }
            } catch {
                sessions.first { $0.id == request.sessionID }?.errorMessage =
                    (error as? HarnessError)?.userMessage ?? error.localizedDescription
                return
            }
        }
        if announce, let session = sessions.first(where: { $0.id == request.sessionID }) {
            session.appendSystemNote("\(decision == .reject ? "Denied" : "Approved") \(request.action): \(request.resources.joined(separator: ", "))")
            persistSession(session)
        }
    }

    // MARK: - Persistence

    private struct PersistedMessage: Codable {
        let id: String
        let role: String
        let text: String
        var reasoning: String?
    }

    private struct PersistedTool: Codable {
        let id: String
        let input: String
        let state: String
        let output: String?
    }

    private func persistSession(_ session: AgentSession) {
        guard let persistence else { return }
        let snapshot = AgentSessionSnapshot(
            id: session.id, title: session.title, directory: session.directory,
            createdAt: session.createdAt, updatedAt: Date(),
            modelID: session.modelID, costUSD: session.costUSD)
        let encoder = JSONEncoder()
        var payloads: [AgentMessageSnapshot] = []
        for (index, message) in session.messages.enumerated() {
            let role = switch message.role { case .user: "user"; case .assistant: "assistant"; case .system: "system" }
            let payload = (try? encoder.encode(PersistedMessage(id: message.id, role: role, text: message.text, reasoning: message.reasoning.isEmpty ? nil : message.reasoning))) ?? Data()
            payloads.append(AgentMessageSnapshot(
                id: message.id, seq: index, kind: "message",
                payload: String(decoding: payload, as: UTF8.self), createdAt: Date()))
        }
        for (index, tool) in session.tools.enumerated() {
            let state = switch tool.state { case .running: "running"; case .success: "success"; case .failed: "failed" }
            let payload = (try? encoder.encode(PersistedTool(id: tool.id, input: tool.input, state: state, output: tool.output))) ?? Data()
            payloads.append(AgentMessageSnapshot(
                id: tool.id, seq: session.messages.count + index, kind: "tool",
                payload: String(decoding: payload, as: UTF8.self), createdAt: tool.startedAt))
        }
        let previous = saveTask
        saveTask = Task {
            await previous?.value
            try? await persistence.saveAgentSession(snapshot, messages: payloads)
        }
    }

    func restoreSessions() async {
        defer { isRestoring = false }
        guard let persistence, let snapshots = try? await persistence.loadAgentSessions() else { return }
        let decoder = JSONDecoder()
        var restored: [AgentSession] = []
        for snapshot in snapshots {
            let session = AgentSession(id: snapshot.id, title: snapshot.title, directory: snapshot.directory, createdAt: snapshot.createdAt)
            session.costUSD = snapshot.costUSD
            session.modelID = snapshot.modelID
            session.memoryID = try? await persistence.setting(key: "agentMemory/\(session.id)")
            if let payloads = try? await persistence.loadAgentMessages(sessionID: snapshot.id) {
                for payload in payloads {
                    let data = Data(payload.payload.utf8)
                    switch payload.kind {
                    case "message":
                        if let message = try? decoder.decode(PersistedMessage.self, from: data) {
                            let role: AgentSession.Message.Role = switch message.role {
                            case "user": .user
                            case "system": .system
                            default: .assistant
                            }
                            session.messages.append(.init(id: message.id, role: role, text: message.text, isStreaming: false, reasoning: message.reasoning ?? ""))
                        }
                    case "tool":
                        if let tool = try? decoder.decode(PersistedTool.self, from: data) {
                            let state: AgentSession.ToolActivity.State = switch tool.state {
                            case "success": .success
                            case "failed": .failed
                            default: .running
                            }
                            session.tools.append(.init(id: tool.id, input: tool.input, state: state, output: tool.output, startedAt: payload.createdAt))
                        }
                    default:
                        break
                    }
                }
            }
            restored.append(session)
        }
        sessions = restored
        sessionCounter = max(restored.count, restored.compactMap { session in
            session.title.hasPrefix("Session ") ? Int(session.title.dropFirst("Session ".count)) : nil
        }.max() ?? 0)
        let selected = try? await persistence.setting(key: "activeAgentSessionID")
        activeSessionID = restored.first(where: { $0.id == selected })?.id ?? restored.first?.id
    }

    // MARK: - Event routing

    private func handle(_ event: HarnessEvent) {
        guard let sessionID = event.sessionID,
              let session = sessions.first(where: { $0.id == sessionID }) else { return }

        switch event.payload {
        case .textDelta(let messageID, let text):
            session.applyTextDelta(messageID: messageID, delta: text)
            session.monitor.reply(id: messageID, delta: text)
        case .reasoningDelta(let messageID, let text):
            session.applyReasoningDelta(messageID: messageID, delta: text)
            session.monitor.thinking(id: messageID, delta: text)
        case .toolCalled(let toolID, let input):
            let summary = Self.summarizeToolInput(input)
            session.tools.append(AgentSession.ToolActivity(id: toolID, input: summary, state: .running, output: nil, startedAt: Date()))
            session.monitor.toolStarted(id: toolID, title: summary, detail: Self.describe(input))
        case .toolSuccess(let toolID, let content):
            if let index = session.tools.firstIndex(where: { $0.id == toolID }) {
                session.tools[index].state = .success
                session.tools[index].output = Self.summarizeToolInput(content)
            }
            session.monitor.toolFinished(id: toolID, failed: false, output: Self.describe(content))
        case .toolFailed(let toolID, let error):
            if let index = session.tools.firstIndex(where: { $0.id == toolID }) {
                session.tools[index].state = .failed
                session.tools[index].output = error
            }
            session.monitor.toolFinished(id: toolID, failed: true, output: error ?? "Failed")
        case .permissionAsked(let request):
            var sessionPolicy = policy
            let project = session.directory.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
            sessionPolicy.trustedDirectories = project.map { [$0.path] } ?? []
            let paths: [String]
            if let project, ["edit", "write", "patch", "multiedit"].contains(request.action.lowercased()) {
                paths = request.resources.map { resource in
                    guard !resource.isEmpty, !resource.hasPrefix("~"),
                          !resource.split(separator: "/").contains(".."),
                          resource.rangeOfCharacter(from: CharacterSet(charactersIn: "*?[]")) == nil else { return "" }
                    let target = resource.hasPrefix("/") ? URL(fileURLWithPath: resource) : project.appendingPathComponent(resource)
                    let files = FileManager.default
                    if files.fileExists(atPath: target.path) { return target.resolvingSymlinksInPath().path }
                    let parent = target.deletingLastPathComponent()
                    // A missing leaf does not resolve an existing parent symlink in Foundation.
                    guard files.fileExists(atPath: parent.path),
                          (try? files.destinationOfSymbolicLink(atPath: target.path)) == nil else { return "" }
                    return parent.resolvingSymlinksInPath().appendingPathComponent(target.lastPathComponent).path
                }
            } else {
                paths = request.resources
            }
            let decision = sessionPolicy.evaluate(action: request.action, resources: paths)
            switch decision {
            case .allow:
                Task { await self.reply(to: request, decision: .once, announce: false) }
                session.appendSystemNote("Approved \(request.action) automatically in \(policy.mode.displayName) mode: \(request.resources.joined(separator: ", "))")
            case .deny:
                Task { await self.reply(to: request, decision: .reject, announce: false) }
                session.appendSystemNote("Blocked \(request.action) in \(policy.mode.displayName) mode: \(request.resources.joined(separator: ", "))")
            case .ask:
                if !pendingPermissions.contains(where: { $0.id == request.id }) {
                    pendingPermissions.append(request)
                }
                session.monitor.note("Waiting for approval: \(request.action)")
            }
        case .permissionReplied(let requestID):
            pendingPermissions.removeAll { $0.id == requestID }
        case .executionStarted:
            session.isRunning = true
        case .executionSucceeded, .sessionIdle:
            session.isRunning = false
            pendingPermissions.removeAll { $0.sessionID == sessionID }
            session.finalizeStreaming()
            session.monitor.endRun(failed: false, message: nil)
            providerBlocked = false
            persistSession(session)
            Task { await self.refreshDiff(session) }
        case .executionFailed(let error):
            session.isRunning = false
            pendingPermissions.removeAll { $0.sessionID == sessionID }
            session.finalizeStreaming()
            if let error, error.hasPrefix("Model unavailable") {
                // OpenCode's wording for a provider it will not route to. With a signed-in OpenCode
                // account that is the workspace's provider policy, not a missing model.
                providerBlocked = true
                session.errorMessage = usesPrivateProfile
                    ? "OpenCode could not route to this model (\(error)). Check that the model is still loaded, then send again."
                    : "Your OpenCode account only allows its own providers, so it refused this model (\(error)). Allow the provider in your OpenCode workspace, or turn on “Private agent profile” in Models → On this Mac."
            } else {
                session.errorMessage = error ?? "Execution failed."
            }
            session.monitor.endRun(failed: true, message: session.errorMessage)
            persistSession(session)
        case .executionInterrupted:
            session.isRunning = false
            pendingPermissions.removeAll { $0.sessionID == sessionID }
            session.finalizeStreaming()
            session.monitor.endRun(failed: false, message: "Interrupted")
            persistSession(session)
        case .usageUpdated(let cost, let usage):
            if let cost { session.costUSD = cost }
            if let usage {
                // OpenCode reports running totals. One step's share of the input is what the
                // model had in view on that step, which is how full its context is.
                if let previous = session.usage {
                    let step = (usage.input + usage.cacheRead) - (previous.input + previous.cacheRead)
                    if step > 0 { session.monitor.contextTokens = Int(step) }
                }
                session.usage = usage
                session.monitor.lastUsage = (Int(usage.input), Int(usage.output))
            }
        case .sessionCreated, .other:
            break
        }
    }

    /// Full, readable form of a tool's arguments or result for the monitor, capped so a large
    /// file read cannot grow the log without bound.
    private static func describe(_ value: JSONValue) -> String {
        if case .string(let text) = value { return String(text.prefix(4000)) }
        if case .null = value { return "" }
        if let text = contentText(value) { return String(text.prefix(4000)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let text = (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return String(text.prefix(4000))
    }

    /// Tool results arrive as a list of content parts; this is their text, if that is all they hold.
    private static func contentText(_ value: JSONValue) -> String? {
        guard case .array(let items) = value, !items.isEmpty else { return nil }
        let texts = items.compactMap { $0.objectValue?["text"]?.stringValue }
        return texts.count == items.count ? texts.joined(separator: "\n") : nil
    }

    private static func summarizeToolInput(_ value: JSONValue) -> String {
        if let text = contentText(value) {
            return String((text.split(whereSeparator: \.isNewline).first ?? "").prefix(200))
        }
        switch value {
        case .string(let s): return s
        case .object(let obj):
            if let command = obj["command"]?.stringValue { return command }
            if let path = obj["filePath"]?.stringValue ?? obj["path"]?.stringValue { return path }
            if let pattern = obj["pattern"]?.stringValue { return pattern }
            let keys = obj.keys.sorted().prefix(3)
            return keys.map { key in
                let v = obj[key]?.stringValue ?? "…"
                return "\(key): \(v.prefix(60))"
            }.joined(separator: "  ")
        case .array(let items): return "\(items.count) items"
        case .null: return ""
        default: return String(describing: value)
        }
    }
}
