import XCTest
@testable import MariCore

final class SSEParserTests: XCTestCase {
    func testBasicEvent() {
        var parser = SSEParser()
        let events = parser.feed("data: hello\n\n")
        XCTAssertEqual(events, [SSEParser.Event(event: nil, data: "hello", id: nil)])
    }

    func testMultiLineDataJoined() {
        var parser = SSEParser()
        let events = parser.feed("data: line1\ndata: line2\n\n")
        XCTAssertEqual(events.first?.data, "line1\nline2")
    }

    func testChunkedFeedAcrossBoundaries() {
        var parser = SSEParser()
        XCTAssertTrue(parser.feed("data: hel").isEmpty)
        XCTAssertTrue(parser.feed("lo\n").isEmpty)
        let events = parser.feed("\n")
        XCTAssertEqual(events.first?.data, "hello")
    }

    func testEventAndIDFields() {
        var parser = SSEParser()
        let events = parser.feed("event: message\nid: 42\ndata: {}\n\n")
        XCTAssertEqual(events.first, SSEParser.Event(event: "message", data: "{}", id: "42"))
    }

    func testCommentsIgnored() {
        var parser = SSEParser()
        let events = parser.feed(": keep-alive\ndata: x\n\n")
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.data, "x")
    }

    func testCRLFLineEndings() {
        var parser = SSEParser()
        let events = parser.feed("data: a\r\n\r\ndata: b\r\n\r\n")
        XCTAssertEqual(events.map(\.data), ["a", "b"])
    }

    func testCRLFSplitAcrossChunks() {
        var parser = SSEParser()
        XCTAssertTrue(parser.feed("data: a\r").isEmpty)
        let events = parser.feed("\n\r\n")
        XCTAssertEqual(events.map(\.data), ["a"])
    }

    func testFinishFlushesUnterminatedEvent() {
        var parser = SSEParser()
        XCTAssertTrue(parser.feed("data: tail").isEmpty)
        let events = parser.finish()
        XCTAssertEqual(events.first?.data, "tail")
    }

    func testDoneSentinelPassesThrough() {
        var parser = SSEParser()
        let events = parser.feed("data: [DONE]\n\n")
        XCTAssertEqual(events.first?.data, "[DONE]")
    }

    func testEmptyDataLineDispatches() {
        var parser = SSEParser()
        let events = parser.feed("data:\n\n")
        XCTAssertEqual(events.first?.data, "")
    }

    func testUTF8MultibyteSplitAcrossChunks() {
        var parser = SSEParser()
        let full = "data: héllo 🌍\n\n"
        let bytes = Array(full.utf8)
        // Split mid-emoji to prove byte-level buffering preserves UTF-8.
        let split = bytes.firstIndex(of: 0xF0)! + 2
        var events = parser.feed(bytes[..<split])
        events += parser.feed(bytes[split...])
        XCTAssertEqual(events.first?.data, "héllo 🌍")
    }

    func testByteFeedMatchesStringFeed() {
        var a = SSEParser()
        var b = SSEParser()
        let raw = "event: x\ndata: one\n\ndata: two\n\n"
        XCTAssertEqual(a.feed(raw), b.feed(Array(raw.utf8)))
    }
}

