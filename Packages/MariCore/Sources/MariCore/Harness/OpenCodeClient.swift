import Foundation

/// HTTP + SSE client for an owned `opencode serve` instance.
/// Auth: HTTP Basic, username "opencode", password from OPENCODE_SERVER_PASSWORD (verified live).
public struct OpenCodeClient: Sendable {
    public let baseURL: URL
    private let authHeader: String
    private let session: URLSession

    public init(baseURL: URL, password: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.authHeader = "Basic " + Data("opencode:\(password)".utf8).base64EncodedString()
        self.session = session
    }

    // MARK: - Server

    public func info() async throws -> HarnessServerInfo {
        let json = try await get("/api/info")
        guard let obj = json.objectValue else { throw HarnessError.decoding("info") }
        return HarnessServerInfo(
            version: obj["version"]?.stringValue ?? "",
            pid: obj["pid"]?.intValue ?? 0,
            urls: obj["urls"]?.arrayValue?.compactMap(\.stringValue) ?? []
        )
    }

    // MARK: - Sessions

    public struct CreateSessionRequest: Encodable, Sendable {
        public var title: String?
        public var parentID: String?
        public var agent: String?
        public var model: HarnessModelRef?
        public var location: Location?
        public var permissions: [HarnessPermissionRule]?
        public struct Location: Encodable, Sendable {
            public var directory: String
            public init(directory: String) { self.directory = directory }
        }
        public init(title: String? = nil, parentID: String? = nil, agent: String? = nil, model: HarnessModelRef? = nil, directory: String? = nil, permissions: [HarnessPermissionRule]? = nil) {
            self.title = title
            self.parentID = parentID
            self.agent = agent
            self.model = model
            self.location = directory.map(Location.init(directory:))
            self.permissions = permissions
        }
    }

    public func createSession(_ request: CreateSessionRequest) async throws -> HarnessSession {
        let json = try await post("/api/session", body: request)
        guard let data = json.objectValue?["data"] else { throw HarnessError.decoding("session create") }
        return HarnessSession(json: data)
    }

    public func sessions() async throws -> [HarnessSession] {
        let json = try await get("/api/session")
        let items = json.objectValue?["data"]?.arrayValue ?? json.arrayValue ?? []
        return items.map(HarnessSession.init(json:))
    }

    /// Removes a session from the server. A server that does not offer the endpoint
    /// keeps its copy; Mari still drops the session from its own list.
    public func deleteSession(sessionID: String) async throws {
        _ = try await post("/api/session/\(sessionID)", body: EmptyBody(), method: "DELETE")
    }

    public func prompt(sessionID: String, text: String) async throws {
        struct Body: Encodable { var text: String }
        _ = try await post("/api/session/\(sessionID)/prompt", body: Body(text: text))
    }

    public func selectModel(sessionID: String, model: HarnessModelRef) async throws {
        struct Body: Encodable { let model: HarnessModelRef }
        _ = try await post("/api/session/\(sessionID)/model", body: Body(model: model))
    }

    public func setPermissions(sessionID: String, permissions: [HarnessPermissionRule]) async throws {
        struct Body: Encodable { let permissions: [HarnessPermissionRule] }
        _ = try await post("/api/session/\(sessionID)", body: Body(permissions: permissions), method: "PATCH")
    }

    public func setInstruction(sessionID: String, key: String, text: String) async throws {
        struct Body: Encodable { let value: String }
        _ = try await post("/api/experimental/session/\(sessionID)/instructions/entries/\(key)",
                           body: Body(value: text), method: "PUT")
    }

    public func removeInstruction(sessionID: String, key: String) async throws {
        let path = "/api/experimental/session/\(sessionID)/instructions/entries/\(key)"
        do {
            _ = try await post(path, body: EmptyBody(), method: "DELETE")
        } catch HarnessError.http(status: 404, message: _) {
            // The entry may already have been removed.
        }
    }

