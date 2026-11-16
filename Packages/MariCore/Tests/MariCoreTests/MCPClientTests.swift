import XCTest
import Synchronization
@testable import MariCore

/// In-process MCP transport that auto-replies to requests via a scriptable handler.
/// Lets us exercise the client's handshake, correlation, pagination and error paths
/// without spawning a subprocess.
actor MockMCPTransport: MCPTransport {
    enum Reply {
        case result(JSONValue)
        case error(code: Int, message: String)
        case none
    }

    private(set) var sent: [Data] = []
    private(set) var startCount = 0
    private(set) var closeCount = 0
    private var handler: (@Sendable (JSONRPCMessage) -> Reply)?
    private var sendError: Error?

    private let stream: AsyncThrowingStream<Data, Error>
    private nonisolated let continuation: AsyncThrowingStream<Data, Error>.Continuation

    init() {
        var cont: AsyncThrowingStream<Data, Error>.Continuation!
        stream = AsyncThrowingStream { cont = $0 }
        continuation = cont
    }

    func setHandler(_ handler: @escaping @Sendable (JSONRPCMessage) -> Reply) { self.handler = handler }
    func setSendError(_ error: Error?) { sendError = error }

    func start() async throws { startCount += 1 }
    func inbound() -> AsyncThrowingStream<Data, Error> { stream }
    func close() async { closeCount += 1; continuation.finish() }

    func send(_ payload: Data) async throws {
        sent.append(payload)
        if let sendError { throw sendError }
        guard let message = try? JSONDecoder().decode(JSONRPCMessage.self, from: payload),
              message.isRequest, let id = message.id, let handler else { return }
        let reply = handler(message)
        let response: JSONValue?
        switch reply {
        case .result(let value):
            response = .object(["jsonrpc": .string("2.0"), "id": Self.idValue(id), "result": value])
        case .error(let code, let message):
            response = .object(["jsonrpc": .string("2.0"), "id": Self.idValue(id), "error": .object(["code": .number(Double(code)), "message": .string(message)])])
        case .none:
            response = nil
        }
        if let response { continuation.yield(try JSONEncoder().encode(response)) }
    }

    /// Inject a server-initiated message (notification or request).
    func inject(_ value: JSONValue) {
        continuation.yield(try! JSONEncoder().encode(value))
    }

    func sentMessages() -> [JSONRPCMessage] {
        sent.compactMap { try? JSONDecoder().decode(JSONRPCMessage.self, from: $0) }
    }

    static func idValue(_ id: JSONRPCID) -> JSONValue {
        switch id {
        case .int(let i): return .number(Double(i))
        case .string(let s): return .string(s)
        }
    }
}

private let mockInitializeResult = JSONValue.object([
    "protocolVersion": .string("2025-06-18"),
    "capabilities": .object(["tools": .object(["listChanged": .bool(true)])]),
    "serverInfo": .object(["name": .string("mock-server"), "version": .string("0.0.1")]),
    "instructions": .string("Use the echo tool."),
])

private func waitUntil(timeout: TimeInterval = 5, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}

final class MCPClientTests: XCTestCase {
    private func makeClient(timeout: TimeInterval = 5) -> (MCPClient, MockMCPTransport) {
        let transport = MockMCPTransport()
        let client = MCPClient(transport: transport, requestTimeout: timeout)
        return (client, transport)
    }

    private func standardHandler() -> @Sendable (JSONRPCMessage) -> MockMCPTransport.Reply {
        let initializeResult = mockInitializeResult
        return { message in
            switch message.method {
            case "initialize": return .result(initializeResult)
            case "tools/list":
                return .result(.object(["tools": .array([
                    .object(["name": .string("echo"), "description": .string("Echo text"), "inputSchema": .object(["type": .string("object")])]),
                ])]))
            case "tools/call":
                return .result(.object(["content": .array([.object(["type": .string("text"), "text": .string("hello world")])]), "isError": .bool(false)]))
            case "ping": return .result(.object([:]))
            default: return .none
            }
        }
    }

