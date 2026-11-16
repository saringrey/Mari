import Foundation

// MARK: - Chat domain types (OpenAI-compatible, Venice extensions)

public struct ChatMessage: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable {
        case system, user, assistant, tool
    }
    public var role: Role
    public var content: String?
    public var toolCalls: [ToolCall]?
    public var toolCallID: String?
    public var name: String?

    public init(role: Role, content: String? = nil, toolCalls: [ToolCall]? = nil, toolCallID: String? = nil, name: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case role, content, name
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
    }
}

public struct ToolCall: Codable, Sendable, Equatable {
    public struct Function: Codable, Sendable, Equatable {
        public var name: String
        public var arguments: String
        public init(name: String, arguments: String) {
            self.name = name
            self.arguments = arguments
        }
    }
    public var id: String
    public var type: String
    public var function: Function
    public var index: Int?

    public init(id: String, type: String = "function", function: Function, index: Int? = nil) {
        self.id = id
        self.type = type
        self.function = function
        self.index = index
    }
}

public struct ToolDefinition: Codable, Sendable, Equatable {
    public struct Function: Codable, Sendable, Equatable {
        public var name: String
        public var description: String?
        public var parameters: JSONValue?
        public init(name: String, description: String? = nil, parameters: JSONValue? = nil) {
            self.name = name
            self.description = description
            self.parameters = parameters
        }
    }
    public var type: String
    public var function: Function
    public init(function: Function) {
        self.type = "function"
        self.function = function
    }
}

public struct VeniceParameters: Codable, Sendable, Equatable {
    public var enableWebSearch: String?
    public var enableWebCitations: Bool?
    public var enableWebScraping: Bool?
    public var characterSlug: String?
    public var includeVeniceSystemPrompt: Bool?
    public var disableThinking: Bool?
    public var stripThinkingResponse: Bool?
    public var enableE2EE: Bool?

    public init(enableWebSearch: String? = nil, enableWebCitations: Bool? = nil, enableWebScraping: Bool? = nil, characterSlug: String? = nil, includeVeniceSystemPrompt: Bool? = nil, disableThinking: Bool? = nil, stripThinkingResponse: Bool? = nil, enableE2EE: Bool? = nil) {
        self.enableWebSearch = enableWebSearch
        self.enableWebCitations = enableWebCitations
        self.enableWebScraping = enableWebScraping
        self.characterSlug = characterSlug
        self.includeVeniceSystemPrompt = includeVeniceSystemPrompt
        self.disableThinking = disableThinking
        self.stripThinkingResponse = stripThinkingResponse
        self.enableE2EE = enableE2EE
    }

    enum CodingKeys: String, CodingKey {
        case enableWebSearch = "enable_web_search"
        case enableWebCitations = "enable_web_citations"
        case enableWebScraping = "enable_web_scraping"
        case characterSlug = "character_slug"
        case includeVeniceSystemPrompt = "include_venice_system_prompt"
        case disableThinking = "disable_thinking"
        case stripThinkingResponse = "strip_thinking_response"
        case enableE2EE = "enable_e2ee"
    }
}

public struct ChatRequest: Sendable, Equatable {
    public var model: String
    public var messages: [ChatMessage]
    public var stream: Bool
    public var temperature: Double?
    public var topP: Double?
    public var maxCompletionTokens: Int?
    public var tools: [ToolDefinition]?
    public var toolChoice: String?
    public var veniceParameters: VeniceParameters?
    public var reasoningEffort: String?
    public var responseFormat: JSONValue?
    public var stop: [String]?
    // Sampling controls. Which ones a server honours depends on the provider, so they are
    // set through `GenerationParameters.apply(to:dialect:)` rather than by hand.
    public var topK: Int?
    public var minP: Double?
    /// Venice and MLX spelling.
    public var repetitionPenalty: Double?
    /// llama.cpp spelling.
    public var repeatPenalty: Double?
    public var frequencyPenalty: Double?
    public var presencePenalty: Double?
    public var seed: Int?
    /// Older OpenAI field still required by llama.cpp, MLX and Ollama.
    public var maxTokens: Int?
    /// OpenAI-style streaming options (e.g. include_usage). Only meaningful when `stream` is true.
    public var streamOptions: StreamOptions?

    public init(model: String, messages: [ChatMessage], stream: Bool = true, temperature: Double? = nil, topP: Double? = nil, maxCompletionTokens: Int? = nil, tools: [ToolDefinition]? = nil, toolChoice: String? = nil, veniceParameters: VeniceParameters? = nil, reasoningEffort: String? = nil, responseFormat: JSONValue? = nil, stop: [String]? = nil, streamOptions: StreamOptions? = nil) {
        self.model = model
        self.messages = messages
        self.stream = stream
        self.temperature = temperature
        self.topP = topP
        self.maxCompletionTokens = maxCompletionTokens
        self.tools = tools
        self.toolChoice = toolChoice
        self.veniceParameters = veniceParameters
        self.reasoningEffort = reasoningEffort
        self.responseFormat = responseFormat
        self.stop = stop
        self.streamOptions = streamOptions
    }
}

public struct StreamOptions: Codable, Sendable, Equatable {
    public var includeUsage: Bool?
    public init(includeUsage: Bool? = nil) {
        self.includeUsage = includeUsage
    }
    enum CodingKeys: String, CodingKey {
        case includeUsage = "include_usage"
    }
}

