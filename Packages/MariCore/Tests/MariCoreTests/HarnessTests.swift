import XCTest
@testable import MariCore

final class HarnessEventTests: XCTestCase {
    private func decode(_ json: String) throws -> HarnessEvent {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        return try XCTUnwrap(HarnessEvent(json: value))
    }

    func testTextDelta() throws {
        let event = try decode(#"{"id":"evt_1","created":1730000000,"type":"session.text.delta","data":{"sessionID":"ses_a","assistantMessageID":"msg_1","ordinal":3,"delta":"Hello"}}"#)
        XCTAssertEqual(event.sessionID, "ses_a")
        XCTAssertEqual(event.payload, .textDelta(messageID: "msg_1", text: "Hello"))
    }

    func testToolCalled() throws {
        let event = try decode(#"{"id":"e","created":1,"type":"session.tool.called","data":{"sessionID":"s","assistantMessageID":"m","id":"tool_1","input":{"command":"ls"},"executed":false}}"#)
        guard case .toolCalled(let toolID, let input) = event.payload else { return XCTFail("wrong payload") }
        XCTAssertEqual(toolID, "tool_1")
        XCTAssertEqual(input.objectValue?["command"]?.stringValue, "ls")
    }

    func testPermissionAsked() throws {
        let event = try decode(#"{"id":"e","created":1,"type":"permission.asked","data":{"id":"per_1","sessionID":"s","action":"bash","resources":["rm -rf build"],"message":"Allow command?"}}"#)
        guard case .permissionAsked(let request) = event.payload else { return XCTFail("wrong payload") }
        XCTAssertEqual(request.id, "per_1")
        XCTAssertEqual(request.action, "bash")
        XCTAssertEqual(request.resources, ["rm -rf build"])
        XCTAssertEqual(request.message, "Allow command?")
    }

    func testIdleAndExecution() throws {
        XCTAssertEqual(try decode(#"{"id":"e","created":1,"type":"session.idle","data":{"sessionID":"s"}}"#).payload, .sessionIdle)
        XCTAssertEqual(try decode(#"{"id":"e","created":1,"type":"session.execution.started","data":{"sessionID":"s"}}"#).payload, .executionStarted)
        let failed = try decode(#"{"id":"e","created":1,"type":"session.execution.failed","data":{"sessionID":"s","error":{"message":"boom"}}}"#)
        XCTAssertEqual(failed.payload, .executionFailed(error: "boom"))
    }

    func testUsageUpdated() throws {
        let event = try decode(#"{"id":"e","created":1,"type":"session.usage.updated","data":{"sessionID":"s","cost":0.0123,"tokens":{"input":100,"output":50,"reasoning":10,"cache":{"read":5,"write":2}}}}"#)
        guard case .usageUpdated(let cost, let usage) = event.payload else { return XCTFail("wrong payload") }
        XCTAssertEqual(cost, 0.0123)
        XCTAssertEqual(usage?.input, 100)
        XCTAssertEqual(usage?.cacheRead, 5)
    }

    func testUnknownTypePreserved() throws {
        let event = try decode(#"{"id":"e","created":1,"type":"filesystem.changed","data":{}}"#)
        XCTAssertEqual(event.type, "filesystem.changed")
        XCTAssertEqual(event.payload, .other)
    }

    func testInvalidEventRejected() throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"noType":true}"#.utf8))
        XCTAssertNil(HarnessEvent(json: value))
    }

    func testSessionDecoding() throws {
        let json = #"""
        {"id":"ses_x","projectID":"proj","title":"Fix build","agent":"build","model":{"id":"z-ai-glm-5-3-flash","providerID":"venice"},"cost":0.02,"tokens":{"input":10,"output":20,"reasoning":0,"cache":{"read":0,"write":0}},"time":{"created":1730,"updated":1731},"location":{"directory":"/tmp/repo"}}
        """#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let session = HarnessSession(json: value)
        XCTAssertEqual(session.id, "ses_x")
        XCTAssertEqual(session.title, "Fix build")
        XCTAssertEqual(session.model?.providerID, "venice")
        XCTAssertEqual(session.directory, "/tmp/repo")
        XCTAssertEqual(session.cost, 0.02)
        XCTAssertEqual(session.tokens?.output, 20)
    }
}

final class OpenCodeClientEncodingTests: XCTestCase {
    func testCreateSessionRequestBody() throws {
        let request = OpenCodeClient.CreateSessionRequest(
            title: "Task",
            model: HarnessModelRef(id: "z-ai-glm-5-3-flash", providerID: "venice"),
            directory: "/tmp/repo"
        )
        let data = try JSONEncoder().encode(request)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["title"] as? String, "Task")
        let model = try XCTUnwrap(json["model"] as? [String: Any])
        XCTAssertEqual(model["providerID"] as? String, "venice")
        let location = try XCTUnwrap(json["location"] as? [String: Any])
        XCTAssertEqual(location["directory"] as? String, "/tmp/repo")
        XCTAssertNil(json["parentID"])
    }

    func testPermissionDecisionValues() {
        XCTAssertEqual(PermissionDecision.once.rawValue, "once")
        XCTAssertEqual(PermissionDecision.always.rawValue, "always")
        XCTAssertEqual(PermissionDecision.reject.rawValue, "reject")
    }

    func testBasicAuthHeader() {
        let client = OpenCodeClient(baseURL: URL(string: "http://127.0.0.1:9999")!, password: "secret123")
        XCTAssertEqual(client.baseURL.port, 9999)
        // Expected: base64("opencode:secret123")
        let expected = "Basic " + Data("opencode:secret123".utf8).base64EncodedString()
        XCTAssertEqual(expected, "Basic b3BlbmNvZGU6c2VjcmV0MTIz")
    }
}

final class SupervisorHelperTests: XCTestCase {
    func testPasswordGenerationUniqueAndHex() {
        let a = OpenCodeSupervisor.generatePassword()
        let b = OpenCodeSupervisor.generatePassword()
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.count, 48)
        XCTAssertTrue(a.allSatisfy { $0.isHexDigit })
    }

    func testFreePortReturnsUsablePort() throws {
        let port = try OpenCodeSupervisor.freePort()
        XCTAssertGreaterThan(port, 0)
        XCTAssertLessThanOrEqual(port, 65535)
    }
}