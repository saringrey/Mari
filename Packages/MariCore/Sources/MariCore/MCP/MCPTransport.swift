import Foundation
import Darwin
import Synchronization

/// Bidirectional JSON-RPC byte transport. Each inbound element is one complete
/// JSON-RPC message; `send` writes one complete message (framing added by the transport).
/// Actor-isolated: implementations own their process/connection state.
public protocol MCPTransport: Actor {
    func start() async throws
    func send(_ payload: Data) async throws
    func inbound() -> AsyncThrowingStream<Data, Error>
    func close() async
}

// MARK: - stdio (newline-delimited JSON over a subprocess)

/// Launches an MCP server subprocess and speaks newline-delimited JSON-RPC over its
/// stdin/stdout. stderr is captured for diagnostics only. Shutdown follows the spec:
/// close stdin → wait → SIGTERM → SIGKILL.
public actor StdioMCPTransport: MCPTransport {
    private let executableURL: URL
    private let arguments: [String]
    private let environment: [String: String]?
    private let workingDirectory: URL?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var buffer: [UInt8] = []
    private var logLines: [String] = []
    private let maxLogLines = 200
    private let childPID = Mutex<pid_t>(0)

    private let inboundStream: AsyncThrowingStream<Data, Error>
    private nonisolated let continuation: AsyncThrowingStream<Data, Error>.Continuation

    public init(executableURL: URL, arguments: [String] = [], environment: [String: String]? = nil, workingDirectory: URL? = nil) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        var cont: AsyncThrowingStream<Data, Error>.Continuation!
        inboundStream = AsyncThrowingStream { cont = $0 }
        continuation = cont
    }

    public func inbound() -> AsyncThrowingStream<Data, Error> { inboundStream }

    public func recentLog() -> [String] { logLines }

    public func start() async throws {
        guard process == nil else { return }
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw MCPError.spawnFailed("not executable: \(executableURL.path)")
        }
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = arguments
        if let environment { proc.environment = environment }
        if let workingDirectory { proc.currentDirectoryURL = workingDirectory }

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr
        stdinHandle = stdin.fileHandleForWriting
        stdoutHandle = stdout.fileHandleForReading
        stderrHandle = stderr.fileHandleForReading

        let secrets = Array((environment ?? [:]).values)
        stdoutHandle?.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            Task { await self?.ingest(data) }
        }
        stderrHandle?.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let redacted = Redactor.redact(text, additionalSecrets: secrets)
            Task { await self?.appendLog(redacted) }
        }

        do { try proc.run() }
        catch { throw MCPError.spawnFailed(error.localizedDescription) }
        process = proc
        childPID.withLock { $0 = proc.processIdentifier }
    }

    public func send(_ payload: Data) async throws {
        guard let handle = stdinHandle, process?.isRunning == true else {
            throw MCPError.transport("stdio server is not running")
        }
        var framed = payload
        framed.append(0x0A)
        do { try handle.write(contentsOf: framed) }
        catch { throw MCPError.transport("stdin write failed: \(error.localizedDescription)") }
    }

    public func close() async {
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        guard let proc = process, proc.isRunning else {
            process = nil
            continuation.finish()
            return
        }
        proc.terminationHandler = nil
        try? stdinHandle?.close() // EOF: a well-behaved server exits on its own
        let pid = proc.processIdentifier
        var deadline = Date().addingTimeInterval(2)
        while proc.isRunning && Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        if proc.isRunning { kill(pid, SIGTERM) }
        deadline = Date().addingTimeInterval(1)
        while proc.isRunning && Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        if proc.isRunning {
            kill(pid, SIGKILL)
            proc.waitUntilExit()
        }
        process = nil
        childPID.withLock { $0 = 0 }
        continuation.finish()
    }

    /// Synchronous best-effort kill for app termination, where async close() would not run.
    public nonisolated func emergencyStop() {
        let pid = childPID.withLock { $0 }
        guard pid > 1 else { return }
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline, kill(pid, 0) == 0 { usleep(50_000) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    private func ingest(_ data: Data) {
        if data.isEmpty { // EOF
            if !buffer.isEmpty {
                let line = buffer
                buffer = []
                emit(line)
            }
            continuation.finish()
            return
        }
        buffer.append(contentsOf: data)
        var start = 0
        for i in buffer.indices where buffer[i] == 0x0A {
            emit(Array(buffer[start..<i]))
            start = i + 1
        }
        if start > 0 { buffer.removeFirst(start) }
    }

    private func emit(_ line: [UInt8]) {
        var bytes = line
        if bytes.last == 0x0D { bytes.removeLast() }
        guard !bytes.isEmpty else { return }
        continuation.yield(Data(bytes))
    }

    private func appendLog(_ text: String) {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            logLines.append(String(line))
        }
        if logLines.count > maxLogLines { logLines.removeFirst(logLines.count - maxLogLines) }
    }
}