    public func interrupt(sessionID: String) async throws {
        _ = try await post("/api/session/\(sessionID)/interrupt", body: EmptyBody())
    }

    /// Admit a compaction request; runs at the next step boundary (async).
    public func compact(sessionID: String) async throws {
        _ = try await post("/api/session/\(sessionID)/compact", body: EmptyBody())
    }

    public func diff(sessionID: String) async throws -> [HarnessFileDiff] {
        let json = try await get("/api/session/\(sessionID)/diff")
        let items = json.objectValue?["data"]?.arrayValue ?? []
        return items.compactMap { item in
            guard let obj = item.objectValue, let file = obj["file"]?.stringValue else { return nil }
            return HarnessFileDiff(
                file: file,
                patch: obj["patch"]?.stringValue ?? "",
                additions: obj["additions"]?.intValue ?? 0,
                deletions: obj["deletions"]?.intValue ?? 0,
                status: obj["status"]?.stringValue ?? "modified"
            )
        }
    }

    // MARK: - Permissions

    public func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision, message: String? = nil) async throws {
        struct Body: Encodable { var decision: String; var message: String? }
        _ = try await post("/api/session/\(sessionID)/permission/\(requestID)/reply", body: Body(decision: decision.rawValue, message: message))
    }

    public func pendingPermissions() async throws -> [HarnessPermissionRequest] {
        let json = try await get("/api/permission/request")
        let items = json.objectValue?["data"]?.arrayValue ?? json.arrayValue ?? []
        return items.compactMap { item in
            guard let obj = item.objectValue, let id = obj["id"]?.stringValue else { return nil }
            return HarnessPermissionRequest(
                id: id,
                sessionID: obj["sessionID"]?.stringValue ?? "",
                action: obj["action"]?.stringValue ?? "",
                resources: obj["resources"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                message: obj["message"]?.stringValue,
                metadata: obj["metadata"]
            )
        }
    }

    // MARK: - Event stream

    /// Subscribe to the global SSE event stream. Throws on disconnect; caller resubscribes.
    public func events() -> AsyncThrowingStream<HarnessEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: baseURL.appendingPathComponent("/api/event"))
                    request.setValue(authHeader, forHTTPHeaderField: "Authorization")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.timeoutInterval = .infinity
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                        throw HarnessError.http(status: status, message: "event stream rejected")
                    }
                    var parser = SSEParser()
                    var lineBuffer: [UInt8] = []
                    func emit(_ frames: [SSEParser.Event]) {
                        for frame in frames {
                            guard let data = frame.data.data(using: .utf8),
                                  let json = try? JSONDecoder().decode(JSONValue.self, from: data),
                                  let event = HarnessEvent(json: json) else { continue }
                            continuation.yield(event)
                        }
                    }
                    // Raw bytes: AsyncLineSequence drops the blank lines SSE needs for dispatch.
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        lineBuffer.append(byte)
                        if byte == 0x0A {
                            emit(parser.feed(lineBuffer))
                            lineBuffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !lineBuffer.isEmpty { emit(parser.feed(lineBuffer)) }
                    emit(parser.finish())
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: HarnessError.cancelled)
                } catch let error as HarnessError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: HarnessError.transport(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Plumbing

    private struct EmptyBody: Encodable {}

    private func get(_ path: String) async throws -> JSONValue {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        return try await send(request)
    }

    private func post<Body: Encodable>(_ path: String, body: Body, method: String = "POST") async throws -> JSONValue {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> JSONValue {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HarnessError.transport("no HTTP response") }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data.prefix(500), encoding: .utf8) ?? ""
            throw HarnessError.http(status: http.statusCode, message: Redactor.redact(message))
        }
        if data.isEmpty { return .null }
        do { return try JSONDecoder().decode(JSONValue.self, from: data) }
        catch { throw HarnessError.decoding(error.localizedDescription) }
    }
}
