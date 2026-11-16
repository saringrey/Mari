import Foundation

/// A source of inference. Venice is primary; OpenRouter and Ollama are alternatives.
/// All providers expose the same OpenAI-shaped chat surface so the UI is provider-agnostic.
public protocol LLMProvider: Sendable {
    var descriptor: ProviderDescriptor { get }
    func listModels() async throws -> [ModelInfo]
    func streamChat(_ request: ChatRequest) -> AsyncThrowingStream<ChatStreamEvent, Error>
    func complete(_ request: ChatRequest) async throws -> ChatCompletion
}

public struct ProviderDescriptor: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case venice, openrouter, ollama
    }

    public var kind: Kind
    public var displayName: String
    public var requiresAPIKey: Bool
    public var defaultBaseURL: URL
    public var keyHelpURL: URL?
    public var summary: String

    public var id: String { kind.rawValue }

    public init(kind: Kind, displayName: String, requiresAPIKey: Bool, defaultBaseURL: URL, keyHelpURL: URL? = nil, summary: String) {
        self.kind = kind
        self.displayName = displayName
        self.requiresAPIKey = requiresAPIKey
        self.defaultBaseURL = defaultBaseURL
        self.keyHelpURL = keyHelpURL
        self.summary = summary
    }

    public static let venice = ProviderDescriptor(
        kind: .venice,
        displayName: "Venice AI",
        requiresAPIKey: true,
        defaultBaseURL: URL(string: "https://api.venice.ai/api/v1")!,
        keyHelpURL: URL(string: "https://venice.ai/settings/api"),
        summary: "Private, uncensored inference. Primary provider."
    )

    public static let openrouter = ProviderDescriptor(
        kind: .openrouter,
        displayName: "OpenRouter",
        requiresAPIKey: true,
        defaultBaseURL: URL(string: "https://openrouter.ai/api/v1")!,
        keyHelpURL: URL(string: "https://openrouter.ai/keys"),
        summary: "Aggregated access to many hosted models (OpenAI-compatible)."
    )

    public static let ollama = ProviderDescriptor(
        kind: .ollama,
        displayName: "Ollama (local)",
        requiresAPIKey: false,
        defaultBaseURL: URL(string: "http://localhost:11434/v1")!,
        keyHelpURL: URL(string: "https://ollama.com"),
        summary: "Local models via Ollama's OpenAI-compatible endpoint. No key required."
    )

    public static let all: [ProviderDescriptor] = [.venice, .openrouter, .ollama]
}

extension ChatRequest {
    /// Venice-specific parameters must not be sent to other OpenAI-compatible providers.
    public func strippingVeniceParameters() -> ChatRequest {
        var copy = self
        copy.veniceParameters = nil
        return copy
    }
}