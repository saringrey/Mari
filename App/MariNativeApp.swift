import SwiftUI
import MariCore

@main
struct MariNativeApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("Mari Native") {
            RootView()
                .environment(appState)
                .frame(minWidth: 900, minHeight: 560)
                .preferredColorScheme(.dark)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    appState.terminal.shutdown()
                    appState.harness.emergencyStop()
                    appState.mcp.emergencyStop()
                    appState.local.emergencyStop()
                    appState.library.emergencyStop()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(appState.workspaceMode == .agent ? "New Agent Session" : "New Chat") {
                    if appState.workspaceMode == .agent {
                        Task { await appState.harness.newSession() }
                    } else {
                        appState.newSession()
                    }
                }
                .keyboardShortcut("n", modifiers: [.command])
                Button("Import Chat…") {
                    appState.workspaceMode = .chat
                    appState.importSession()
                }
            }
            CommandGroup(after: .sidebar) {
                Button("Toggle Terminal") {
                    appState.terminal.toggle(projectDirectory: appState.harness.projectDirectory)
                }
                .keyboardShortcut("j", modifiers: [.command])
            }
        }

        Settings {
            SettingsView()
                .environment(appState)
                .frame(width: 860, height: 640)
                .preferredColorScheme(.dark)
        }
    }
}

/// Where Mari keeps its database and agent profile.
enum AppPaths {
    /// `Application Support/MariNative`, or the folder named by `MARI_DATA_DIR` in a debug build,
    /// so a test run cannot touch real sessions and settings.
    static let dataDirectory: URL? = {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["MARI_DATA_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MariNative")
    }()

    static var isOverridden: Bool {
        #if DEBUG
        return !(ProcessInfo.processInfo.environment["MARI_DATA_DIR"] ?? "").isEmpty
        #else
        return false
        #endif
    }
}

@MainActor
@Observable
final class AppState {
    var keychain = KeychainStore()
    var veniceAPIKey: String?
    var models: [ModelInfo] = []
    var selectedModelID: String? {
        didSet {
            if let id = selectedModelID {
                harness.selectedModelID = id
                saveSetting("selectedModelID", id)
            }
        }
    }
    var modelLoadError: String?
    var isLoadingModels = false
    var sessions: [ChatSession] = []
    var activeSessionID: UUID? {
        didSet {
            if !isRestoringChat, activeSessionID != oldValue {
                saveSetting("activeChatSessionID", activeSessionID?.uuidString)
            }
        }
    }
    private(set) var isRestoringChat = true
    @ObservationIgnored private var chatSaveTask: Task<Void, Never>?
    let harness = HarnessStore()
    let terminal = TerminalStore()
    let files = FileBrowserStore()
    let editor = FileEditorStore()
    let orchestration: OrchestrationStore
    let mcp: MCPStore
    let local = LocalModelStore()
    let library = ModelLibraryStore()
    let skills = SkillStore()
    let persistence: PersistenceStore?
    /// Set when chat should answer from a model on this Mac instead of Venice.
    var selectedLocalModelID: String? {
        didSet { saveSetting("selectedLocalModelID", selectedLocalModelID) }
    }
    /// Sampling settings applied to every chat reply.
    var generation = GenerationParameters() {
        didSet {
            guard generation != oldValue, let data = try? JSONEncoder().encode(generation) else { return }
            saveSetting("generationParameters", String(data: data, encoding: .utf8))
        }
    }
    var showSettings = false
    private(set) var knowledge: [ConversationKnowledge] = []
    private(set) var knowledgeError: String?
    var settingsPane: SettingsPane = .general

    /// Settings are grouped, so the rail reads as a few short lists instead of one long one.
    enum SettingsCategory: String, CaseIterable, Identifiable {
        case account = "Account"
        case workspace = "Workspace"
        case intelligence = "Intelligence"
        case system = "System"

        var id: String { rawValue }

        var panes: [SettingsPane] { SettingsPane.allCases.filter { $0.category == self } }
    }

    enum SettingsPane: String, CaseIterable, Identifiable {
        case account = "Account"
        case general = "General"
        case appearance = "Appearance"
        case chat = "Chat"
        case agent = "Agent"
        case skills = "Skills"
        case marketplaces = "Marketplaces"
        case knowledge = "Knowledge"
        case mcp = "MCP Servers"
        case usage = "Usage"
        case privacy = "Privacy"
        case diagnostics = "Diagnostics"
        case about = "About"

