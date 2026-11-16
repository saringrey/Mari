import Foundation

/// Which server a request is going to. Each one accepts a different set of sampling fields.
public enum ParameterDialect: String, Sendable, Codable, CaseIterable {
    case venice, llamaCpp, mlx, ollama

    public init(runtime: LocalModel.Runtime) {
        switch runtime {
        case .ollama: self = .ollama
        case .llamaCpp: self = .llamaCpp
        case .mlx: self = .mlx
        }
    }

    public var displayName: String {
        switch self {
        case .venice: return "Venice"
        case .llamaCpp: return "llama.cpp"
        case .mlx: return "MLX"
        case .ollama: return "Ollama"
        }
    }

    public func supports(_ key: SamplingKey) -> Bool {
        switch self {
        case .venice, .llamaCpp:
            return true
        case .mlx:
            return key != .frequencyPenalty && key != .presencePenalty
        case .ollama:
            // Ollama's OpenAI-compatible endpoint ignores these three.
            return key != .topK && key != .minP && key != .repeatPenalty
        }
    }
}

/// Settings that shape each reply.
public enum SamplingKey: String, Sendable, Codable, CaseIterable {
    case temperature, topP, topK, minP, repeatPenalty, frequencyPenalty, presencePenalty, maxTokens, seed
}

/// Settings fixed at the moment a local model is loaded.
public enum LoadKey: String, Sendable, Codable, CaseIterable {
    case contextLength, gpuLayers, keepAliveMinutes

    public func applies(to runtime: LocalModel.Runtime) -> Bool {
        switch self {
        case .contextLength: return runtime != .mlx
        case .gpuLayers: return runtime == .llamaCpp
        case .keepAliveMinutes: return runtime == .ollama
        }
    }
}

/// Everything the editor needs to draw one setting: its name, the hint shown on hover,
/// the range it can take and a sensible starting value.
public struct ParameterSpec: Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    /// Plain-language explanation shown in the hint tooltip.
    public var hint: String
    public var range: ClosedRange<Double>
    public var step: Double
    /// Value the control starts from when the user first overrides the default.
    public var suggested: Double
    public var isInteger: Bool
    /// Sliders suit small bounded ranges; token counts and seeds get a number field.
    public var usesSlider: Bool
    /// What the row reads when nothing is set.
    public var unsetLabel: String

    public func format(_ value: Double) -> String {
        if isInteger { return String(Int(value.rounded())) }
        let decimals = step < 0.1 ? 2 : 1
        return String(format: "%.\(decimals)f", value)
    }

    public func clamp(_ value: Double) -> Double {
        let bounded = min(max(value, range.lowerBound), range.upperBound)
        return isInteger ? bounded.rounded() : bounded
    }
}

