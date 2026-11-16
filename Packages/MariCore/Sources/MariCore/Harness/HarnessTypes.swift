import Foundation

// MARK: - OpenCode harness domain types (verified against research/opencode-openapi.json, v2.3.0)

public struct HarnessModelRef: Codable, Sendable, Equatable {
    public var id: String
    public var providerID: String
    public var variant: String?
    public init(id: String, providerID: String, variant: String? = nil) {
        self.id = id
        self.providerID = providerID
        self.variant = variant
    }
}

/// The app-owned provider addresses the one local model Mari currently serves.
public enum HarnessLocalProvider {
    public static let model = HarnessModelRef(id: "checkpoint", providerID: "mari-local")
    public static let outputLimit = 1024

    /// Directories that give Mari's OpenCode server a profile of its own, apart from the user's
    /// OpenCode account. A signed-in account can carry a workspace policy that only allows its own
    /// providers, which refuses the local provider below with "Model unavailable".
    public static func privateProfileEnvironment(root: URL) -> [String: String] {
        ["XDG_DATA_HOME": root.appendingPathComponent("data").path,
         "XDG_CONFIG_HOME": root.appendingPathComponent("config").path,
         "XDG_STATE_HOME": root.appendingPathComponent("state").path,
         "XDG_CACHE_HOME": root.appendingPathComponent("cache").path]
    }

    public static func environment(for endpoint: LocalModelServer.Endpoint, name: String,
                                   contextLength: Int, outputLimit: Int = HarnessLocalProvider.outputLimit,
                                   instructions: String) throws -> [String: String] {
        let config: JSONValue = .object([
            "model": .string("mari-local/checkpoint"),
            "providers": .object([model.providerID: .object([
                "name": .string("On this Mac"),
                "package": .string("@opencode/ai/providers/openai-compatible"),
                "settings": .object(["baseURL": .string(endpoint.baseURL.absoluteString)]),
                "models": .object([model.id: .object([
                    "modelID": .string(endpoint.servedModelName),
                    "name": .string(name),
                    "capabilities": .object(["tools": .bool(true)]),
                    "limit": .object(["context": .number(Double(contextLength)), "output": .number(Double(outputLimit))])
                ])])
            ])]),
            "agents": .object(["build": .object(["system": .string(instructions)])]),
            "compaction": .object(["buffer": .number(1024)])
        ])
        // Sorted keys: the store compares this text to decide whether the server must restart,
        // and an unordered dictionary can serialize differently on every call.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return ["OPENCODE_CONFIG_CONTENT": String(decoding: try encoder.encode(config), as: UTF8.self)]
    }
}

public struct HarnessUsage: Sendable, Equatable {
    public var input: Double
    public var output: Double
    public var reasoning: Double
    public var cacheRead: Double
    public var cacheWrite: Double
    public init(input: Double = 0, output: Double = 0, reasoning: Double = 0, cacheRead: Double = 0, cacheWrite: Double = 0) {
        self.input = input
        self.output = output
        self.reasoning = reasoning
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    init?(json: JSONValue?) {
        guard case .object(let obj)? = json else { return nil }
        input = obj["input"]?.doubleValue ?? 0
        output = obj["output"]?.doubleValue ?? 0
        reasoning = obj["reasoning"]?.doubleValue ?? 0
        if case .object(let cache)? = obj["cache"] {
            cacheRead = cache["read"]?.doubleValue ?? 0
            cacheWrite = cache["write"]?.doubleValue ?? 0
        } else {
            cacheRead = 0
            cacheWrite = 0
        }
    }
}

public struct HarnessSession: Sendable, Equatable, Identifiable {
    public var id: String
    public var parentID: String?
    public var title: String?
    public var agent: String?
    public var model: HarnessModelRef?
    public var cost: Double
    public var tokens: HarnessUsage?
    public var directory: String?
    public var created: Double?
    public var updated: Double?

    public init(id: String, parentID: String? = nil, title: String? = nil, agent: String? = nil, model: HarnessModelRef? = nil, cost: Double = 0, tokens: HarnessUsage? = nil, directory: String? = nil, created: Double? = nil, updated: Double? = nil) {
        self.id = id
        self.parentID = parentID
        self.title = title
        self.agent = agent
        self.model = model
        self.cost = cost
        self.tokens = tokens
        self.directory = directory
        self.created = created
        self.updated = updated
    }

    init(json: JSONValue) {
        let obj = json.objectValue ?? [:]
        id = obj["id"]?.stringValue ?? ""
        parentID = obj["parentID"]?.stringValue
        title = obj["title"]?.stringValue
        agent = obj["agent"]?.stringValue
        if let m = obj["model"]?.objectValue, let mid = m["id"]?.stringValue, let pid = m["providerID"]?.stringValue {
            model = HarnessModelRef(id: mid, providerID: pid, variant: m["variant"]?.stringValue)
        }
        cost = obj["cost"]?.doubleValue ?? 0
        tokens = HarnessUsage(json: obj["tokens"])
        directory = obj["location"]?.objectValue?["directory"]?.stringValue
        if let time = obj["time"]?.objectValue {
            created = time["created"]?.doubleValue
            updated = time["updated"]?.doubleValue
        }
    }
}

public struct HarnessPermissionRequest: Sendable, Equatable, Identifiable {
    public var id: String
    public var sessionID: String
    public var action: String
    public var resources: [String]
    public var message: String?
    public var metadata: JSONValue?