    func testConnectPerformsHandshake() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler(standardHandler())
        let result = try await client.connect()
        XCTAssertEqual(result.serverInfo.name, "mock-server")
        XCTAssertEqual(result.protocolVersion, "2025-06-18")
        let initialized = await client.isInitialized
        XCTAssertTrue(initialized)
        let info = await client.serverInfo
        XCTAssertEqual(info?.name, "mock-server")
        let instructions = await client.instructions
        XCTAssertEqual(instructions, "Use the echo tool.")

        let messages = await transport.sentMessages()
        XCTAssertEqual(messages.first?.method, "initialize")
        // initialize params carry protocolVersion + clientInfo
        let params = messages.first?.params?.objectValue
        XCTAssertEqual(params?["protocolVersion"]?.stringValue, "2025-06-18")
        XCTAssertEqual(params?["clientInfo"]?.objectValue?["name"]?.stringValue, "MariNative")
        // notifications/initialized follows initialize
        XCTAssertTrue(messages.contains { $0.method == "notifications/initialized" && $0.isNotification })
        await client.close()
    }

    func testListToolsDecodesSchema() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler(standardHandler())
        _ = try await client.connect()
        let tools = try await client.listTools()
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools[0].name, "echo")
        XCTAssertEqual(tools[0].description, "Echo text")
        XCTAssertEqual(tools[0].inputSchema.objectValue?["type"]?.stringValue, "object")
        await client.close()
    }

    func testListToolsFollowsPagination() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler { message in
            if message.method == "initialize" { return .result(mockInitializeResult) }
            if message.method == "tools/list" {
                let cursor = message.params?.objectValue?["cursor"]?.stringValue
                if cursor == nil {
                    return .result(.object(["tools": .array([.object(["name": .string("a"), "inputSchema": .object([:])])]), "nextCursor": .string("page2")]))
                } else {
                    return .result(.object(["tools": .array([.object(["name": .string("b"), "inputSchema": .object([:])])])]))
                }
            }
            return .none
        }
        _ = try await client.connect()
        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["a", "b"])
        await client.close()
    }

    func testCallToolReturnsContent() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler(standardHandler())
        _ = try await client.connect()
        let result = try await client.callTool(name: "echo", arguments: ["message": .string("hi")])
        XCTAssertFalse(result.isError)
        XCTAssertEqual(result.text, "hello world")
        // arguments forwarded
        let call = await transport.sentMessages().first { $0.method == "tools/call" }
        XCTAssertEqual(call?.params?.objectValue?["name"]?.stringValue, "echo")
        XCTAssertEqual(call?.params?.objectValue?["arguments"]?.objectValue?["message"]?.stringValue, "hi")
        await client.close()
    }

    func testCallToolSurfacesIsError() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler { message in
            if message.method == "initialize" { return .result(mockInitializeResult) }
            if message.method == "tools/call" {
                return .result(.object(["content": .array([.object(["type": .string("text"), "text": .string("boom")])]), "isError": .bool(true)]))
            }
            return .none
        }
        _ = try await client.connect()
        let result = try await client.callTool(name: "echo")
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.text, "boom")
        await client.close()
    }

    func testProtocolErrorThrows() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler { message in
            if message.method == "initialize" { return .result(mockInitializeResult) }
            if message.method == "tools/call" { return .error(code: -32602, message: "Unknown tool") }
            return .none
        }
        _ = try await client.connect()
        do {
            _ = try await client.callTool(name: "missing")
            XCTFail("expected protocol error")
        } catch let MCPError.protocolError(code, message) {
            XCTAssertEqual(code, -32602)
            XCTAssertEqual(message, "Unknown tool")
        }
        await client.close()
    }

    func testRequestTimeoutSendsCancelled() async throws {
        let (client, transport) = makeClient(timeout: 0.2)
        await transport.setHandler { message in
            if message.method == "initialize" { return .result(mockInitializeResult) }
            return .none // never reply to tools/list
        }
        _ = try await client.connect()
        do {
            _ = try await client.listTools()
            XCTFail("expected timeout")
        } catch MCPError.timeout {
            // expected
        }
        let sentCancelled = await waitUntil {
            await transport.sentMessages().contains { $0.method == "notifications/cancelled" }
        }
        XCTAssertTrue(sentCancelled)
        await client.close()
    }

    func testServerRequestRejectedAsUnsupported() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler(standardHandler())
        _ = try await client.connect()
        await transport.inject(.object(["jsonrpc": .string("2.0"), "id": .number(99), "method": .string("sampling/createMessage"), "params": .object([:])]))
        let replied = await waitUntil {
            await transport.sentMessages().contains { $0.isResponse && $0.id == .int(99) && $0.error?.code == -32601 }
        }
        XCTAssertTrue(replied)
        await client.close()
    }

    func testToolsListChangedNotificationFiresCallback() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler(standardHandler())
        let flag = Mutex(false)
        await client.setOnToolsListChanged { flag.withLock { $0 = true } }
        _ = try await client.connect()
        await transport.inject(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/tools/list_changed")]))
        let fired = await waitUntil { flag.withLock { $0 } }
        XCTAssertTrue(fired)
        await client.close()
    }

    func testMethodsRequireInitialization() async throws {
        let (client, _) = makeClient()
        do {
            _ = try await client.listTools()
            XCTFail("expected notConnected")
        } catch MCPError.notConnected {}
        await client.close()
    }

    func testCloseFailsPendingRequests() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler { message in
            if message.method == "initialize" { return .result(mockInitializeResult) }
            return .none
        }
        _ = try await client.connect()
        async let pending: [MCPTool] = client.listTools()
        _ = await waitUntil { await transport.sentMessages().contains { $0.method == "tools/list" } }
        await client.close()
        do {
            _ = try await pending
            XCTFail("expected pending request to fail on close")
        } catch {}
        let closeCount = await transport.closeCount
        XCTAssertEqual(closeCount, 1)
    }

    func testSendFailureSurfaces() async throws {
        let (client, transport) = makeClient()
        await transport.setHandler(standardHandler())
        _ = try await client.connect()
        await transport.setSendError(MCPError.transport("pipe broken"))
        do {
            _ = try await client.listTools()
            XCTFail("expected transport error")
        } catch let MCPError.transport(message) {
            XCTAssertEqual(message, "pipe broken")
        }
        await client.close()
    }
}

