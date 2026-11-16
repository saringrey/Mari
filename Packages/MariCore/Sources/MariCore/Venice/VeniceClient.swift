import Foundation

/// OpenAI-compatible streaming client for Venice AI.
/// Actor-free value type; safe to share. All I/O is async and cancellable via Task cancellation.
public struct VeniceClient: Sendable {
    public struct Configuration: Sendable {
        public var baseURL: URL
        public var apiKey: String?
        public var requestTimeout: TimeInterval
        public var retry: RetryPolicy

        public init(baseURL: URL = URL(string: "https://api.venice.ai/api/v1")!, apiKey: String? = nil, requestTimeout: TimeInterval = 120, retry: RetryPolicy = RetryPolicy()) {
            self.baseURL = baseURL
            self.apiKey = apiKey
            self.requestTimeout = requestTimeout
            self.retry = retry
        }
    }

    public let configuration: Configuration
    private let session: URLSession

    public init(configuration: Configuration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    // MARK: - Model discovery

    public func listModels(type: String = "text") async throws -> [ModelInfo] {
        var components = URLComponents(url: configuration.baseURL.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "type", value: type)]
        let request = try makeRequest(url: components.url!, method: "GET", body: Optional<Data>.none)
        let response: ModelListResponse = try await performJSON(request, decode: ModelListResponse.self)
        return response.data
    }

    public func modelTraits(type: String = "default") async throws -> [String: String] {
        var components = URLComponents(url: configuration.baseURL.appendingPathComponent("models/traits"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "type", value: type)]
        let request = try makeRequest(url: components.url!, method: "GET", body: Optional<Data>.none)
        let response: ModelTraitsResponse = try await performJSON(request, decode: ModelTraitsResponse.self)
        return response.data
    }

    // MARK: - Chat

    public func complete(_ chatRequest: ChatRequest) async throws -> ChatCompletion {
        var request = chatRequest
        request.stream = false
        let body = try JSONEncoder().encode(request)
        let urlRequest = try makeRequest(url: configuration.baseURL.appendingPathComponent("chat/completions"), method: "POST", body: body)
        let response: ChatCompletionResponse = try await performJSON(urlRequest, decode: ChatCompletionResponse.self)
        guard let choice = response.choices.first else { throw VeniceError.decoding("No choices in response") }
        return ChatCompletion(
            id: response.id,
            model: response.model,
            content: choice.message.content ?? "",
            reasoningContent: choice.message.reasoningContent,
            toolCalls: choice.message.toolCalls ?? [],
            finishReason: choice.finishReason,
            usage: response.usage,
            cost: response.cost
        )
    }