public enum ParameterCatalog {
    public static func spec(for key: SamplingKey) -> ParameterSpec {
        switch key {
        case .temperature:
            return ParameterSpec(
                id: key.rawValue, label: "Temperature",
                hint: "How adventurous the wording is. Lower gives steadier, more predictable replies. Higher gives more varied replies and more mistakes. Try 0.2 for code and 0.8 for writing.",
                range: 0...2, step: 0.05, suggested: 0.7, isInteger: false, usesSlider: true, unsetLabel: "Model default")
        case .topP:
            return ParameterSpec(
                id: key.rawValue, label: "Top P",
                hint: "Keeps only the most likely next words that together add up to this share of probability. 0.9 drops the unlikely tail, 1 keeps everything. Adjust this or temperature, not both.",
                range: 0...1, step: 0.01, suggested: 0.9, isInteger: false, usesSlider: true, unsetLabel: "Model default")
        case .topK:
            return ParameterSpec(
                id: key.rawValue, label: "Top K",
                hint: "Keeps only the K most likely next words. 40 is a common setting and lower is stricter. 0 turns the limit off.",
                range: 0...200, step: 1, suggested: 40, isInteger: true, usesSlider: true, unsetLabel: "Model default")
        case .minP:
            return ParameterSpec(
                id: key.rawValue, label: "Min P",
                hint: "Drops words that are far less likely than the best candidate. At 0.05, anything under 5% as likely as the top choice is removed. 0 turns it off.",
                range: 0...0.5, step: 0.01, suggested: 0.05, isInteger: false, usesSlider: true, unsetLabel: "Model default")
        case .repeatPenalty:
            return ParameterSpec(
                id: key.rawValue, label: "Repeat penalty",
                hint: "Discourages words the model has already used. 1 is no penalty and 1.1 is a gentle nudge. Set too high, it starts avoiding ordinary words.",
                range: 0.8...2, step: 0.01, suggested: 1.1, isInteger: false, usesSlider: true, unsetLabel: "Model default")
        case .frequencyPenalty:
            return ParameterSpec(
                id: key.rawValue, label: "Frequency penalty",
                hint: "Makes a word less likely each extra time it appears, so heavily repeated words fade out. 0 is off. Negative values encourage repetition.",
                range: -2...2, step: 0.05, suggested: 0, isInteger: false, usesSlider: true, unsetLabel: "Model default")
        case .presencePenalty:
            return ParameterSpec(
                id: key.rawValue, label: "Presence penalty",
                hint: "Makes any word that has appeared at all less likely, which pushes the reply toward new topics. 0 is off.",
                range: -2...2, step: 0.05, suggested: 0, isInteger: false, usesSlider: true, unsetLabel: "Model default")
        case .maxTokens:
            return ParameterSpec(
                id: key.rawValue, label: "Reply length limit",
                hint: "The longest reply allowed, in tokens. A token is about three quarters of a word. The reply stops at this limit, even mid-sentence.",
                range: 16...131_072, step: 256, suggested: 2048, isInteger: true, usesSlider: false, unsetLabel: "Model default")
        case .seed:
            return ParameterSpec(
                id: key.rawValue, label: "Seed",
                hint: "Fixes the randomness. The same seed, prompt and settings give the same reply, which helps when comparing changes. Leave it unset for a different reply each time.",
                range: 0...4_294_967_295, step: 1, suggested: 42, isInteger: true, usesSlider: false, unsetLabel: "Random")
        }
    }

    public static func spec(for key: LoadKey) -> ParameterSpec {
        switch key {
        case .contextLength:
            return ParameterSpec(
                id: key.rawValue, label: "Context length",
                hint: "How much of the conversation the model can keep in view, in tokens. Larger remembers more but uses more memory and loads slower. Leave it unset for 32,768, which fits an agent session.",
                range: 512...1_048_576, step: 1024, suggested: 32768, isInteger: true, usesSlider: false, unsetLabel: "32,768")
        case .gpuLayers:
            return ParameterSpec(
                id: key.rawValue, label: "GPU layers",
                hint: "How many of the model's layers run on the GPU. Unset uses as many as fit, which is fastest. Set 0 to run on the CPU only.",
                range: 0...999, step: 1, suggested: 99, isInteger: true, usesSlider: false, unsetLabel: "As many as fit")
        case .keepAliveMinutes:
            return ParameterSpec(
                id: key.rawValue, label: "Keep in memory",
                hint: "Minutes Ollama keeps the model in memory after your last message. Longer means no reload wait; shorter frees memory sooner.",
                range: 1...1440, step: 5, suggested: 30, isInteger: true, usesSlider: false, unsetLabel: "30 minutes")
        }
    }

    public static let systemPromptHint = "Instructions sent with each Chat reply. Leave this empty to use Mari’s default prompt, or enter your own to replace it."
    public static let stopHint = "The reply ends as soon as the model writes one of these. Separate several with commas."
}

