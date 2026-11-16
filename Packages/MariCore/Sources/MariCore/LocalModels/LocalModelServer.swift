import Foundation
import Darwin
import Synchronization

public enum LocalModelError: Error, Sendable, Equatable {
    case runtimeMissing(LocalModel.Runtime)
    case spawnFailed(String)
    case exitedDuringLoad(String)
    case timedOut(seconds: Int)
    case cancelled
    case server(String)

    public var userMessage: String {
        switch self {
        case .runtimeMissing(let runtime):
            return "\(runtime.displayName) is not installed. Install it with: \(runtime.installHint)"
        case .spawnFailed(let detail):
            return "The model server could not start. \(detail)"
        case .exitedDuringLoad(let detail):
            return detail.isEmpty ? "The model server quit while loading." : "The model server quit while loading. \(detail)"
        case .timedOut(let seconds):
            return "The model was not ready after \(seconds / 60) minutes. It may be too large for this Mac's memory."
        case .cancelled:
            return "Loading was cancelled."
        case .server(let detail):
            return detail
        }
    }
}

/// Runs one local model at a time behind an OpenAI-compatible endpoint on 127.0.0.1.
///
/// GGUF files are served by `llama-server`, MLX folders by `mlx_lm.server`, and Ollama
/// models by the Ollama daemon (started here only if it is not already running).
/// Every process this actor starts is stopped on `unload()` and on app quit.
public actor LocalModelServer {
    public struct Endpoint: Sendable, Equatable {
        public var modelID: String
        public var runtime: LocalModel.Runtime
        /// OpenAI-compatible root, e.g. `http://127.0.0.1:51234/v1`.
        public var baseURL: URL
        /// Value to send in the request's `model` field.
        public var servedModelName: String
        public var port: Int
    }

    public enum State: Sendable, Equatable {
        case idle
        case loading(modelID: String)
        case ready(Endpoint)
        case failed(modelID: String, message: String)
    }

    public private(set) var state: State = .idle

    private var process: Process?
    private var ownsOllamaDaemon = false
    private var loadedOllamaName: String?
    private var loadToken = UUID()
    private var logLines: [String] = []
    private let maxLogLines = 60
    private let ownedPIDs = Mutex<[pid_t]>([])
    private let session: URLSession
    private let loadTimeout: TimeInterval

    static let ollamaRoot = URL(string: "http://127.0.0.1:11434")!

    public init(loadTimeout: TimeInterval = 600) {
        self.loadTimeout = loadTimeout
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        session = URLSession(configuration: configuration)
    }

    /// Context given to llama.cpp when the user has not chosen one. Left to itself, llama-server
    /// reserves the model's whole training context (262,144 tokens for recent Qwen), split over
    /// four request slots: about 12 GB for a 5 GB model, with each slot too small for an agent prompt.
    public static let defaultContextLength = 32768

    // MARK: - Launch arguments (pure, unit-tested)

    /// Command-line arguments for the runtime that serves `model` on `port`.
    public static func launchArguments(for model: LocalModel, options: LoadOptions, port: Int) -> [String] {
        switch model.runtime {
        case .llamaCpp:
            // One slot: Mari sends one request at a time, and slots divide the context between them.
            var arguments = ["-m", model.path ?? "", "--host", "127.0.0.1", "--port", String(port), "--jinja",
                             "-c", String(options.contextLength ?? defaultContextLength), "--parallel", "1"]
            if let layers = options.gpuLayers { arguments += ["-ngl", String(layers)] }
            if let projector = model.projectorPath { arguments += ["--mmproj", projector] }
            return arguments
        case .mlx:
            return ["--model", model.path ?? "", "--host", "127.0.0.1", "--port", String(port)]
        case .ollama:
            return ["serve"]
        }
    }

    /// Body of the Ollama call that loads a model into memory without generating anything.
    public static func ollamaPreloadBody(name: String, options: LoadOptions, unload: Bool = false) -> [String: JSONValue] {
        var body: [String: JSONValue] = ["model": .string(name), "stream": .bool(false)]
        if unload {
            body["keep_alive"] = .number(0)
        } else {
            body["keep_alive"] = .string("\(options.keepAliveMinutes)m")
            if let context = options.contextLength {
                body["options"] = .object(["num_ctx": .number(Double(context))])
            }
        }
        return body
    }

    // MARK: - Load / unload

    /// Starts serving `model`, replacing whatever was loaded. Returns once it answers requests.
    @discardableResult
    public func load(_ model: LocalModel, options: LoadOptions, executable: String?) async throws -> Endpoint {
        await unload()
        let token = UUID()
        loadToken = token
        state = .loading(modelID: model.id)
        logLines.removeAll()
        do {
            guard let executable, FileManager.default.isExecutableFile(atPath: executable) else {
                throw LocalModelError.runtimeMissing(model.runtime)
            }
            let endpoint: Endpoint
            switch model.runtime {
            case .ollama:
                endpoint = try await loadOllama(model, options: options, executable: executable, token: token)
            case .llamaCpp, .mlx:
                endpoint = try await loadServer(model, options: options, executable: executable, token: token)
            }
            guard loadToken == token else { throw LocalModelError.cancelled }
            state = .ready(endpoint)
            return endpoint
        } catch {
            // A newer load or an unload already owns the state; leave it alone.
            guard loadToken == token else { throw LocalModelError.cancelled }
            stopProcess()
            let failure = (error as? LocalModelError) ?? .server(error.localizedDescription)
            state = failure == .cancelled ? .idle : .failed(modelID: model.id, message: failure.userMessage)
            throw failure
        }
    }

    /// Stops the running model and frees its memory. Safe to call when nothing is loaded.
    public func unload() async {
        loadToken = UUID()
        if let name = loadedOllamaName {
            loadedOllamaName = nil
            _ = try? await postJSON(Self.ollamaRoot.appendingPathComponent("api/generate"),
                                    body: Self.ollamaPreloadBody(name: name, options: LoadOptions(), unload: true),
                                    timeout: 10)
        }
        stopProcess()
        state = .idle
    }

    /// Synchronous kill for app termination, when there is no time to await.
    public nonisolated func emergencyStop() {
        let pids = ownedPIDs.withLock { $0 }
        guard !pids.isEmpty else { return }
        for pid in pids where pid > 1 { kill(pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline, pids.contains(where: { $0 > 1 && kill($0, 0) == 0 }) {
            usleep(50_000)
        }
        for pid in pids where pid > 1 && kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    /// Last lines the runtime printed; shown when a load fails.
    public func recentLog() -> [String] { logLines }

    // MARK: - llama.cpp / MLX

    private func loadServer(_ model: LocalModel, options: LoadOptions, executable: String, token: UUID) async throws -> Endpoint {
        guard let path = model.path, FileManager.default.fileExists(atPath: path) else {
            throw LocalModelError.server("The model's files are no longer at \(model.path ?? "their original location"). Rescan to refresh the list.")
        }
        let port: Int
        do { port = try OpenCodeSupervisor.freePort() }
        catch { throw LocalModelError.spawnFailed("No free network port was available.") }

        let proc = try spawn(executable: executable, arguments: Self.launchArguments(for: model, options: options, port: port))
        process = proc

        let root = URL(string: "http://127.0.0.1:\(port)")!
        // llama-server answers /health with 503 until the weights are in memory;
        // mlx_lm.server only starts listening once its model is loaded.
        let probe = model.runtime == .llamaCpp ? root.appendingPathComponent("health") : root.appendingPathComponent("v1/models")
        let deadline = Date().addingTimeInterval(loadTimeout)
        while true {
            guard loadToken == token else { throw LocalModelError.cancelled }
            try Task.checkCancellation()
            if !proc.isRunning {
                throw LocalModelError.exitedDuringLoad(logTail())
            }
            if await status(of: probe) == 200 { break }
            if Date() > deadline {
                throw LocalModelError.timedOut(seconds: Int(loadTimeout))
            }
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        return Endpoint(
            modelID: model.id, runtime: model.runtime,
            baseURL: root.appendingPathComponent("v1"),
            // mlx_lm.server maps "default_model" to the folder it was started with;
            // llama-server serves a single model and ignores the field.
            servedModelName: model.runtime == .mlx ? "default_model" : model.name,
            port: port)
    }

    // MARK: - Ollama

    private func loadOllama(_ model: LocalModel, options: LoadOptions, executable: String, token: UUID) async throws -> Endpoint {
        guard let name = model.ollamaName else { throw LocalModelError.server("This Ollama model has no name.") }
        let version = Self.ollamaRoot.appendingPathComponent("api/version")
        if await status(of: version) != 200 {
            let proc = try spawn(executable: executable, arguments: ["serve"])
            process = proc
            ownsOllamaDaemon = true
            let deadline = Date().addingTimeInterval(20)
            while await status(of: version) != 200 {
                guard loadToken == token else { throw LocalModelError.cancelled }
                if !proc.isRunning { throw LocalModelError.exitedDuringLoad(logTail()) }
                if Date() > deadline { throw LocalModelError.timedOut(seconds: 20) }
                try await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        let (code, text) = try await postJSON(
            Self.ollamaRoot.appendingPathComponent("api/generate"),
            body: Self.ollamaPreloadBody(name: name, options: options),
            timeout: loadTimeout)
        guard code == 200 else {
            throw LocalModelError.server("Ollama could not load \(name). \(text.prefix(300))")
        }
        loadedOllamaName = name
        return Endpoint(modelID: model.id, runtime: .ollama,
                        baseURL: Self.ollamaRoot.appendingPathComponent("v1"),
                        servedModelName: name, port: 11434)
    }

    // MARK: - Process plumbing

    private func spawn(executable: String, arguments: [String]) throws -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOME"] = NSHomeDirectory()
        environment["HF_HUB_OFFLINE"] = "1"   // loading a local folder must never trigger a download
        proc.environment = environment

        let output = Pipe()
        proc.standardOutput = output
        proc.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { await self?.appendLog(text) }
        }
        proc.terminationHandler = { [weak self] finished in
            output.fileHandleForReading.readabilityHandler = nil
            let pid = finished.processIdentifier
            Task { await self?.handleExit(pid: pid) }
        }
        do { try proc.run() }
        catch { throw LocalModelError.spawnFailed(error.localizedDescription) }
        ownedPIDs.withLock { $0.append(proc.processIdentifier) }
        return proc
    }

    private func handleExit(pid: pid_t) {
        ownedPIDs.withLock { $0.removeAll { $0 == pid } }
        guard process?.processIdentifier == pid else { return }
        process = nil
        ownsOllamaDaemon = false
        if case .ready(let endpoint) = state {
            state = .failed(modelID: endpoint.modelID,
                            message: LocalModelError.exitedDuringLoad(logTail()).userMessage
                                .replacingOccurrences(of: "while loading", with: "unexpectedly"))
        }
    }

    private func stopProcess() {
        guard let proc = process else { return }
        process = nil
        ownsOllamaDaemon = false
        let pid = proc.processIdentifier
        guard proc.isRunning else { return }
        proc.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            if pid > 1, kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }

    private func appendLog(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            logLines.append(String(line))
        }
        if logLines.count > maxLogLines { logLines.removeFirst(logLines.count - maxLogLines) }
    }

    private func logTail() -> String {
        logLines.suffix(3).joined(separator: " ").prefix(400).description
    }

    // MARK: - HTTP

    private func status(of url: URL) async -> Int? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (_, response) = try? await session.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }

    private func postJSON(_ url: URL, body: [String: JSONValue], timeout: TimeInterval) async throws -> (Int, String) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(data: data, encoding: .utf8) ?? "")
    }
}