        var id: String { rawValue }

        var category: SettingsCategory {
            switch self {
            case .account: return .account
            case .general, .appearance, .chat, .agent: return .workspace
            case .skills, .marketplaces, .knowledge, .mcp, .usage: return .intelligence
            case .privacy, .diagnostics, .about: return .system
            }
        }

        var icon: String {
            switch self {
            case .account: return "person.crop.circle"
            case .general: return "gearshape.2"
            case .appearance: return "paintpalette"
            case .chat: return "bubble.left.and.bubble.right"
            case .agent: return "cpu"
            case .skills: return "square.stack.3d.up"
            case .marketplaces: return "storefront"
            case .knowledge: return "books.vertical"
            case .mcp: return "puzzlepiece.extension"
            case .usage: return "chart.bar.xaxis"
            case .privacy: return "hand.raised"
            case .diagnostics: return "stethoscope"
            case .about: return "info.circle"
            }
        }
    }

    /// Whether new chats are written to the database. Off means this launch keeps them in memory only.
    var savesChatHistory: Bool {
        get { UserDefaults.standard.object(forKey: "savesChatHistory") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "savesChatHistory") }
    }

    /// The Models page: everything about finding, choosing and shaping a model.
    var showModels = false
    var modelsTab: ModelsTab = .local

    enum ModelsTab: String, CaseIterable, Identifiable {
        case local = "On this Mac"
        case venice = "Venice"
        case catalog = "Catalog"
        case parameters = "Parameters"
        case prompt = "System prompt"
        case unrestrict = "Unrestrict"
        var id: String { rawValue }
    }

    func openModels(_ tab: ModelsTab? = nil) {
        if let tab { modelsTab = tab }
        showSettings = false
        showModels = true
    }

    /// A model the user picked recently, newest first. `key` is "local:<id>" or "venice:<id>".
    private(set) var recentModelKeys: [String] = []
    private(set) var recentProjects: [String] = []

    private func noteRecentModel(_ key: String) {
        recentModelKeys = Array(([key] + recentModelKeys.filter { $0 != key }).prefix(6))
        saveJSONSetting("recentModels", recentModelKeys)
    }

    func noteRecentProject(_ path: String) {
        recentProjects = Array(([path] + recentProjects.filter { $0 != path }).prefix(8))
        saveJSONSetting("recentProjects", recentProjects)
    }

    func forgetProject(_ path: String) {
        recentProjects.removeAll { $0 == path }
        saveJSONSetting("recentProjects", recentProjects)
        if harness.projectDirectory == path { harness.projectDirectory = recentProjects.first }
    }

    private func saveJSONSetting<T: Encodable>(_ key: String, _ value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        saveSetting(key, String(decoding: data, as: UTF8.self))
    }

    var currentModelName: String {
        selectedLocalModel?.name ?? selectedVeniceModel?.displayName ?? selectedModelID ?? "Choose a model"
    }
    var workspaceMode: WorkspaceMode = .agent {
        didSet { saveSetting("workspaceMode", workspaceMode.rawValue) }
    }

    enum WorkspaceMode: String, CaseIterable {
        case agent = "Agent"
        case chat = "Chat"
    }

    var veniceClient: VeniceClient {
        VeniceClient(configuration: .init(apiKey: veniceAPIKey))
    }

    var activeSession: ChatSession? {
        sessions.first { $0.id == activeSessionID }
    }

    // MARK: Model selection

    var selectedLocalModel: LocalModel? {
        local.models.first { $0.id == selectedLocalModelID }
    }

    var selectedVeniceModel: ModelInfo? {
        models.first { $0.id == selectedModelID }
    }

    /// The server chat requests are shaped for, so the editor can dim settings it ignores.
    var chatDialect: ParameterDialect {
        selectedLocalModel.map { ParameterDialect(runtime: $0.runtime) } ?? .venice
    }

    func selectVeniceModel(_ id: String) {
        guard !harness.hasActiveWork else { return }
        selectedModelID = id
        selectedLocalModelID = nil
        noteRecentModel("venice:" + id)
    }

    /// Makes `model` the chat model and starts loading it.
    func selectLocalModel(_ model: LocalModel) {
        guard !harness.hasActiveWork else { return }
        selectedLocalModelID = model.id
        noteRecentModel("local:" + model.id)
        local.acknowledgeAll()
        Task { await local.load(model) }
    }

    func openSettings(_ pane: SettingsPane) {
        settingsPane = pane
        showModels = false
        showSettings = true
    }

    static let agentInstructions = """
        You are Mari’s coding agent. Work in the directory attached to this session. Use available tools
        to inspect the project, make the requested changes, and run a relevant check. Call tools using
        their structured interface. Printing a command or a JSON example cannot perform an action.
        Respect permissions and report what the tools actually did and verified. Use earlier turns
        to resolve references and corrections. If a tool or prerequisite is missing, explain the
        actual blocker without inventing controls, permissions, or results.

        Do not narrate your work step by step. Skip progress commentary such as “Now I’ll read the
        file” or “Next, I’ll run the tests” and do not restate each tool call. Keep interim text to a
        few words at most — the app already shows that you are working — and put the substance in the
        final reply: what changed, what you verified, and anything that needs the user’s attention.
        """

    private static let chatInstructions = """
        In Mari, Chat answers questions. Agent mode can inspect and modify files and run commands,
        with Mari's built-in agent or with OpenCode. To set it up, choose Agent in the workspace switcher, add a project with the +
        beside Projects in the left sidebar, and start a session with the + beside Agent Sessions.
        Choose a model from the selector at the top of the window, or open Models for everything
        about models. Choose the execution mode in the agent composer. Use Build for editing and
        command approvals. There is no Add Program or Add Test Case screen. When explaining Mari, give
        only controls and capabilities you know exist and acknowledge corrections from the user.
        """

    var chatGeneration: GenerationParameters {
        var parameters = generation
        let custom = parameters.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        parameters.systemPrompt = (custom.isEmpty ? GenerationParameters.defaultSystemPrompt : custom)
            + "\n\n" + Self.chatInstructions
        return parameters
    }

    func agentConfiguration() async throws -> (model: HarnessModelRef, environment: [String: String]) {
        if let model = selectedLocalModel {
            let route = try await chatRoute()
            guard let endpoint = local.endpoint, endpoint.modelID == model.id, endpoint.servedModelName == route.modelName else {
                throw ChatRouteError.localUnavailable("The selected local model changed before the agent could connect.")
            }
            let environment = try HarnessLocalProvider.environment(for: endpoint, name: model.name,
                contextLength: agentContextLength(for: model), outputLimit: harness.localReplyLimit,
                instructions: Self.agentInstructions)
            return (HarnessLocalProvider.model, environment)
        }
        guard let model = selectedVeniceModel else {
            throw ChatRouteError.noModel
        }
        guard model.supportsTools else {
            throw ChatRouteError.localUnavailable("Choose a Venice model with tools or a compatible local model in the composer.")
        }
        guard veniceAPIKey != nil else {
            throw ChatRouteError.localUnavailable("Add a Venice API key in Settings or choose a local model in the composer.")
        }
        return (HarnessModelRef(id: model.id, providerID: "venice"), [:])
    }

    /// Where Mari's own agent sends its requests: the same endpoints Chat uses.
    struct AgentRoute {
        var client: VeniceClient
        var modelName: String
        var dialect: ParameterDialect
        var contextLength: Int
    }

    func nativeAgentRoute() async throws -> AgentRoute {
        if let model = selectedLocalModel {
            let route = try await chatRoute()
            return AgentRoute(client: route.client, modelName: route.modelName, dialect: route.dialect,
                              contextLength: agentContextLength(for: model))
        }
        guard let model = selectedVeniceModel else { throw ChatRouteError.noModel }
        guard model.supportsTools else {
            throw ChatRouteError.localUnavailable("\(model.displayName) cannot use tools. Choose a Venice model that can, or a model on this Mac.")
        }
        guard veniceAPIKey != nil else {
            throw ChatRouteError.localUnavailable("Add a Venice API key in Models → Venice, or choose a model on this Mac.")
        }
        return AgentRoute(client: VeniceClient(configuration: .init(apiKey: veniceAPIKey, requestTimeout: 600)),
                          modelName: model.id, dialect: .venice,
                          contextLength: model.contextTokens > 0 ? model.contextTokens : LocalModelServer.defaultContextLength)
    }

    func agentContextLength(for model: LocalModel) -> Int {
        if model.runtime != .mlx { return local.loadOptions.contextLength ?? LocalModelServer.defaultContextLength }
        let config = model.path.flatMap {
            try? Data(contentsOf: URL(fileURLWithPath: $0).appendingPathComponent("config.json"))
        }
        let metadata = config.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?.objectValue
        return metadata?["max_position_embeddings"]?.intValue
            ?? metadata?["text_config"]?.objectValue?["max_position_embeddings"]?.intValue
            ?? 32768
    }

    func saveKnowledge(from session: ChatSession) async {
        let transcript = session.messages.filter { !$0.isStreaming && !$0.text.isEmpty && $0.text != "— interrupted —" }
            .map { "\($0.role.rawValue): \($0.text)" }.joined(separator: "\n\n")
        await saveKnowledge(.init(id: "chat/\(session.id)", title: session.title, transcript: transcript))
    }

    func saveKnowledge(from session: AgentSession) async {
        let transcript = session.messages.filter { !$0.isStreaming && $0.role != .system && !$0.text.isEmpty }
            .map { "\($0.role == .user ? "user" : "assistant"): \($0.text)" }.joined(separator: "\n\n")
        await saveKnowledge(.init(id: "agent/\(session.id)", title: session.title, transcript: transcript))
    }

    private func saveKnowledge(_ entry: ConversationKnowledge) async {
        guard let persistence, !entry.transcript.isEmpty else { return }
        do {
            try await persistence.saveKnowledge(entry)
            knowledge = try await persistence.loadKnowledge()
            knowledgeError = nil
        } catch {
            knowledgeError = "Could not save the conversation."
        }
    }

    func deleteKnowledge(_ entry: ConversationKnowledge) async {
        guard let persistence else { return }
        do {
            try await persistence.deleteKnowledge(id: entry.id)
            knowledge = try await persistence.loadKnowledge()
            knowledgeError = nil
        } catch {
            knowledgeError = "Could not remove the saved conversation."
        }
    }

    func deleteAllKnowledge() {
        let persistence = self.persistence
        let ids = knowledge.map(\.id)
        Task { for id in ids { try? await persistence?.deleteKnowledge(id: id) } }
        knowledge = []
        knowledgeError = nil
    }

    func clearRecentProjects() {
        recentProjects = []
        saveJSONSetting("recentProjects", recentProjects)
    }

    func attachKnowledge(_ entry: ConversationKnowledge?, to session: AgentSession) {
        session.memoryID = entry?.id
        saveSetting("agentMemory/\(session.id)", entry?.id)
    }

    /// Where a chat message goes and how its settings are spelled.
    struct ChatRoute {
        var client: VeniceClient
        var modelName: String
        var dialect: ParameterDialect
    }

    enum ChatRouteError: Error {
        case noModel
        case localUnavailable(String)

        var message: String {
            switch self {
            case .noModel: return "No model selected. Pick one under Model, or discover Venice models in Settings."
            case .localUnavailable(let detail): return detail
            }
        }
    }

    /// Resolves the chat destination, loading the selected local model first if needed.
    func chatRoute() async throws -> ChatRoute {
        if let model = selectedLocalModel {
            guard let endpoint = await local.load(model) else {
                if case .failed(let message) = local.loadState {
                    throw ChatRouteError.localUnavailable("\(model.name) did not load. \(message)")
                }
                throw ChatRouteError.localUnavailable("\(model.name) is not loaded.")
            }
            let client = VeniceClient(configuration: .init(baseURL: endpoint.baseURL, apiKey: nil, requestTimeout: 600))
            return ChatRoute(client: client, modelName: endpoint.servedModelName, dialect: ParameterDialect(runtime: endpoint.runtime))
        }
        guard let modelID = selectedModelID else { throw ChatRouteError.noModel }
        return ChatRoute(client: veniceClient, modelName: modelID, dialect: .venice)
    }

    init() {
        if !AppPaths.isOverridden {
            LegacyMigration.run(newDirectoryName: "MariNative", newDatabaseName: "mari.sqlite", keychain: KeychainStore())
        }
        if let directory = AppPaths.dataDirectory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        persistence = AppPaths.dataDirectory.flatMap { try? PersistenceStore(url: $0.appendingPathComponent("mari.sqlite")) }
        orchestration = OrchestrationStore(persistence: persistence)
        mcp = MCPStore(keychain: KeychainStore())
        veniceAPIKey = try? keychain.get(account: "venice-api-key")
        harness.persistence = persistence
        local.persistence = persistence
        skills.persistence = persistence
        library.local = local
        let session = ChatSession()
        sessions = [session]
        activeSessionID = session.id
        attachPersistence(to: session)
        harness.keyProvider = { [weak self] in self?.veniceAPIKey }
        harness.onProjectDirectoryChange = { [weak self] path in
            self?.saveSetting("projectDirectory", path)
            if let path { self?.noteRecentProject(path) }
        }
        Task { await restore() }
        #if DEBUG
        debugDriver = DebugDriver.startIfRequested(appState: self)
        #endif
    }

    #if DEBUG
    @ObservationIgnored private var debugDriver: DebugDriver?
    #endif

    func newSession() {
        guard !isRestoringChat else { return }
        let session = ChatSession()
        sessions.append(session)
        activeSessionID = session.id
        attachPersistence(to: session)
        persistChatSession(session)
    }

    /// Removes a chat from the list and the database. A fresh empty chat is left open
    /// so there is always something to type into.
    func deleteSession(_ session: ChatSession) {
        guard !session.isStreaming else { return }
        session.onUpdate = nil
        let persistence = self.persistence
        Task { try? await persistence?.deleteChatSession(id: session.id) }
        sessions.removeAll { $0.id == session.id }
        if activeSessionID == session.id || activeSessionID == nil {
            activeSessionID = sessions.first?.id
        }
        if sessions.isEmpty { openFreshChat() }
    }

    /// Removes every chat. Used by the privacy controls.
    func deleteAllChats() {
        let persistence = self.persistence
        let ids = sessions.map(\.id)
        Task { for id in ids { try? await persistence?.deleteChatSession(id: id) } }
        for session in sessions { session.onUpdate = nil }
        sessions.removeAll()
        openFreshChat()
    }

    private func openFreshChat() {
        let session = ChatSession()
        sessions = [session]
        activeSessionID = session.id
        attachPersistence(to: session)
    }

    // MARK: Persistence

    private func attachPersistence(to session: ChatSession) {
        session.onUpdate = { [weak self, weak session] in
            guard let self, let session else { return }
            self.persistChatSession(session)
        }
    }

    private func persistChatSession(_ session: ChatSession) {
        guard let persistence, savesChatHistory else { return }
        let snapshot = ChatSessionSnapshot(
            id: session.id, title: session.title,
            createdAt: session.createdAt, updatedAt: Date(),
            modelID: selectedModelID,
            promptTokens: session.totalUsage.promptTokens,
            completionTokens: session.totalUsage.completionTokens,
            costUSD: session.totalCostUSD)
        let messages = session.messages.map {
            ChatMessageSnapshot(id: $0.id, role: $0.role.rawValue, text: $0.text, createdAt: $0.createdAt)
        }
        // Save in enqueue order so a late snapshot cannot overwrite a completed reply.
        let previousSave = chatSaveTask
        chatSaveTask = Task {
            await previousSave?.value
            try? await persistence.saveChatSession(snapshot, messages: messages)
        }
    }

    private func saveSetting(_ key: String, _ value: String?) {
        guard let persistence else { return }
        Task {
            if let value {
                try? await persistence.setSetting(key: key, value: value)
            } else {
                try? await persistence.deleteSetting(key: key)
            }
        }
    }

    private func restore() async {
        guard let persistence else {
            isRestoringChat = false
            await local.scan()
            return
        }
        knowledge = (try? await persistence.loadKnowledge()) ?? []
        await skills.restore()
        if let mode = try? await persistence.setting(key: "workspaceMode"),
           let mode = WorkspaceMode(rawValue: mode) {
            workspaceMode = mode
        }
        if let model = try? await persistence.setting(key: "selectedModelID") {
            selectedModelID = model
        }
        if let raw = try? await persistence.setting(key: "recentModels"),
           let saved = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)) {
            recentModelKeys = saved
        }
        if let raw = try? await persistence.setting(key: "recentProjects"),
           let saved = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)) {
            recentProjects = saved.filter { FileManager.default.fileExists(atPath: $0) }
        }
        if let dir = try? await persistence.setting(key: "projectDirectory"),
           FileManager.default.fileExists(atPath: dir) {
            harness.projectDirectory = dir
        }
        if let snapshots = try? await persistence.loadChatSessions(), !snapshots.isEmpty {
            var restored: [ChatSession] = []
            for snapshot in snapshots {
                let session = ChatSession(id: snapshot.id, title: snapshot.title, createdAt: snapshot.createdAt)
                session.totalUsage = TokenUsage(promptTokens: snapshot.promptTokens, completionTokens: snapshot.completionTokens)
                session.totalCostUSD = snapshot.costUSD
                if let messages = try? await persistence.loadChatMessages(sessionID: snapshot.id) {
                    session.messages = messages.compactMap { message -> ChatSession.DisplayMessage? in
                        guard let role = ChatMessage.Role(rawValue: message.role) else { return nil }
                        return ChatSession.DisplayMessage(id: message.id, role: role, text: message.text, createdAt: message.createdAt)
                    }
                }
                attachPersistence(to: session)
                restored.append(session)
            }
            sessions = restored
            let savedID = (try? await persistence.setting(key: "activeChatSessionID")).flatMap(UUID.init(uuidString:))
            activeSessionID = restored.first { $0.id == savedID }?.id ?? restored.first?.id
        }
        if let raw = try? await persistence.setting(key: "generationParameters"),
           let saved = try? JSONDecoder().decode(GenerationParameters.self, from: Data(raw.utf8)) {
            generation = saved
        }
        let savedLocalID = try? await persistence.setting(key: "selectedLocalModelID")
        await local.restore()
        // Find installed models at launch. A remembered local choice is restored but not
        // loaded until it is used: loading can take many gigabytes of memory.
        await local.scan()
        if let savedLocalID, local.models.contains(where: { $0.id == savedLocalID }) {
            selectedLocalModelID = savedLocalID
        }
        isRestoringChat = false
        await harness.restoreSessions()
    }

    func exportActiveSession() {
        guard let session = activeSession, let persistence else { return }
        Task {
            await chatSaveTask?.value
            guard let data = try? await persistence.exportChatSession(id: session.id) else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(session.title.prefix(40)).venice-chat.json"
            panel.allowedContentTypes = [.json]
            panel.message = "Export this chat session as JSON."
            if panel.runModal() == .OK, let url = panel.url {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func importSession() {
        guard let persistence, !isRestoringChat else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Import a Mari chat export."
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        Task {
            do {
                let newID = try await persistence.importChatSession(data)
                if let snapshots = try? await persistence.loadChatSessions(),
                   let snapshot = snapshots.first(where: { $0.id == newID }) {
                    let session = ChatSession(id: snapshot.id, title: snapshot.title, createdAt: snapshot.createdAt)
                    if let messages = try? await persistence.loadChatMessages(sessionID: newID) {
                        session.messages = messages.compactMap { message -> ChatSession.DisplayMessage? in
                            guard let role = ChatMessage.Role(rawValue: message.role) else { return nil }
                            return ChatSession.DisplayMessage(id: message.id, role: role, text: message.text, createdAt: message.createdAt)
                        }
                    }
                    attachPersistence(to: session)
                    sessions.insert(session, at: 0)
                    activeSessionID = session.id
                }
            } catch {
                modelLoadError = "Import failed: \(error.localizedDescription)"
            }
        }
    }

    func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try keychain.delete(account: "venice-api-key")
                veniceAPIKey = nil
            } else {
                try keychain.set(trimmed, account: "venice-api-key")
                veniceAPIKey = trimmed
            }
        } catch {
            modelLoadError = "Keychain error: \(error)"
        }
    }

    func loadModels() async {
        isLoadingModels = true
        modelLoadError = nil
        defer { isLoadingModels = false }
        do {
            let fetched = try await veniceClient.listModels(type: "text")
            models = fetched.sorted { $0.displayName < $1.displayName }
            if selectedModelID == nil {
                selectedModelID = models.first { $0.optimizedForCode }?.id ?? models.first?.id
            }
        } catch let error as VeniceError {
            modelLoadError = error.userMessage
        } catch {
            modelLoadError = error.localizedDescription
        }
    }
}

