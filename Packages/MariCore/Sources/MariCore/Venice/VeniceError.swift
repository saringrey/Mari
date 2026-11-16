import Foundation

public enum VeniceError: Error, Sendable, Equatable {
    case missingAPIKey
    case unauthorized(String)
    case insufficientBalance(String)
    case forbidden(String)
    case rateLimited(retryAfter: Double?)
    case invalidRequest(String)
    case contextOverflow(String)
    case modelAtCapacity(String)
    case serverError(status: Int, message: String)
    case timeout
    case network(String)
    case cancelled
    case decoding(String)
    case streamEnded

    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .modelAtCapacity, .timeout, .network, .serverError: return true
        default: return false
        }
    }

    /// User-facing, actionable message. Never contains secrets.
    public var userMessage: String {
        switch self {
        case .missingAPIKey:
            return "No Venice API key configured. Add one in Settings → Providers (create a key at venice.ai/settings/api)."
        case .unauthorized(let m):
            return "Venice rejected the API key (401). Check the key in Settings → Providers. \(m)"
        case .insufficientBalance(let m):
            return "Venice balance insufficient (402). Top up at venice.ai. \(m)"
        case .forbidden(let m):
            return "Access forbidden (403). The key may be IP-restricted or lack model access. \(m)"
        case .rateLimited(let retry):
            return "Rate limited (429)." + (retry.map { " Retry after \(Int($0))s." } ?? " Backing off.")
        case .invalidRequest(let m):
            return "Invalid request (400): \(m)"
        case .contextOverflow(let m):
            return "Context window exceeded. Compact the session or pick a larger-context model. \(m)"
        case .modelAtCapacity(let m):
            return "Model at capacity (503). Retrying with backoff. \(m)"
        case .serverError(let s, let m):
            return "Venice server error (\(s)): \(m)"
        case .timeout:
            return "Request timed out. For long generations use streaming."
        case .network(let m):
            return "Network error: \(m)"
        case .cancelled:
            return "Cancelled."
        case .decoding(let m):
            return "Unexpected response format: \(m)"
        case .streamEnded:
            return "Stream ended unexpectedly."
        }
    }

    static func classify(status: Int, body: String, retryAfter: Double?) -> VeniceError {
        let message = extractMessage(body)
        switch status {
        case 401: return .unauthorized(message)
        case 402: return .insufficientBalance(message)
        case 403: return .forbidden(message)
        case 429: return .rateLimited(retryAfter: retryAfter)
        case 400, 415:
            if message.localizedCaseInsensitiveContains("context") || message.localizedCaseInsensitiveContains("token") {
                return .contextOverflow(message)
            }
            return .invalidRequest(message)
        case 503: return .modelAtCapacity(message)
        case 504: return .timeout
        default: return .serverError(status: status, message: message)
        }
    }

    private static func extractMessage(_ body: String) -> String {
        guard let data = body.data(using: .utf8) else { return body.prefix(300).description }
        struct StandardError: Decodable { var error: String?; var message: String?; var details: String? }
        if let e = try? JSONDecoder().decode(StandardError.self, from: data) {
            return e.error ?? e.message ?? e.details ?? body.prefix(300).description
        }
        return body.prefix(300).description
    }
}

/// Bounded exponential backoff with jitter. Honors Retry-After when larger.
public struct RetryPolicy: Sendable {
    public var maxAttempts: Int
    public var baseDelay: Double
    public var maxDelay: Double

    public init(maxAttempts: Int = 4, baseDelay: Double = 0.8, maxDelay: Double = 20) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    public func delay(forAttempt attempt: Int, retryAfter: Double? = nil) -> Double {
        let exponential = min(maxDelay, baseDelay * pow(2.0, Double(attempt)))
        let jitter = Double.random(in: 0...(exponential * 0.25))
        let computed = exponential + jitter
        if let retryAfter { return max(computed, retryAfter) }
        return computed
    }
}