// MARK: - Streamable HTTP (single endpoint, POST per message)

/// MCP Streamable HTTP transport. Every client message is a POST; the response is either
/// a single JSON object or an SSE stream. Captures `Mcp-Session-Id` from the initialize
/// response and echoes it (plus `MCP-Protocol-Version`) on subsequent requests. DELETE
/// terminates the session. The optional server-initiated GET stream is not opened.
public actor HTTPMCPTransport: MCPTransport {
    private let endpoint: URL
    private let headers: [String: String]
    private let session: URLSession
    private let requestTimeout: TimeInterval

    private var sessionID: String?
    private var protocolVersion: String?

    private let inboundStream: AsyncThrowingStream<Data, Error>
    private nonisolated let continuation: AsyncThrowingStream<Data, Error>.Continuation

    public init(endpoint: URL, headers: [String: String] = [:], session: URLSession = .shared, requestTimeout: TimeInterval = 120) {
        self.endpoint = endpoint
        self.headers = headers
        self.session = session
        self.requestTimeout = requestTimeout
        var cont: AsyncThrowingStream<Data, Error>.Continuation!
        inboundStream = AsyncThrowingStream { cont = $0 }
        continuation = cont
    }

    public func inbound() -> AsyncThrowingStream<Data, Error> { inboundStream }

    public func start() async throws {
        // No persistent connection to open; the first POST establishes the session.
    }

    /// Records the negotiated protocol version for the MCP-Protocol-Version header.
    public func setProtocolVersion(_ version: String) { protocolVersion = version }

    public func send(_ payload: Data) async throws {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout
        request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let protocolVersion { request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await session.bytes(for: request) }
        catch let error as URLError {
            if error.code == .cancelled { throw MCPError.cancelled }
            if error.code == .timedOut { throw MCPError.timeout }
            throw MCPError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw MCPError.transport("No HTTP response") }

        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty {
            sessionID = sid
        }

        switch http.statusCode {
        case 202:
            return // notification / response-only accepted, no body
        case 200:
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            if contentType.contains("text/event-stream") {
                try await consumeSSE(bytes)
            } else {
                var body = Data()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    body.append(byte)
                }
                if !body.isEmpty { continuation.yield(body) }
            }
        case 404:
            if sessionID != nil {
                sessionID = nil
                throw MCPError.sessionExpired
            }
            throw MCPError.http(status: 404, message: "MCP endpoint not found")
        default:
            var body = ""
            for try await byte in bytes {
                body.append(Character(UnicodeScalar(byte)))
                if body.count > 2048 { break }
            }
            throw MCPError.http(status: http.statusCode, message: body)
        }
    }

    public func close() async {
        if let sessionID {
            var request = URLRequest(url: endpoint)
            request.httpMethod = "DELETE"
            request.timeoutInterval = 10
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
            if let protocolVersion { request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            _ = try? await session.data(for: request)
        }
        sessionID = nil
        continuation.finish()
    }

    private func consumeSSE(_ bytes: URLSession.AsyncBytes) async throws {
        var parser = SSEParser()
        var buffer: [UInt8] = []
        func handle(_ events: [SSEParser.Event]) {
            for event in events {
                guard !event.data.isEmpty, event.data != "[DONE]" else { continue }
                continuation.yield(Data(event.data.utf8))
            }
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if byte == 0x0A || buffer.count >= 8192 {
                handle(parser.feed(buffer))
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty { handle(parser.feed(buffer)) }
        handle(parser.finish())
    }
}