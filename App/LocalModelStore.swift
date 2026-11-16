import SwiftUI
import AppKit
import MariCore

/// Models already on this Mac: what was found, which one is loaded, and how to load it.
@MainActor
@Observable
final class LocalModelStore {
    enum LoadState: Equatable {
        case idle
        case loading(since: Date)
        case ready(LocalModelServer.Endpoint)
        case failed(String)
    }

    var models: [LocalModel] = []
    var runtimes: [LocalModel.Runtime: String] = [:]
    var isScanning = false
    var hasScanned = false
    /// Folders the user added on top of the built-in locations.
    var folders: [String] = []
    var loadOptions = LoadOptions() {
        didSet { if loadOptions != oldValue { saveJSON(loadOptions, key: "localLoadOptions") } }
    }
    /// The model being loaded or already loaded. Only one runs at a time.
    var activeModelID: String?
    var loadState: LoadState = .idle
    /// Models the user has already been told about; the launch notice lists the rest.
    var acknowledgedIDs: Set<String> = []
    var persistence: PersistenceStore?

    private let server = LocalModelServer()
    @ObservationIgnored private var loadTask: Task<LocalModelServer.Endpoint?, Never>?
    @ObservationIgnored private var loadGeneration = UUID()

    // MARK: Derived

    var activeModel: LocalModel? { models.first { $0.id == activeModelID } }

    var endpoint: LocalModelServer.Endpoint? {
        if case .ready(let endpoint) = loadState { return endpoint }
        return nil
    }

    var isLoading: Bool {
        if case .loading = loadState { return true }
        return false
    }

    func state(for model: LocalModel) -> LoadState {
        model.id == activeModelID ? loadState : .idle
    }

    func runtimeInstalled(_ runtime: LocalModel.Runtime) -> Bool { runtimes[runtime] != nil }

    /// Models found since the user last acknowledged the list.
    var unannounced: [LocalModel] { models.filter { !acknowledgedIDs.contains($0.id) } }

    // MARK: Discovery

    func restore() async {
        guard let persistence else { return }
        if let raw = try? await persistence.setting(key: "localModelFolders"),
           let saved = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)) {
            folders = saved
        }
        if let raw = try? await persistence.setting(key: "localLoadOptions"),
           let saved = try? JSONDecoder().decode(LoadOptions.self, from: Data(raw.utf8)) {
            loadOptions = saved
        }
        if let raw = try? await persistence.setting(key: "localAcknowledgedModels"),
           let saved = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)) {
            acknowledgedIDs = Set(saved)
        }
    }

    /// Looks through the known model locations. Reads the disk off the main thread.
    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        let extra = folders.map { URL(fileURLWithPath: $0) }
        let result = await Task.detached(priority: .userInitiated) {
            (LocalModelScanner(extraFolders: extra).scan(), LocalRuntimeLocator().locateAll())
        }.value
        models = result.0
        runtimes = result.1
        isScanning = false
        hasScanned = true
    }

    func acknowledgeAll() {
        acknowledgedIDs.formUnion(models.map(\.id))
        saveJSON(Array(acknowledgedIDs).sorted(), key: "localAcknowledgedModels")
    }

    /// Forget what has been announced, so the launch notice shows again.
    func acknowledgeNone() {
        acknowledgedIDs = []
        saveJSON([String](), key: "localAcknowledgedModels")
    }

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose a folder that holds GGUF files or MLX model folders."
        panel.prompt = "Add folder"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !folders.contains(url.path) {
            folders.append(url.path)
        }
        saveJSON(folders, key: "localModelFolders")
        Task { await scan() }
    }

    func removeFolder(_ path: String) {
        folders.removeAll { $0 == path }
        saveJSON(folders, key: "localModelFolders")
        Task { await scan() }
    }

    // MARK: Loading

    /// Loads `model`, replacing any other. Returns the endpoint once it answers requests.
    /// Asking again for a model that is already loading joins that load instead of
    /// restarting it, so a message sent mid-load simply waits for the same result.
    @discardableResult
    func load(_ model: LocalModel) async -> LocalModelServer.Endpoint? {
        if model.id == activeModelID {
            if let endpoint { return endpoint }
            if let loadTask { return await loadTask.value }
        }
        let generation = UUID()
        loadGeneration = generation
        activeModelID = model.id
        loadState = .loading(since: Date())

        let options = loadOptions
        let executable = runtimes[model.runtime]
        let task = Task { [server] () -> LocalModelServer.Endpoint? in
            let result: Result<LocalModelServer.Endpoint, LocalModelError>
            do {
                result = .success(try await server.load(model, options: options, executable: executable))
            } catch {
                result = .failure((error as? LocalModelError) ?? .server(error.localizedDescription))
            }
            // A newer load or an unload owns the state now; this result is stale.
            guard self.loadGeneration == generation else { return nil }
            self.loadTask = nil
            switch result {
            case .success(let endpoint):
                self.loadState = .ready(endpoint)
                return endpoint
            case .failure(.cancelled):
                self.loadState = .idle
                self.activeModelID = nil
                return nil
            case .failure(let failure):
                self.loadState = .failed(failure.userMessage)
                return nil
            }
        }
        loadTask = task
        return await task.value
    }

    func unload() async {
        loadGeneration = UUID()
        loadTask = nil
        activeModelID = nil
        loadState = .idle
        await server.unload()
    }

    /// Picks up a server that quit on its own (crash, out of memory) after loading.
    func refreshState() async {
        guard case .ready = loadState else { return }
        if case .failed(_, let message) = await server.state {
            loadState = .failed(message)
        }
    }

    nonisolated func emergencyStop() {
        server.emergencyStop()
    }

    // MARK: Persistence

    private func saveJSON<T: Encodable>(_ value: T, key: String) {
        guard let persistence, let data = try? JSONEncoder().encode(value),
              let text = String(data: data, encoding: .utf8) else { return }
        Task { try? await persistence.setSetting(key: key, value: text) }
    }
}