@MainActor
@Observable
final class ChatSession: Identifiable {
    let id: UUID
    let createdAt: Date
    var title: String
    var messages: [DisplayMessage] = []
    var isStreaming = false
    var totalUsage = TokenUsage()
    var totalCostUSD: Double = 0
    var errorMessage: String?
    var onUpdate: (@MainActor () -> Void)?
    /// Live record of what the model is doing, for the monitor pane. Not saved.
    let monitor = ModelMonitorLog()
    private var streamTask: Task<Void, Never>?

    init(id: UUID = UUID(), title: String = "Untitled session", createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
    }

    struct DisplayMessage: Identifiable, Equatable {
        let id: UUID
        let createdAt: Date
        var role: ChatMessage.Role
        var text: String
        var isStreaming = false
        var toolCalls: [ToolCall] = []

        init(id: UUID = UUID(), role: ChatMessage.Role, text: String, createdAt: Date = Date(),
             isStreaming: Bool = false, toolCalls: [ToolCall] = []) {
            self.id = id
            self.createdAt = createdAt
            self.role = role
            self.text = text
            self.isStreaming = isStreaming
            self.toolCalls = toolCalls
        }
    }

    func send(text: String, route: AppState.ChatRoute, parameters: GenerationParameters) {
        let modelID = route.modelName
        let client = route.client
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }
        errorMessage = nil
        messages.append(DisplayMessage(role: .user, text: trimmed))
        let assistant = DisplayMessage(role: .assistant, text: "", isStreaming: true)
        messages.append(assistant)
        let assistantID = assistant.id
        isStreaming = true
        if title == "Untitled session" {
            title = String(trimmed.prefix(48))
        }

