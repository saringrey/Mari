import Foundation

// VeniceClient is a generic OpenAI-compatible client (its Configuration accepts any
// baseURL). The alternative providers reuse its proven streaming engine, stripping
// Venice-only parameters so they are never sent to non-Venice endpoints.

// MARK: - Venice (primary)

public struct VeniceProvider: LLMProvider {
    public let descriptor = ProviderDescriptor.venice
    private let client: VeniceClient

    public init(apiKey: String?, baseURL: URL = ProviderDescriptor.venice.defaultBaseURL, session: URLSession = .shared) {
        client = VeniceClient(configuration: .init(baseURL: baseURL, apiKey: apiKey), session: session)
    }

    public func listModels() async throws -> [ModelInfo] {
        try await client.listModels(type: "text")
    }

    public func streamChat(_ request: ChatRequest) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        client.streamChat(request)
    }

    public func complete(_ request: ChatRequest) async throws -> ChatCompletion {
        try await client.complete(request)
    }
}

// MARK: - OpenRouter (OpenAI-compatible aggregator)

public struct OpenRouterProvider: LLMProvider {
    public let descriptor = ProviderDescriptor.openrouter
    private let client: VeniceClient
    private let session: URLSession
    private let baseURL: URL
    private let apiKey: String?

    public init(apiKey: String?, baseURL: URL = ProviderDescriptor.openrouter.defaultBaseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session
        client = VeniceClient(configuration: .init(baseURL: baseURL, apiKey: apiKey), session: session)
    }

    public func listModels() async throws -> [ModelInfo] {
        var request = URLRequest(url: baseURL.appendingPathComponent("models"))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let apiKey, !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw VeniceError.network("No HTTP response") }
        guard http.statusCode == 200 else {
            throw VeniceError.classify(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "", retryAfter: nil)
        }
        return try Self.mapModels(data)
    }

    public func streamChat(_ request: ChatRequest) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        client.streamChat(request.strippingVeniceParameters())
    }

    public func complete(_ request: ChatRequest) async throws -> ChatCompletion {
        try await client.complete(request.strippingVeniceParameters())
    }

    // MARK: Model mapping (OpenRouter catalog → ModelInfo)

    struct OpenRouterModel: Decodable {
        struct Architecture: Decodable { var input_modalities: [String]? }
        var id: String
        var name: String?
        var description: String?
        var context_length: Int?
        var created: Double?
        var supported_parameters: [String]?
        var architecture: Architecture?
    }
    struct OpenRouterModelList: Decodable { var data: [OpenRouterModel] }

    private static let emptyCapabilities = try! JSONDecoder().decode(ModelCapabilities.self, from: Data("{}".utf8))
    private static let emptySpec = try! JSONDecoder().decode(ModelSpec.self, from: Data("{}".utf8))

    static func mapModels(_ data: Data) throws -> [ModelInfo] {
        let list: OpenRouterModelList
        do { list = try JSONDecoder().decode(OpenRouterModelList.self, from: data) }
        catch { throw VeniceError.decoding(error.localizedDescription) }
        return list.data.map { model in
            var capabilities = emptyCapabilities
            capabilities.supportsFunctionCalling = model.supported_parameters?.contains("tools") ?? false
            capabilities.supportsVision = model.architecture?.input_modalities?.contains("image") ?? false
            var spec = emptySpec
            spec.name = model.name
            spec.description = model.description
            spec.availableContextTokens = model.context_length
            spec.capabilities = capabilities
            spec.offline = false
            return ModelInfo(id: model.id, created: model.created, contextLength: model.context_length, modelSpec: spec)
        }
    }
}

// MARK: - Ollama (local, OpenAI-compatible /v1 endpoint)

public struct OllamaProvider: LLMProvider {
    public let descriptor = ProviderDescriptor.ollama
    private let client: VeniceClient

    /// `baseURL` should point at Ollama's OpenAI-compatible root, e.g. http://localhost:11434/v1.
    public init(baseURL: URL = ProviderDescriptor.ollama.defaultBaseURL, session: URLSession = .shared) {
        client = VeniceClient(configuration: .init(baseURL: baseURL, apiKey: nil), session: session)
    }

    public func listModels() async throws -> [ModelInfo] {
        try await client.listModels(type: "text")
    }

    public func streamChat(_ request: ChatRequest) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        client.streamChat(request.strippingVeniceParameters())
    }

    public func complete(_ request: ChatRequest) async throws -> ChatCompletion {
        try await client.complete(request.strippingVeniceParameters())
    }
}