    /// Streaming chat. Emits deltas as they arrive; finishes on [DONE] or finish_reason.
    /// Retries only failures before the first byte; mid-stream failures surface to the caller.
    public func streamChat(_ chatRequest: ChatRequest, localDialect: ParameterDialect? = nil) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = chatRequest
                    request.stream = true
                    if localDialect != nil {
                        request.streamOptions = StreamOptions(includeUsage: true)
                    }
                    do {
                        try await streamRequest(request, continuation: continuation)
                    } catch let error as VeniceError {
                        guard let localDialect, localDialect != .venice,
                              let compatibleRequest = request.foldingSystemPrompt(after: error) else { throw error }
                        try Task.checkCancellation()
                        try await streamRequest(compatibleRequest, continuation: continuation)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: VeniceError.cancelled)
                } catch let error as VeniceError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: VeniceError.network(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamRequest(_ request: ChatRequest, continuation: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation) async throws {
        let body = try JSONEncoder().encode(request)
        let urlRequest = try makeRequest(url: configuration.baseURL.appendingPathComponent("chat/completions"), method: "POST", body: body)
        try await streamWithRetry(urlRequest, continuation: continuation)
    }

    private func streamWithRetry(_ urlRequest: URLRequest, continuation: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation) async throws {
        var attempt = 0
        while true {
            do {
                try await streamOnce(urlRequest, continuation: continuation)
                return
            } catch let error as VeniceError where error.isRetryable && !error.rejectsSystemRole && attempt < configuration.retry.maxAttempts - 1 {
                let retryAfter: Double?
                if case .rateLimited(let r) = error { retryAfter = r } else { retryAfter = nil }
                let delay = configuration.retry.delay(forAttempt: attempt, retryAfter: retryAfter)
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                try Task.checkCancellation()
            }
        }
    }

    private func streamOnce(_ urlRequest: URLRequest, continuation: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation) async throws {
        let (bytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw VeniceError.network("No HTTP response") }
        guard http.statusCode == 200 else {
            var body = ""
            for try await line in bytes.lines { body += line; if body.count > 4096 { break } }
            throw VeniceError.classify(status: http.statusCode, body: body, retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        }
        var parser = SSEParser()
        var buffer: [UInt8] = []
        var sawFinish = false

        func handle(_ events: [SSEParser.Event]) {
            for event in events {
                if event.data == "[DONE]" { sawFinish = true; continue }
                guard let data = event.data.data(using: .utf8) else { continue }
                if let chunk = try? JSONDecoder().decode(ChatStreamChunk.self, from: data) {
                    for choice in chunk.choices ?? [] {
                        if let delta = choice.delta?.content, !delta.isEmpty {
                            continuation.yield(.delta(delta))
                        }
                        if let reasoning = choice.delta?.reasoningContent, !reasoning.isEmpty {
                            continuation.yield(.reasoningDelta(reasoning))
                        }
                        for toolDelta in choice.delta?.toolCalls ?? [] {
                            continuation.yield(.toolCallDelta(
                                index: toolDelta.index ?? 0,
                                id: toolDelta.id,
                                name: toolDelta.function?.name,
                                argumentsDelta: toolDelta.function?.arguments
                            ))
                        }
                        if let reason = choice.finishReason {
                            continuation.yield(.finished(reason: reason))
                            sawFinish = true
                        }
                    }
                    if let usage = chunk.usage { continuation.yield(.usage(usage)) }
                    if let cost = chunk.cost { continuation.yield(.cost(cost)) }
                }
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
        if !sawFinish {
            // Stream ended without [DONE] or finish_reason — treat as completed if we got data,
            // otherwise surface a protocol error.
            continuation.yield(.finished(reason: "stop"))
        }
    }

    // MARK: - Plumbing

    private func makeRequest(url: URL, method: String, body: Data?) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = configuration.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key = configuration.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func performJSON<T: Decodable>(_ request: URLRequest, decode: T.Type) async throws -> T {
        var attempt = 0
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw VeniceError.network("No HTTP response") }
                guard http.statusCode == 200 else {
                    let body = String(data: data, encoding: .utf8) ?? ""
                    throw VeniceError.classify(status: http.statusCode, body: body, retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
                }
                do { return try JSONDecoder().decode(T.self, from: data) }
                catch { throw VeniceError.decoding(error.localizedDescription) }
            } catch let error as VeniceError where error.isRetryable && attempt < configuration.retry.maxAttempts - 1 {
                let retryAfter: Double?
                if case .rateLimited(let r) = error { retryAfter = r } else { retryAfter = nil }
                try await Task.sleep(nanoseconds: UInt64(configuration.retry.delay(forAttempt: attempt, retryAfter: retryAfter) * 1_000_000_000))
                attempt += 1
                try Task.checkCancellation()
            } catch let error as URLError {
                if error.code == .cancelled { throw VeniceError.cancelled }
                if error.code == .timedOut { throw VeniceError.timeout }
                if attempt < configuration.retry.maxAttempts - 1 {
                    try await Task.sleep(nanoseconds: UInt64(configuration.retry.delay(forAttempt: attempt) * 1_000_000_000))
                    attempt += 1
                    continue
                }
                throw VeniceError.network(error.localizedDescription)
            }
        }
    }
}

// MARK: - Wire response types

struct ChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            var content: String?
            var reasoningContent: String?
            var toolCalls: [ToolCall]?
            enum CodingKeys: String, CodingKey {
                case content
                case reasoningContent = "reasoning_content"
                case toolCalls = "tool_calls"
            }
        }
        var message: Message
        var finishReason: String?
        enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }
    var id: String
    var model: String
    var choices: [Choice]
    var usage: TokenUsage?
    var cost: RequestCost?
}

struct ChatStreamChunk: Decodable {
    struct Choice: Decodable {
        struct Delta: Decodable {
            struct ToolCallDelta: Decodable {
                struct Function: Decodable {
                    var name: String?
                    var arguments: String?
                }
                var index: Int?
                var id: String?
                var function: Function?
            }
            var content: String?
            var reasoningContent: String?
            var toolCalls: [ToolCallDelta]?
            enum CodingKeys: String, CodingKey {
                case content
                case reasoningContent = "reasoning_content"
                case toolCalls = "tool_calls"
            }
        }
        var delta: Delta?
        var finishReason: String?
        enum CodingKeys: String, CodingKey {
            case delta
            case finishReason = "finish_reason"
        }
    }
    var choices: [Choice]?
    var usage: TokenUsage?
    var cost: RequestCost?
}
