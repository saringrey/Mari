import SwiftUI
import MariCore
import Synchronization

/// A configured MCP server. Secrets (env values, auth headers) live with the config,
/// which is persisted in the Keychain — never in the plaintext database or the bundle.
struct MCPServerConfig: Identifiable, Codable, Equatable, Sendable {
    enum TransportKind: String, Codable, Sendable, CaseIterable {
        case stdio, http
        var displayName: String { self == .stdio ? "stdio (local command)" : "Streamable HTTP" }
    }
    var id: UUID
    var name: String
    var kind: TransportKind
    var command: String
    var arguments: [String]
    var environment: [String: String]
    var urlString: String
    var headers: [String: String]

    init(id: UUID = UUID(), name: String, kind: TransportKind, command: String = "", arguments: [String] = [], environment: [String: String] = [:], urlString: String = "", headers: [String: String] = [:]) {
        self.id = id
        self.name = name
        self.kind = kind
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.urlString = urlString
        self.headers = headers
    }
}

/// Manages MCP server connections, tool discovery and invocation for the management screen.
/// Servers are never auto-connected on launch: running a stdio server executes a local
/// command, so the user must explicitly press Connect (authorization).
@MainActor
@Observable
final class MCPStore {
    enum ConnectionState: Equatable {
        case disconnected, connecting, connected, failed(String)
    }
    struct CallResult: Equatable {
        var text: String
        var isError: Bool
        var date: Date
    }

    private(set) var servers: [MCPServerConfig] = []
    var selectedServerID: UUID?
    private(set) var states: [UUID: ConnectionState] = [:]
    private(set) var serverInfos: [UUID: MCPServerInfo] = [:]
    private(set) var tools: [UUID: [MCPTool]] = [:]
    private(set) var results: [UUID: CallResult] = [:]
    var errorMessage: String?

    private let keychain: KeychainStore
    private let keychainAccount = "mcp-servers"
    private var clients: [UUID: MCPClient] = [:]
    private var transports: [UUID: any MCPTransport] = [:]
    private nonisolated let stdioRegistry = Mutex<[StdioMCPTransport]>([])

    init(keychain: KeychainStore) {
        self.keychain = keychain
        load()
    }

    var selectedServer: MCPServerConfig? {
        servers.first { $0.id == selectedServerID }
    }

    // MARK: - Configuration

    func addServer(_ config: MCPServerConfig) {
        servers.append(config)
        states[config.id] = .disconnected
        selectedServerID = config.id
        persist()
    }

    func removeServer(_ id: UUID) {
        Task { await disconnect(id) }
        servers.removeAll { $0.id == id }
        states[id] = nil
        serverInfos[id] = nil
        tools[id] = nil
        results[id] = nil
        if selectedServerID == id { selectedServerID = servers.first?.id }
        persist()
    }

    func updateServer(_ config: MCPServerConfig) {
        Task { await disconnect(config.id) }
        if let index = servers.firstIndex(where: { $0.id == config.id }) {
            servers[index] = config
        }
        persist()
    }

    // MARK: - Connection lifecycle

    func connect(_ id: UUID) async {
        guard let config = servers.first(where: { $0.id == id }), clients[id] == nil else { return }
        states[id] = .connecting
        errorMessage = nil

        let transport: any MCPTransport
        switch config.kind {
        case .stdio:
            let executable: URL
            let arguments: [String]
            let expanded = (config.command as NSString).expandingTildeInPath
            if expanded.contains("/") {
                executable = URL(fileURLWithPath: expanded)
                arguments = config.arguments
            } else {
                executable = URL(fileURLWithPath: "/usr/bin/env")
                arguments = [config.command] + config.arguments
            }
            var env = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
            for (key, value) in config.environment { env[key] = value }
            let stdio = StdioMCPTransport(executableURL: executable, arguments: arguments, environment: env)
            stdioRegistry.withLock { $0.append(stdio) }
            transport = stdio
        case .http:
            guard let url = URL(string: config.urlString), url.scheme != nil, url.host != nil else {
                states[id] = .failed("Invalid server URL.")
                return
            }
            transport = HTTPMCPTransport(endpoint: url, headers: config.headers)
        }

        let client = MCPClient(transport: transport, requestTimeout: 30)
        clients[id] = client
        transports[id] = transport
        do {
            let result = try await client.connect()
            serverInfos[id] = result.serverInfo
            tools[id] = try await client.listTools()
            states[id] = .connected
        } catch {
            states[id] = .failed((error as? MCPError)?.userMessage ?? error.localizedDescription)
            await client.close()
            unregister(transport)
            clients[id] = nil
            transports[id] = nil
        }
    }

    func disconnect(_ id: UUID) async {
        if let transport = transports[id] { unregister(transport) }
        if let client = clients[id] { await client.close() }
        clients[id] = nil
        transports[id] = nil
        serverInfos[id] = nil
        tools[id] = nil
        states[id] = .disconnected
    }

    func refreshTools(_ id: UUID) async {
        guard let client = clients[id] else { return }
        do { tools[id] = try await client.listTools() }
        catch { errorMessage = (error as? MCPError)?.userMessage ?? error.localizedDescription }
    }

    func callTool(serverID: UUID, name: String, argumentsJSON: String) async {
        guard let client = clients[serverID] else { return }
        var arguments: [String: JSONValue]?
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard let data = trimmed.data(using: .utf8),
                  let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
                  case .object(let object) = parsed else {
                errorMessage = "Tool arguments must be a JSON object, e.g. {\"key\": \"value\"}."
                return
            }
            arguments = object
        }
        do {
            let result = try await client.callTool(name: name, arguments: arguments)
            results[serverID] = CallResult(text: result.text, isError: result.isError, date: Date())
        } catch {
            results[serverID] = CallResult(text: (error as? MCPError)?.userMessage ?? error.localizedDescription, isError: true, date: Date())
        }
    }

    /// Synchronous cleanup of stdio subprocesses on app termination.
    nonisolated func emergencyStop() {
        for transport in stdioRegistry.withLock({ $0 }) {
            transport.emergencyStop()
        }
    }

    private func unregister(_ transport: any MCPTransport) {
        if let stdio = transport as? StdioMCPTransport {
            stdioRegistry.withLock { $0.removeAll { $0 === stdio } }
        }
    }

    // MARK: - Persistence (Keychain)

    private func load() {
        guard let json = try? keychain.get(account: keychainAccount),
              let data = json.data(using: .utf8),
              let configs = try? JSONDecoder().decode([MCPServerConfig].self, from: data) else { return }
        servers = configs
        for config in configs { states[config.id] = .disconnected }
        selectedServerID = configs.first?.id
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(servers),
              let json = String(data: data, encoding: .utf8) else { return }
        try? keychain.set(json, account: keychainAccount)
    }
}