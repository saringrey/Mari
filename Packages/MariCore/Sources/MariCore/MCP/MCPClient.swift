import Foundation

/// MCP client over a JSON-RPC transport. Performs the initialize handshake, then
/// exposes tools/list (paginated), tools/call and ping. Requests are correlated by id
/// with a per-request timeout; on timeout a `notifications/cancelled` is sent.
/// Server output is untrusted and never treated as an authorization grant.
public actor MCPClient {
    public private(set) var serverInfo: MCPServerInfo?
    public private(set) var capabilities: JSONValue?
    public private(set) var instructions: String?
    public private(set) var protocolVersion: String?
    public private(set) var isInitialized = false

    /// Invoked when the server emits notifications/tools/list_changed.
    public var onToolsListChanged: (@Sendable () -> Void)?

    public func setOnToolsListChanged(_ handler: @escaping @Sendable () -> Void) {
        onToolsListChanged = handler
    }

    private let transport: any MCPTransport
    private let clientInfo: MCPClientInfo
    private let requestTimeout: TimeInterval
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private struct Pending {
        let continuation: CheckedContinuation<JSONValue, Error>
        var timeoutTask: Task<Void, Never>?
    }
    private var pending: [Int: Pending] = [:]
    private var nextID = 1
    private var started = false
    private var readerTask: Task<Void, Never>?
    private var initializeResult: MCPInitializeResult?

    public init(transport: any MCPTransport, clientInfo: MCPClientInfo = MCPClientInfo(name: "MariNative", title: "Mari Native", version: "1.0"), requestTimeout: TimeInterval = 30) {
        self.transport = transport
        self.clientInfo = clientInfo
        self.requestTimeout = requestTimeout
    }

    // MARK: - Lifecycle

    @discardableResult
    public func connect() async throws -> MCPInitializeResult {
        if isInitialized, let cached = initializeResult { return cached }
        try await transport.start()
        started = true
        startReader()

        let params = JSONValue.object([
            "protocolVersion": .string(mcpProtocolVersion),
            "capabilities": .object([:]),
            "clientInfo": try jsonValue(clientInfo),
        ])
        let resultValue = try await request("initialize", params: params)
        let result = try decode(MCPInitializeResult.self, from: resultValue)
        guard !result.protocolVersion.isEmpty else {
            throw MCPError.unsupportedProtocolVersion(result.protocolVersion)
        }
        protocolVersion = result.protocolVersion
        if let http = transport as? HTTPMCPTransport {
            await http.setProtocolVersion(result.protocolVersion)
        }
        try await notify("notifications/initialized", params: nil)
        serverInfo = result.serverInfo
        capabilities = result.capabilities
        instructions = result.instructions
        initializeResult = result
        isInitialized = true
        return result
    }

    public func close() async {
        readerTask?.cancel()
        readerTask = nil
        await transport.close()
        failAllPending(MCPError.cancelled)
        started = false
        isInitialized = false
    }

    // MARK: - Tools

    public func listTools() async throws -> [MCPTool] {
        guard isInitialized else { throw MCPError.notConnected }
        var tools: [MCPTool] = []
        var cursor: String?
        repeat {
            let params: JSONValue? = cursor.map { .object(["cursor": .string($0)]) }
            let result = try await request("tools/list", params: params)
            let payload = try decode(MCPToolListPayload.self, from: result)
            tools.append(contentsOf: payload.tools)
            cursor = payload.nextCursor
        } while cursor != nil
        return tools
    }

    public func callTool(name: String, arguments: [String: JSONValue]? = nil) async throws -> MCPToolResult {
        guard isInitialized else { throw MCPError.notConnected }
        var params: [String: JSONValue] = ["name": .string(name)]
        if let arguments { params["arguments"] = .object(arguments) }
        let result = try await request("tools/call", params: .object(params))
        let payload = try decode(MCPToolResultPayload.self, from: result)
        return MCPToolResult(content: payload.content ?? [], structuredContent: payload.structuredContent, isError: payload.isError ?? false)
    }

    public func ping() async throws {
        guard isInitialized else { throw MCPError.notConnected }
        _ = try await request("ping", params: nil)
    }

    // MARK: - Request plumbing

    private func request(_ method: String, params: JSONValue?) async throws -> JSONValue {
        guard started else { throw MCPError.notConnected }
        let id = nextID
        nextID += 1
        let payload = try encoder.encode(JSONRPCRequestPayload(id: .int(id), method: method, params: params))
        let timeoutNs = UInt64(requestTimeout * 1_000_000_000)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
            pending[id] = Pending(continuation: continuation, timeoutTask: nil)
            pending[id]?.timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                await self?.handleTimeout(id)
            }
            Task { [weak self] in
                do { try await self?.transport.send(payload) }
                catch { await self?.failPending(id, error: error) }
            }
        }
    }

    private func notify(_ method: String, params: JSONValue?) async throws {
        let payload = try encoder.encode(JSONRPCNotificationPayload(method: method, params: params))
        try await transport.send(payload)
    }

    private func handleTimeout(_ id: Int) {
        guard let pendingRequest = pending.removeValue(forKey: id) else { return }
        pendingRequest.continuation.resume(throwing: MCPError.timeout)
        let params = JSONValue.object(["requestId": .number(Double(id)), "reason": .string("timeout")])
        Task { [weak self] in try? await self?.notify("notifications/cancelled", params: params) }
    }

    private func failPending(_ id: Int, error: Error) {
        guard let pendingRequest = pending.removeValue(forKey: id) else { return }
        pendingRequest.timeoutTask?.cancel()
        pendingRequest.continuation.resume(throwing: error)
    }

    private func failAllPending(_ error: Error) {
        let all = pending
        pending = [:]
        for (_, pendingRequest) in all {
            pendingRequest.timeoutTask?.cancel()
            pendingRequest.continuation.resume(throwing: error)
        }
    }

    private func startReader() {
        readerTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.transport.inbound()
            do {
                for try await data in stream {
                    await self.handleInbound(data)
                }
                await self.readerEnded(nil)
            } catch {
                await self.readerEnded(error)
            }
        }
    }

    private func handleInbound(_ data: Data) {
        guard let message = try? decoder.decode(JSONRPCMessage.self, from: data) else { return }
        if message.isResponse, let id = message.id, case .int(let numericID) = id {
            guard let pendingRequest = pending.removeValue(forKey: numericID) else { return }
            pendingRequest.timeoutTask?.cancel()
            if let error = message.error {
                pendingRequest.continuation.resume(throwing: MCPError.protocolError(code: error.code, message: error.message))
            } else {
                pendingRequest.continuation.resume(returning: message.result ?? .null)
            }
        } else if message.isNotification {
            if message.method == "notifications/tools/list_changed" {
                onToolsListChanged?()
            }
        } else if message.isRequest, let id = message.id {
            // Server-initiated requests (sampling/roots/elicitation) are unsupported.
            let reply = JSONRPCResponsePayload(id: id, result: nil, error: JSONRPCErrorObject(code: -32601, message: "Method not supported by client"))
            if let payload = try? encoder.encode(reply) {
                Task { [weak self] in try? await self?.transport.send(payload) }
            }
        }
    }

    private func readerEnded(_ error: Error?) {
        started = false
        isInitialized = false
        failAllPending(error ?? MCPError.transport("MCP connection closed"))
    }

    // MARK: - Codable helpers

    private func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        let data = try encoder.encode(value)
        do { return try decoder.decode(T.self, from: data) }
        catch { throw MCPError.decoding(error.localizedDescription) }
    }

    private func jsonValue<T: Encodable>(_ value: T) throws -> JSONValue {
        let data = try encoder.encode(value)
        return try decoder.decode(JSONValue.self, from: data)
    }
}