final class MCPTypesTests: XCTestCase {
    func testJSONRPCIDRoundTrip() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let intValue = try decoder.decode(JSONRPCID.self, from: encoder.encode(JSONRPCID.int(7)))
        XCTAssertEqual(intValue, .int(7))
        let stringValue = try decoder.decode(JSONRPCID.self, from: Data("\"abc\"".utf8))
        XCTAssertEqual(stringValue, .string("abc"))
    }

    func testContentDecodingVariants() throws {
        let decoder = JSONDecoder()
        let text = try decoder.decode(MCPContent.self, from: Data(#"{"type":"text","text":"hi"}"#.utf8))
        XCTAssertEqual(text, .text("hi"))
        let image = try decoder.decode(MCPContent.self, from: Data(#"{"type":"image","data":"abc","mimeType":"image/png"}"#.utf8))
        XCTAssertEqual(image, .image(data: "abc", mimeType: "image/png"))
        let link = try decoder.decode(MCPContent.self, from: Data(#"{"type":"resource_link","uri":"file:///x","name":"x"}"#.utf8))
        XCTAssertEqual(link, .resourceLink(uri: "file:///x", name: "x", mimeType: nil))
        let embedded = try decoder.decode(MCPContent.self, from: Data(#"{"type":"resource","resource":{"uri":"file:///y","text":"body"}}"#.utf8))
        XCTAssertEqual(embedded, .resource(uri: "file:///y", mimeType: nil, text: "body"))
    }

    func testToolResultTextJoinsBlocks() {
        let result = MCPToolResult(content: [.text("line1"), .image(data: "x", mimeType: "image/png"), .text("line2")])
        XCTAssertEqual(result.text, "line1\n[image image/png]\nline2")
    }

    func testMessageClassification() throws {
        let decoder = JSONDecoder()
        let response = try decoder.decode(JSONRPCMessage.self, from: Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8))
        XCTAssertTrue(response.isResponse)
        let notification = try decoder.decode(JSONRPCMessage.self, from: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        XCTAssertTrue(notification.isNotification)
        let request = try decoder.decode(JSONRPCMessage.self, from: Data(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#.utf8))
        XCTAssertTrue(request.isRequest)
    }
}