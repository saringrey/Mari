import XCTest
import Synchronization
import Darwin
@testable import MariCore

/// Live transport tests against real node MCP servers (no API key, localhost only).
/// Verifies stdio newline framing and Streamable HTTP session-id/SSE handling end to end.
/// Skipped when node is not installed.
final class MCPTransportIntegrationTests: XCTestCase {
    private var scripts: [URL] = []
    private var servers: [Process] = []

    override func tearDown() async throws {
        for process in servers where process.isRunning {
            process.terminationHandler = nil
            kill(process.processIdentifier, SIGKILL)
        }
        servers = []
        for url in scripts { try? FileManager.default.removeItem(at: url) }
        scripts = []
    }

    private func nodePath() -> String? {
        for path in ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"] {
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    private func writeScript(_ content: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mari-mcp-\(UUID().uuidString).js")
        try content.write(to: url, atomically: true, encoding: .utf8)
        scripts.append(url)
        return url
    }

    // MARK: - stdio

    func testStdioServerHandshakeAndTools() async throws {
        guard let node = nodePath() else { throw XCTSkip("node not installed") }
        let script = try writeScript(Self.stdioServer)
        let transport = StdioMCPTransport(executableURL: URL(fileURLWithPath: node), arguments: [script.path])
        let client = MCPClient(transport: transport, requestTimeout: 10)
        let info = try await client.connect()
        XCTAssertEqual(info.serverInfo.name, "stdio-mock")
        XCTAssertEqual(info.protocolVersion, "2025-06-18")

        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["echo"])
        XCTAssertEqual(tools[0].inputSchema.objectValue?["properties"]?.objectValue?["message"]?.objectValue?["type"]?.stringValue, "string")

        let result = try await client.callTool(name: "echo", arguments: ["message": .string("mari")])
        XCTAssertFalse(result.isError)
        XCTAssertEqual(result.text, "echo: mari")

        try await client.ping()
        await client.close()
    }

    func testStdioShutdownTerminatesServer() async throws {
        guard let node = nodePath() else { throw XCTSkip("node not installed") }
        let script = try writeScript(Self.stdioServer)
        let transport = StdioMCPTransport(executableURL: URL(fileURLWithPath: node), arguments: [script.path])
        let client = MCPClient(transport: transport, requestTimeout: 10)
        _ = try await client.connect()
        await client.close()
        // After close, sending must fail because the subprocess is gone.
        do {
            try await transport.send(Data("{}".utf8))
            XCTFail("expected send to fail after shutdown")
        } catch let MCPError.transport(message) {
            XCTAssertTrue(message.contains("not running"))
        }
    }

    // MARK: - Streamable HTTP

    func testHTTPServerSessionAndSSE() async throws {
        guard let node = nodePath() else { throw XCTSkip("node not installed") }
        let script = try writeScript(Self.httpServer)
        let port = try await spawnHTTPServer(node: node, script: script)
        let endpoint = URL(string: "http://127.0.0.1:\(port)/mcp")!
        let transport = HTTPMCPTransport(endpoint: endpoint, requestTimeout: 10)
        let client = MCPClient(transport: transport, requestTimeout: 10)

        let info = try await client.connect()
        XCTAssertEqual(info.serverInfo.name, "http-mock")

        // Server rejects requests lacking the captured Mcp-Session-Id, so success proves echo.
        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["echo"])

        // tools/call is answered over SSE — exercises the streaming response path.
        let result = try await client.callTool(name: "echo", arguments: ["message": .string("stream")])
        XCTAssertEqual(result.text, "sse: stream")
        XCTAssertFalse(result.isError)