        var history: [ChatMessage] = []
        for message in messages.dropLast() {
            // Failed turns have no assistant text. Keep both user messages and send them
            // together so templates that require alternating roles can still read the thread.
            if message.role == .assistant && (message.text.isEmpty || message.text == Self.interruptedReply) {
                continue
            }
            if message.role == .user, let previous = history.last, previous.role == .user {
                history[history.count - 1].content = (previous.content ?? "") + "\n\n" + message.text
            } else {
                history.append(ChatMessage(role: message.role, content: message.text))
            }
        }
        var request = ChatRequest(
            model: modelID,
            messages: history,
            stream: true,
            veniceParameters: route.dialect == .venice ? VeniceParameters(includeVeniceSystemPrompt: false) : nil
        )
        parameters.apply(to: &request, dialect: route.dialect)
        onUpdate?()
        monitor.beginRun(model: modelID)

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await event in client.streamChat(request, localDialect: route.dialect) {
                    try Task.checkCancellation()
                    switch event {
                    case .delta(let delta):
                        self.appendToMessage(assistantID, delta: delta)
                        self.monitor.reply(id: assistantID.uuidString, delta: delta)
                    case .reasoningDelta(let delta):
                        self.monitor.thinking(id: assistantID.uuidString, delta: delta)
                    case .usage(let usage):
                        self.totalUsage = usage
                        self.monitor.lastUsage = (usage.promptTokens, usage.completionTokens)
                    case .cost(let cost):
                        self.totalCostUSD += cost.usd
                    case .finished:
                        break
                    case .toolCallDelta:
                        break // chat slice is text-only; tool loop lands with the harness
                    }
                }
                self.finishMessage(assistantID)
            } catch is CancellationError {
                self.finishMessage(assistantID, cancelled: true)
            } catch let error as VeniceError {
                if !Task.isCancelled {
                    if case .contextOverflow = error {
                        self.errorMessage = "This model’s context window is too small for the full chat. Choose a model with a larger context window to continue."
                    } else {
                        self.errorMessage = error.userMessage
                    }
                }
                self.finishMessage(assistantID, cancelled: true)
            } catch {
                if !Task.isCancelled { self.errorMessage = error.localizedDescription }
                self.finishMessage(assistantID, cancelled: true)
            }
        }
    }

    /// Drops the last exchange and asks again, so a settings change can be compared on the same prompt.
    func retryLast(route: AppState.ChatRoute, parameters: GenerationParameters) {
        guard !isStreaming, let index = messages.lastIndex(where: { $0.role == .user }) else { return }
        let text = messages[index].text
        messages.removeSubrange(index...)
        monitor.note("Retrying with the current settings")
        send(text: text, route: route, parameters: parameters)
    }

    func cancel() {
        guard let reply = messages.last, reply.isStreaming else { return }
        streamTask?.cancel()
        finishMessage(reply.id, cancelled: true)
    }

    private func appendToMessage(_ id: UUID, delta: String) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text += delta
    }

    private static let interruptedReply = "— interrupted —"

    private func finishMessage(_ id: UUID, cancelled: Bool = false) {
        guard let index = messages.firstIndex(where: { $0.id == id && $0.isStreaming }) else { return }
        messages[index].isStreaming = false
        if cancelled && messages[index].text.isEmpty {
            messages[index].text = Self.interruptedReply
        }
        isStreaming = false
        streamTask = nil
        monitor.endRun(failed: cancelled && errorMessage != nil, message: errorMessage)
        onUpdate?()
    }
}