    public init(id: String, sessionID: String, action: String, resources: [String], message: String? = nil, metadata: JSONValue? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.action = action
        self.resources = resources
        self.message = message
        self.metadata = metadata
    }
}

public enum PermissionDecision: String, Codable, Sendable {
    case once, always, reject
}

public struct HarnessFileDiff: Sendable, Equatable, Identifiable {
    public var file: String
    public var patch: String
    public var additions: Int
    public var deletions: Int
    public var status: String
    public var id: String { file }

    public init(file: String, patch: String, additions: Int, deletions: Int, status: String) {
        self.file = file
        self.patch = patch
        self.additions = additions
        self.deletions = deletions
        self.status = status
    }
}

public struct HarnessServerInfo: Sendable, Equatable {
    public var version: String
    public var pid: Int
    public var urls: [String]
}

// MARK: - Events

public struct HarnessEvent: Sendable, Equatable {
    public var id: String?
    public var type: String
    public var created: Double?
    public var sessionID: String?
    public var payload: Payload

    public enum Payload: Sendable, Equatable {
        case textDelta(messageID: String, text: String)
        case reasoningDelta(messageID: String, text: String)
        case toolCalled(toolID: String, input: JSONValue)
        case toolSuccess(toolID: String, content: JSONValue)
        case toolFailed(toolID: String, error: String?)
        case permissionAsked(HarnessPermissionRequest)
        case permissionReplied(requestID: String)
        case executionStarted
        case executionSucceeded
        case executionFailed(error: String?)
        case executionInterrupted
        case sessionIdle
        case sessionCreated
        case usageUpdated(cost: Double?, usage: HarnessUsage?)
        case other
    }

    /// An event made by Mari's own agent rather than decoded from OpenCode's stream.
    public init(sessionID: String, payload: Payload) {
        id = nil
        type = "mari.agent"
        created = Date().timeIntervalSince1970
        self.sessionID = sessionID
        self.payload = payload
    }

    /// Decode one V2Event JSON object (the SSE frame's data payload).
    public init?(json: JSONValue) {
        guard let obj = json.objectValue, let type = obj["type"]?.stringValue else { return nil }
        self.type = type
        id = obj["id"]?.stringValue
        created = obj["created"]?.doubleValue
        let data = obj["data"]?.objectValue ?? [:]
        sessionID = data["sessionID"]?.stringValue

        switch type {
        case "session.text.delta":
            payload = .textDelta(messageID: data["assistantMessageID"]?.stringValue ?? "", text: data["delta"]?.stringValue ?? "")
        case "session.reasoning.delta":
            payload = .reasoningDelta(messageID: data["assistantMessageID"]?.stringValue ?? "", text: data["delta"]?.stringValue ?? "")
        case "session.tool.called":
            payload = .toolCalled(toolID: data["id"]?.stringValue ?? "", input: data["input"] ?? .null)
        case "session.tool.success":
            payload = .toolSuccess(toolID: data["id"]?.stringValue ?? "", content: data["content"] ?? .null)
        case "session.tool.failed":
            payload = .toolFailed(toolID: data["id"]?.stringValue ?? "", error: Self.structuredErrorMessage(data["error"]))
        case "permission.asked":
            let request = HarnessPermissionRequest(
                id: data["id"]?.stringValue ?? "",
                sessionID: data["sessionID"]?.stringValue ?? "",
                action: data["action"]?.stringValue ?? "",
                resources: data["resources"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                message: data["message"]?.stringValue,
                metadata: data["metadata"]
            )
            payload = .permissionAsked(request)
        case "permission.replied":
            payload = .permissionReplied(requestID: data["id"]?.stringValue ?? data["requestID"]?.stringValue ?? "")
        case "session.execution.started": payload = .executionStarted
        case "session.execution.succeeded": payload = .executionSucceeded
        case "session.execution.failed": payload = .executionFailed(error: Self.structuredErrorMessage(data["error"]))
        case "session.execution.interrupted": payload = .executionInterrupted
        case "session.idle": payload = .sessionIdle
        case "session.created": payload = .sessionCreated
        case "session.usage.updated":
            payload = .usageUpdated(cost: data["cost"]?.doubleValue, usage: HarnessUsage(json: data["tokens"]))
        default:
            payload = .other
        }
    }

    static func structuredErrorMessage(_ value: JSONValue?) -> String? {
        guard let obj = value?.objectValue else { return value?.stringValue }
        return obj["message"]?.stringValue ?? obj["name"]?.stringValue ?? obj["error"]?.stringValue
    }
}

// MARK: - Errors

public enum HarnessError: Error, Sendable, Equatable {
    case notRunning
    case spawnFailed(String)
    case readinessTimeout(seconds: Double)
    case http(status: Int, message: String)
    case transport(String)
    case decoding(String)
    case cancelled

    public var userMessage: String {
        switch self {
        case .notRunning: return "OpenCode server is not running."
        case .spawnFailed(let m): return "Could not start OpenCode: \(m)"
        case .readinessTimeout(let s): return "OpenCode did not become ready within \(Int(s))s. Check Diagnostics."
        case .http(let status, let message): return "OpenCode error (\(status)): \(message)"
        case .transport(let m): return "OpenCode connection error: \(m)"
        case .decoding(let m): return "Unexpected OpenCode response: \(m)"
        case .cancelled: return "Cancelled."
        }
    }
}

// MARK: - JSONValue convenience accessors

extension JSONValue {
    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var doubleValue: Double? { if case .number(let n) = self { return n }; return nil }
    public var intValue: Int? { if case .number(let n) = self { return Int(n) }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
}
