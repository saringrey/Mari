import Foundation

// MARK: - JSON-RPC 2.0 (MCP wire format, protocol version 2025-06-18)

/// JSON-RPC id may be a number or a string. The client generates numeric ids.
public enum JSONRPCID: Codable, Sendable, Equatable, Hashable {
    case int(Int)
    case string(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid JSON-RPC id") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .int(let i): try c.encode(i)
        case .string(let s): try c.encode(s)
        }
    }
}

public struct JSONRPCErrorObject: Codable, Sendable, Equatable {
    public var code: Int
    public var message: String
    public var data: JSONValue?
    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

/// A decoded inbound message. Exactly one of the request/notification/response shapes applies.
public struct JSONRPCMessage: Decodable, Sendable {
    public var id: JSONRPCID?
    public var method: String?
    public var params: JSONValue?
    public var result: JSONValue?
    public var error: JSONRPCErrorObject?

    public var isResponse: Bool { method == nil && id != nil }
    public var isRequest: Bool { method != nil && id != nil }
    public var isNotification: Bool { method != nil && id == nil }
}

struct JSONRPCRequestPayload: Encodable {
    let jsonrpc = "2.0"
    let id: JSONRPCID
    let method: String
    let params: JSONValue?
}

struct JSONRPCNotificationPayload: Encodable {
    let jsonrpc = "2.0"
    let method: String
    let params: JSONValue?
}

struct JSONRPCResponsePayload: Encodable {
    let jsonrpc = "2.0"
    let id: JSONRPCID
    let result: JSONValue?
    let error: JSONRPCErrorObject?
}

// MARK: - MCP domain types

public let mcpProtocolVersion = "2025-06-18"

public struct MCPClientInfo: Codable, Sendable, Equatable {
    public var name: String
    public var title: String?
    public var version: String
    public init(name: String, title: String? = nil, version: String) {
        self.name = name
        self.title = title
        self.version = version
    }
}

public struct MCPServerInfo: Codable, Sendable, Equatable {
    public var name: String
    public var title: String?
    public var version: String
}

public struct MCPInitializeResult: Codable, Sendable, Equatable {
    public var protocolVersion: String
    public var capabilities: JSONValue
    public var serverInfo: MCPServerInfo
    public var instructions: String?
}

public struct MCPTool: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var title: String?
    public var description: String?
    public var inputSchema: JSONValue
    public var outputSchema: JSONValue?
    public var annotations: JSONValue?
    public var id: String { name }

    public init(name: String, title: String? = nil, description: String? = nil, inputSchema: JSONValue, outputSchema: JSONValue? = nil, annotations: JSONValue? = nil) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.annotations = annotations
    }

    public var displayName: String { title ?? name }
}

/// A single content block in a tool result. Untrusted server output — never interpreted as authorization.
public enum MCPContent: Sendable, Equatable {
    case text(String)
    case image(data: String, mimeType: String)
    case audio(data: String, mimeType: String)
    case resourceLink(uri: String, name: String?, mimeType: String?)
    case resource(uri: String, mimeType: String?, text: String?)
    case unknown(type: String)
}

extension MCPContent: Decodable {
    private enum Keys: String, CodingKey {
        case type, text, data, mimeType, uri, name, resource
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        switch type {
        case "text":
            self = .text((try? c.decode(String.self, forKey: .text)) ?? "")
        case "image":
            self = .image(data: (try? c.decode(String.self, forKey: .data)) ?? "", mimeType: (try? c.decode(String.self, forKey: .mimeType)) ?? "")
        case "audio":
            self = .audio(data: (try? c.decode(String.self, forKey: .data)) ?? "", mimeType: (try? c.decode(String.self, forKey: .mimeType)) ?? "")
        case "resource_link":
            self = .resourceLink(uri: (try? c.decode(String.self, forKey: .uri)) ?? "", name: try? c.decode(String.self, forKey: .name), mimeType: try? c.decode(String.self, forKey: .mimeType))
        case "resource":
            struct Embedded: Decodable { var uri: String?; var mimeType: String?; var text: String? }
            let r = (try? c.decode(Embedded.self, forKey: .resource)) ?? Embedded()
            self = .resource(uri: r.uri ?? "", mimeType: r.mimeType, text: r.text)
        default:
            self = .unknown(type: type)
        }
    }
}

public struct MCPToolResult: Sendable, Equatable {
    public var content: [MCPContent]
    public var structuredContent: JSONValue?
    public var isError: Bool

    public init(content: [MCPContent], structuredContent: JSONValue? = nil, isError: Bool = false) {
        self.content = content
        self.structuredContent = structuredContent
        self.isError = isError
    }

    /// Concatenated text blocks, for display. Non-text blocks are summarized.
    public var text: String {
        content.map { block in
            switch block {
            case .text(let s): return s
            case .image(_, let mime): return "[image \(mime)]"
            case .audio(_, let mime): return "[audio \(mime)]"
            case .resourceLink(let uri, let name, _): return "[resource \(name ?? uri)]"
            case .resource(let uri, _, let text): return text ?? "[resource \(uri)]"
            case .unknown(let type): return "[\(type)]"
            }
        }.joined(separator: "\n")
    }
}

struct MCPToolResultPayload: Decodable {
    var content: [MCPContent]?
    var structuredContent: JSONValue?
    var isError: Bool?
}

struct MCPToolListPayload: Decodable {
    var tools: [MCPTool]
    var nextCursor: String?
}

// MARK: - Errors

public enum MCPError: Error, Sendable, Equatable {
    case notConnected
    case spawnFailed(String)
    case transport(String)
    case http(status: Int, message: String)
    case protocolError(code: Int, message: String)
    case unsupportedProtocolVersion(String)
    case sessionExpired
    case timeout
    case cancelled
    case decoding(String)
    case toolError(String)

    public var userMessage: String {
        switch self {
        case .notConnected: return "MCP server is not connected."
        case .spawnFailed(let m): return "Could not start MCP server: \(m)"
        case .transport(let m): return "MCP transport error: \(m)"
        case .http(let s, let m): return "MCP server HTTP \(s): \(m)"
        case .protocolError(let c, let m): return "MCP protocol error (\(c)): \(m)"
        case .unsupportedProtocolVersion(let v): return "MCP server uses unsupported protocol version \(v)."
        case .sessionExpired: return "MCP session expired; reconnecting."
        case .timeout: return "MCP request timed out."
        case .cancelled: return "Cancelled."
        case .decoding(let m): return "Unexpected MCP response: \(m)"
        case .toolError(let m): return m
        }
    }
}