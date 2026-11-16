import XCTest
import Darwin
@testable import MariCore

private actor EventCollector {
    private var events: [HarnessEvent] = []
    func append(_ event: HarnessEvent) { events.append(event) }
    func contains(where predicate: @Sendable (HarnessEvent) -> Bool) -> Bool { events.contains(where: predicate) }
}

/// Live integration tests against a real `opencode serve` subprocess.
/// Run with: MARI_INTEGRATION=1 swift test --filter HarnessIntegrationTests
/// Model-inference assertions additionally require VENICE_API_KEY.
final class HarnessIntegrationTests: XCTestCase {
    private var supervisor: OpenCodeSupervisor!

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MARI_INTEGRATION"] == "1", "set MARI_INTEGRATION=1 to run")
        supervisor = OpenCodeSupervisor()
    }

    override func tearDown() async throws {
        if let supervisor { await supervisor.stop() }
    }

    func testServerLifecycleAndSessionCRUD() async throws {
        let client = try await supervisor.start()
        let info = try await client.info()
        XCTAssertFalse(info.version.isEmpty)
        print("opencode version:", info.version)

        let dir = NSTemporaryDirectory() + "mari-harness-test-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let session = try await client.createSession(.init(title: "Integration probe", directory: dir))
        XCTAssertFalse(session.id.isEmpty)
        XCTAssertEqual(session.directory, dir)

        let listed = try await client.sessions()
        XCTAssertTrue(listed.contains { $0.id == session.id })

        let diffs = try await client.diff(sessionID: session.id)
        XCTAssertTrue(diffs.isEmpty)

        let pending = try await client.pendingPermissions()
        XCTAssertNotNil(pending)

        try await client.interrupt(sessionID: session.id)
        try await client.compact(sessionID: session.id)

        await supervisor.stop()
        let state = await supervisor.state
        XCTAssertEqual(state, .stopped)
    }

    func testEmergencyStopKillsServerSynchronously() async throws {
        let client = try await supervisor.start()
        let info = try await client.info()
        XCTAssertGreaterThan(info.pid, 1)

        supervisor.emergencyStop()

        XCTAssertEqual(kill(pid_t(info.pid), 0), -1, "server still alive after emergencyStop")
        await supervisor.stop()
        let state = await supervisor.state
        XCTAssertEqual(state, .stopped)
    }

    func testAutoRestartAfterCrash() async throws {
        let client = try await supervisor.start()
        let info = try await client.info()
        let oldPort = client.baseURL.port

        kill(pid_t(info.pid), SIGKILL)

        let deadline = Date().addingTimeInterval(30)
        var restarted: OpenCodeClient?
        while Date() < deadline {
            let state = await supervisor.state
            if case .running = state, let candidate = await supervisor.currentClient(),
               candidate.baseURL.port != oldPort, (try? await candidate.info()) != nil {
                restarted = candidate
                break
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        let client2 = try XCTUnwrap(restarted, "supervisor did not auto-restart within 30s")
        XCTAssertNotEqual(client2.baseURL.port, oldPort)
        let info2 = try await client2.info()
        XCTAssertNotEqual(info2.pid, info.pid)

        await supervisor.stop()
        let state = await supervisor.state
        XCTAssertEqual(state, .stopped)
    }

    func testEventStreamReceivesSessionCreated() async throws {
        let client = try await supervisor.start()
        let collector = EventCollector()
        let consumer = Task {
            do { for try await event in client.events() { await collector.append(event) } } catch {}
        }
        defer { consumer.cancel() }

        func waitFor(_ description: String, within seconds: Double, matching predicate: @escaping @Sendable (HarnessEvent) -> Bool) async throws -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if await collector.contains(where: predicate) { return true }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            return false
        }

        // Wait for the server's connect ack so subscription is registered before we act.
        let connected = try await waitFor("server.connected", within: 10) { $0.type == "server.connected" }
        XCTAssertTrue(connected, "no server.connected ack within 10s")

        let session = try await client.createSession(.init(title: "SSE probe", directory: NSTemporaryDirectory()))

        let received = try await waitFor("session.created", within: 10) { $0.type == "session.created" && $0.sessionID == session.id }
        XCTAssertTrue(received, "no session.created event within 10s")
    }

    func testPromptStreamsText() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VENICE_API_KEY"] != nil, "VENICE_API_KEY required for inference")
        let client = try await supervisor.start(veniceAPIKey: ProcessInfo.processInfo.environment["VENICE_API_KEY"])
        let session = try await client.createSession(.init(
            title: "Inference probe",
            model: HarnessModelRef(id: "z-ai-glm-5-3-flash", providerID: "venice"),
            directory: NSTemporaryDirectory()
        ))
        let stream = client.events()
        try await client.prompt(sessionID: session.id, text: "Reply with exactly: OK")

        let text = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                var accumulated = ""
                for try await event in stream {
                    guard event.sessionID == session.id else { continue }
                    if case .textDelta(_, let delta) = event.payload { accumulated += delta }
                    if case .sessionIdle = event.payload { return accumulated }
                    if case .executionFailed(let error) = event.payload { throw HarnessError.http(status: -1, message: error ?? "execution failed") }
                }
                return accumulated
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 120_000_000_000)
                throw HarnessError.readinessTimeout(seconds: 120)
            }
            let result = try await group.next() ?? ""
            group.cancelAll()
            return result
        }
        XCTAssertFalse(text.isEmpty)
        print("model replied:", text.prefix(200))
    }
}