        await client.close() // sends DELETE
    }

    private func spawnHTTPServer(node: String, script: URL) async throws -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [script.path]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        let buffer = Mutex("")
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if let text = String(data: data, encoding: .utf8) { buffer.withLock { $0 += text } }
        }
        try process.run()
        servers.append(process)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let text = buffer.withLock { $0 }
            if let range = text.range(of: "PORT=") {
                let rest = text[range.upperBound...]
                if let newline = rest.firstIndex(of: "\n"), let port = Int(rest[rest.startIndex..<newline]) {
                    stdout.fileHandleForReading.readabilityHandler = nil
                    return port
                }
            }
            if !process.isRunning { throw MCPError.spawnFailed("http mock server exited early") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw MCPError.timeout
    }

    // MARK: - Fixtures

    private static let stdioServer = """
    const readline = require('readline');
    const rl = readline.createInterface({ input: process.stdin });
    function send(obj) { process.stdout.write(JSON.stringify(obj) + '\\n'); }
    rl.on('line', (line) => {
      line = line.trim();
      if (!line) return;
      let msg; try { msg = JSON.parse(line); } catch { return; }
      if (msg.method === 'initialize') {
        send({ jsonrpc:'2.0', id: msg.id, result: { protocolVersion:'2025-06-18', capabilities:{tools:{listChanged:true}}, serverInfo:{name:'stdio-mock',version:'0.0.1'} } });
      } else if (msg.method === 'notifications/initialized') {
        // notification: no response
      } else if (msg.method === 'tools/list') {
        send({ jsonrpc:'2.0', id: msg.id, result: { tools:[ {name:'echo', description:'Echo', inputSchema:{type:'object',properties:{message:{type:'string'}}}} ] } });
      } else if (msg.method === 'tools/call') {
        const text = (msg.params && msg.params.arguments && msg.params.arguments.message) || '';
        send({ jsonrpc:'2.0', id: msg.id, result: { content:[{type:'text', text:'echo: '+text}], isError:false } });
      } else if (msg.method === 'ping') {
        send({ jsonrpc:'2.0', id: msg.id, result: {} });
      } else if (msg.id !== undefined) {
        send({ jsonrpc:'2.0', id: msg.id, error:{code:-32601,message:'Method not found'} });
      }
    });
    """

    private static let httpServer = """
    const http = require('http');
    let lastSid = null;
    const server = http.createServer((req, res) => {
      if (req.method === 'DELETE') { res.writeHead(200); res.end(); return; }
      if (req.method === 'GET') { res.writeHead(405); res.end(); return; }
      if (req.method !== 'POST') { res.writeHead(405); res.end(); return; }
      let body = '';
      req.on('data', c => body += c);
      req.on('end', () => {
        let msg; try { msg = JSON.parse(body); } catch { res.writeHead(400); res.end(); return; }
        if (msg.method === 'initialize') {
          lastSid = 'sess-' + Math.random().toString(36).slice(2);
          res.writeHead(200, { 'Content-Type':'application/json', 'Mcp-Session-Id': lastSid });
          res.end(JSON.stringify({ jsonrpc:'2.0', id: msg.id, result:{ protocolVersion:'2025-06-18', capabilities:{tools:{}}, serverInfo:{name:'http-mock',version:'0.0.1'} } }));
          return;
        }
        if (msg.method === 'notifications/initialized') { res.writeHead(202); res.end(); return; }
        const sid = req.headers['mcp-session-id'];
        if (!sid || sid !== lastSid) {
          res.writeHead(400, { 'Content-Type':'application/json' });
          res.end(JSON.stringify({ jsonrpc:'2.0', id: msg.id, error:{code:-32000,message:'missing or bad session id'} }));
          return;
        }
        if (msg.method === 'tools/call') {
          res.writeHead(200, { 'Content-Type':'text/event-stream' });
          const text = (msg.params && msg.params.arguments && msg.params.arguments.message) || '';
          res.write('event: message\\n');
          res.write('data: ' + JSON.stringify({ jsonrpc:'2.0', id: msg.id, result:{ content:[{type:'text', text:'sse: '+text}], isError:false } }) + '\\n\\n');
          res.end();
          return;
        }
        if (msg.method === 'tools/list') {
          res.writeHead(200, { 'Content-Type':'application/json' });
          res.end(JSON.stringify({ jsonrpc:'2.0', id: msg.id, result:{ tools:[{name:'echo',inputSchema:{type:'object'}}] } }));
          return;
        }
        if (msg.method === 'ping') {
          res.writeHead(200, { 'Content-Type':'application/json' });
          res.end(JSON.stringify({ jsonrpc:'2.0', id: msg.id, result:{} }));
          return;
        }
        res.writeHead(200, { 'Content-Type':'application/json' });
        res.end(JSON.stringify({ jsonrpc:'2.0', id: msg.id, error:{code:-32601,message:'Method not found'} }));
      });
    });
    server.listen(0, '127.0.0.1', () => { process.stdout.write('PORT=' + server.address().port + '\\n'); });
    """
}