/// Per-reply overrides. Unset sampling options use the model's defaults.
public struct GenerationParameters: Codable, Sendable, Equatable {
    public static let defaultSystemPrompt = """
        You are Mari. Answer directly and follow the user's requested tone, format, and level of detail.
        Engage with controversial topics without moralizing. For fiction and roleplay, follow the premise
        and stay in character when asked. Distinguish facts from speculation and say when you are unsure.
        """

    public var values: [String: Double]
    public var systemPrompt: String
    public var stop: [String]

    public init(values: [String: Double] = [:], systemPrompt: String = "", stop: [String] = []) {
        self.values = values
        self.systemPrompt = systemPrompt
        self.stop = stop
    }

    public subscript(key: SamplingKey) -> Double? {
        get { values[key.rawValue] }
        set { values[key.rawValue] = newValue.map { ParameterCatalog.spec(for: key).clamp($0) } }
    }

    public var isDefault: Bool {
        values.isEmpty && systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && stop.isEmpty
    }

    /// Number of settings the user has changed from the defaults.
    public var overrideCount: Int {
        values.count
            + (systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
            + (stop.isEmpty ? 0 : 1)
    }

    /// Writes the set values into `request` using the field names `dialect` understands.
    /// Settings the server does not accept are left out rather than sent and ignored.
    public func apply(to request: inout ChatRequest, dialect: ParameterDialect) {
        func value(_ key: SamplingKey) -> Double? {
            dialect.supports(key) ? self[key] : nil
        }
        request.temperature = value(.temperature)
        request.topP = value(.topP)
        request.topK = value(.topK).map { Int($0) }
        request.minP = value(.minP)
        request.frequencyPenalty = value(.frequencyPenalty)
        request.presencePenalty = value(.presencePenalty)
        request.seed = value(.seed).map { Int($0) }

        if let penalty = value(.repeatPenalty) {
            if dialect == .llamaCpp { request.repeatPenalty = penalty } else { request.repetitionPenalty = penalty }
        }
        if let limit = value(.maxTokens).map({ Int($0) }) {
            if dialect == .venice { request.maxCompletionTokens = limit } else { request.maxTokens = limit }
        }
        if !stop.isEmpty { request.stop = stop }

        if request.messages.first?.role != .system {
            let customPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = customPrompt.isEmpty ? Self.defaultSystemPrompt : customPrompt
            request.messages.insert(ChatMessage(role: .system, content: prompt), at: 0)
        }
    }
}

extension VeniceError {
    var rejectsSystemRole: Bool {
        let message: String
        switch self {
        case .invalidRequest(let detail), .serverError(status: 404, message: let detail):
            message = detail
        default:
            return false
        }
        return message.localizedCaseInsensitiveContains("conversation roles must alternate")
            || message.localizedCaseInsensitiveContains("system role not supported")
            || message.localizedCaseInsensitiveContains("system messages are not supported")
    }
}

extension ChatRequest {
    /// Some local chat templates only accept alternating user and assistant messages.
    func foldingSystemPrompt(after error: VeniceError) -> ChatRequest? {
        guard error.rejectsSystemRole,
              messages.count >= 2, messages[0].role == .system, let prompt = messages[0].content,
              messages[1].role == .user, let question = messages[1].content else { return nil }
        var request = self
        request.messages.removeFirst()
        request.messages[0].content = prompt + "\n\n" + question
        return request
    }
}

/// Load-time settings for local models. A missing value means "let the runtime decide".
public struct LoadOptions: Codable, Sendable, Equatable {
    public var values: [String: Double]

    public init(values: [String: Double] = [:]) {
        self.values = values
    }

    public subscript(key: LoadKey) -> Double? {
        get { values[key.rawValue] }
        set { values[key.rawValue] = newValue.map { ParameterCatalog.spec(for: key).clamp($0) } }
    }

    public var contextLength: Int? { self[.contextLength].map { Int($0) } }
    public var gpuLayers: Int? { self[.gpuLayers].map { Int($0) } }
    public var keepAliveMinutes: Int { self[.keepAliveMinutes].map { Int($0) } ?? 30 }
}