extension ChatRequest: Encodable {
    enum CodingKeys: String, CodingKey {
        case model, messages, stream, temperature, tools, stop
        case topP = "top_p"
        case maxCompletionTokens = "max_completion_tokens"
        case toolChoice = "tool_choice"
        case veniceParameters = "venice_parameters"
        case reasoningEffort = "reasoning_effort"
        case responseFormat = "response_format"
        case topK = "top_k"
        case minP = "min_p"
        case repetitionPenalty = "repetition_penalty"
        case repeatPenalty = "repeat_penalty"
        case frequencyPenalty = "frequency_penalty"
        case presencePenalty = "presence_penalty"
        case seed
        case maxTokens = "max_tokens"
        case streamOptions = "stream_options"
    }
}

// MARK: - Responses

public struct TokenUsage: Codable, Sendable, Equatable {
    public var promptTokens: Int
    public var completionTokens: Int
    public var totalTokens: Int
    public var cachedTokens: Int?
    public var reasoningTokens: Int?

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
        case promptTokensDetails = "prompt_tokens_details"
        case completionTokensDetails = "completion_tokens_details"
    }

    public init(promptTokens: Int = 0, completionTokens: Int = 0, totalTokens: Int = 0, cachedTokens: Int? = nil, reasoningTokens: Int? = nil) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.cachedTokens = cachedTokens
        self.reasoningTokens = reasoningTokens
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        promptTokens = try c.decodeIfPresent(Int.self, forKey: .promptTokens) ?? 0
        completionTokens = try c.decodeIfPresent(Int.self, forKey: .completionTokens) ?? 0
        totalTokens = try c.decodeIfPresent(Int.self, forKey: .totalTokens) ?? 0
        struct PromptDetails: Decodable { var cached_tokens: Int? }
        struct CompletionDetails: Decodable { var reasoning_tokens: Int? }
        cachedTokens = try c.decodeIfPresent(PromptDetails.self, forKey: .promptTokensDetails)?.cached_tokens
        reasoningTokens = try c.decodeIfPresent(CompletionDetails.self, forKey: .completionTokensDetails)?.reasoning_tokens
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(promptTokens, forKey: .promptTokens)
        try c.encode(completionTokens, forKey: .completionTokens)
        try c.encode(totalTokens, forKey: .totalTokens)
    }
}

public struct RequestCost: Codable, Sendable, Equatable {
    public var usd: Double
    public var diem: Double
    public init(usd: Double = 0, diem: Double = 0) {
        self.usd = usd
        self.diem = diem
    }
}

public struct ChatCompletion: Sendable, Equatable {
    public var id: String
    public var model: String
    public var content: String
    public var reasoningContent: String?
    public var toolCalls: [ToolCall]
    public var finishReason: String?
    public var usage: TokenUsage?
    public var cost: RequestCost?
}

public enum ChatStreamEvent: Sendable, Equatable {
    case delta(String)
    case reasoningDelta(String)
    case toolCallDelta(index: Int, id: String?, name: String?, argumentsDelta: String?)
    case usage(TokenUsage)
    case cost(RequestCost)
    case finished(reason: String?)
}

// MARK: - Model catalog

public struct ModelCapabilities: Codable, Sendable, Equatable {
    public var optimizedForCode: Bool?
    public var supportsFunctionCalling: Bool?
    public var supportsReasoning: Bool?
    public var supportsReasoningEffort: Bool?
    public var reasoningEffortOptions: [String]?
    public var supportsResponseSchema: Bool?
    public var supportsVision: Bool?
    public var supportsWebSearch: Bool?
    public var supportsE2EE: Bool?
    public var supportsAudioInput: Bool?
    public var supportsVideoInput: Bool?
}

public struct ModelPricing: Codable, Sendable, Equatable {
    public struct Rate: Codable, Sendable, Equatable {
        public var usd: Double?
        public var diem: Double?
    }
    public var input: Rate?
    public var output: Rate?
}

public struct ModelSpec: Codable, Sendable, Equatable {
    public var availableContextTokens: Int?
    public var maxCompletionTokens: Int?
    public var privacy: String?
    public var capabilities: ModelCapabilities?
    public var pricing: ModelPricing?
    public var name: String?
    public var description: String?
    public var offline: Bool?
    public var beta: Bool?
}

public struct ModelInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var created: Double?
    public var contextLength: Int?
    public var modelSpec: ModelSpec?

    enum CodingKeys: String, CodingKey {
        case id, created
        case contextLength = "context_length"
        case modelSpec = "model_spec"
    }

    public var displayName: String { modelSpec?.name ?? id }
    public var contextTokens: Int { modelSpec?.availableContextTokens ?? contextLength ?? 0 }
    public var supportsTools: Bool { modelSpec?.capabilities?.supportsFunctionCalling ?? false }
    public var optimizedForCode: Bool { modelSpec?.capabilities?.optimizedForCode ?? false }
    public var privacyTier: String { modelSpec?.privacy ?? "unknown" }
}

public struct ModelListResponse: Codable, Sendable {
    public var data: [ModelInfo]
    public var object: String
    public var type: String?
}

public struct ModelTraitsResponse: Codable, Sendable {
    public var data: [String: String]
}

// MARK: - JSON value (for tool schemas / response_format)

public enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }
}