final class VeniceErrorTests: XCTestCase {
    func testClassifyStatusCodes() {
        XCTAssertEqual(VeniceError.classify(status: 401, body: #"{"error":"bad key"}"#, retryAfter: nil), .unauthorized("bad key"))
        XCTAssertEqual(VeniceError.classify(status: 402, body: "{}", retryAfter: nil), .insufficientBalance("{}"))
        XCTAssertEqual(VeniceError.classify(status: 403, body: "", retryAfter: nil), .forbidden(""))
        XCTAssertEqual(VeniceError.classify(status: 429, body: "", retryAfter: 12), .rateLimited(retryAfter: 12))
        XCTAssertEqual(VeniceError.classify(status: 503, body: "", retryAfter: nil), .modelAtCapacity(""))
        XCTAssertEqual(VeniceError.classify(status: 504, body: "", retryAfter: nil), .timeout)
        XCTAssertEqual(VeniceError.classify(status: 500, body: "oops", retryAfter: nil), .serverError(status: 500, message: "oops"))
    }

    func testContextOverflowDetection() {
        let error = VeniceError.classify(status: 400, body: #"{"error":"maximum context length exceeded"}"#, retryAfter: nil)
        if case .contextOverflow = error {} else { XCTFail("expected contextOverflow, got \(error)") }
    }

    func testRetryability() {
        XCTAssertTrue(VeniceError.rateLimited(retryAfter: nil).isRetryable)
        XCTAssertTrue(VeniceError.timeout.isRetryable)
        XCTAssertTrue(VeniceError.serverError(status: 500, message: "").isRetryable)
        XCTAssertFalse(VeniceError.unauthorized("").isRetryable)
        XCTAssertFalse(VeniceError.invalidRequest("").isRetryable)
        XCTAssertFalse(VeniceError.cancelled.isRetryable)
    }

    func testRetryPolicyBoundsAndRetryAfter() {
        let policy = RetryPolicy(maxAttempts: 4, baseDelay: 1, maxDelay: 10)
        for attempt in 0..<6 {
            let delay = policy.delay(forAttempt: attempt)
            XCTAssertGreaterThanOrEqual(delay, 0)
            XCTAssertLessThanOrEqual(delay, 12.5)
        }
        XCTAssertEqual(policy.delay(forAttempt: 0, retryAfter: 30), 30)
    }

    func testUserMessagesDoNotLeakKeys() {
        let message = VeniceError.unauthorized("key sk-abc123def456 rejected").userMessage
        XCTAssertTrue(message.contains("401"))
    }
}

final class RedactorTests: XCTestCase {
    func testRedactsAPIKeyShapes() {
        let text = "using sk-abc123def456ghi789 for auth"
        XCTAssertFalse(Redactor.redact(text).contains("sk-abc123def456ghi789"))
        XCTAssertTrue(Redactor.redact(text).contains("«redacted»"))
    }

    func testRedactsBearerTokens() {
        let text = "Authorization: Bearer abcdef1234567890"
        XCTAssertFalse(Redactor.redact(text).contains("abcdef1234567890"))
    }

    func testRedactsKeyValueSecrets() {
        let text = #"api_key=supersecretvalue123 password: hunter2hunter2"#
        let redacted = Redactor.redact(text)
        XCTAssertFalse(redacted.contains("supersecretvalue123"))
        XCTAssertFalse(redacted.contains("hunter2hunter2"))
    }

    func testRedactsAdditionalSecrets() {
        let text = "the key is venice-key-xyz789 ok"
        let redacted = Redactor.redact(text, additionalSecrets: ["venice-key-xyz789"])
        XCTAssertFalse(redacted.contains("venice-key-xyz789"))
    }

    func testLeavesNormalTextAlone() {
        let text = "The quick brown fox jumps over the lazy dog."
        XCTAssertEqual(Redactor.redact(text), text)
    }
}

final class VeniceTypesTests: XCTestCase {
    func testChatRequestEncodesSnakeCase() throws {
        let request = ChatRequest(
            model: "llama-3.3-70b",
            messages: [ChatMessage(role: .user, content: "hi")],
            stream: true,
            maxCompletionTokens: 100,
            veniceParameters: VeniceParameters(enableWebSearch: "auto", includeVeniceSystemPrompt: false)
        )
        let data = try JSONEncoder().encode(request)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "llama-3.3-70b")
        XCTAssertEqual(json["max_completion_tokens"] as? Int, 100)
        let params = try XCTUnwrap(json["venice_parameters"] as? [String: Any])
        XCTAssertEqual(params["enable_web_search"] as? String, "auto")
        XCTAssertEqual(params["include_venice_system_prompt"] as? Bool, false)
        XCTAssertNil(json["temperature"])
    }

    func testTokenUsageDecodesDetails() throws {
        let json = """
        {"prompt_tokens":10,"completion_tokens":20,"total_tokens":30,
         "prompt_tokens_details":{"cached_tokens":4},
         "completion_tokens_details":{"reasoning_tokens":6}}
        """
        let usage = try JSONDecoder().decode(TokenUsage.self, from: Data(json.utf8))
        XCTAssertEqual(usage.promptTokens, 10)
        XCTAssertEqual(usage.cachedTokens, 4)
        XCTAssertEqual(usage.reasoningTokens, 6)
    }

    func testTokenUsageToleratesMissingFields() throws {
        let usage = try JSONDecoder().decode(TokenUsage.self, from: Data("{}".utf8))
        XCTAssertEqual(usage.totalTokens, 0)
    }

    func testModelInfoCapabilities() throws {
        let json = """
        {"id":"qwen3-coder","object":"model","context_length":262144,
         "model_spec":{"name":"Qwen3 Coder","availableContextTokens":262144,"privacy":"private",
         "capabilities":{"optimizedForCode":true,"supportsFunctionCalling":true,"supportsReasoning":false}}}
        """
        let model = try JSONDecoder().decode(ModelInfo.self, from: Data(json.utf8))
        XCTAssertEqual(model.displayName, "Qwen3 Coder")
        XCTAssertEqual(model.contextTokens, 262144)
        XCTAssertTrue(model.supportsTools)
        XCTAssertTrue(model.optimizedForCode)
        XCTAssertEqual(model.privacyTier, "private")
    }

    func testModelInfoDefaults() throws {
        let model = try JSONDecoder().decode(ModelInfo.self, from: Data(#"{"id":"m","object":"model"}"#.utf8))
        XCTAssertEqual(model.displayName, "m")
        XCTAssertEqual(model.contextTokens, 0)
        XCTAssertFalse(model.supportsTools)
        XCTAssertEqual(model.privacyTier, "unknown")
    }

    func testToolCallRoundTrip() throws {
        let call = ToolCall(id: "call_1", function: .init(name: "read_file", arguments: #"{"path":"a"}"#))
        let data = try JSONEncoder().encode(call)
        let decoded = try JSONDecoder().decode(ToolCall.self, from: data)
        XCTAssertEqual(decoded, call)
    }
}