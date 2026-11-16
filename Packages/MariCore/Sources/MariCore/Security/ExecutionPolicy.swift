import Foundation

/// Execution permission modes (spec §6). Model output never grants authorization;
/// this policy is evaluated app-side on every harness permission request.
public enum ExecutionMode: String, Codable, Sendable, CaseIterable {
    case observe, build, autonomous

    public var displayName: String {
        switch self {
        case .observe: return "Observe"
        case .build: return "Build"
        case .autonomous: return "Autonomous"
        }
    }
}

public struct HarnessPermissionRule: Codable, Sendable, Equatable {
    public var action: String
    public var resource: String
    public var effect: String
    public init(action: String, resource: String, effect: String) {
        self.action = action
        self.resource = resource
        self.effect = effect
    }
}

public struct ExecutionPolicy: Sendable, Equatable {
    public var mode: ExecutionMode
    public var trustedDirectories: [String]
    public var commandAllowlist: [String]

    public init(mode: ExecutionMode = .build, trustedDirectories: [String] = [], commandAllowlist: [String] = []) {
        self.mode = mode
        self.trustedDirectories = trustedDirectories
        self.commandAllowlist = commandAllowlist
    }

    public enum Decision: Sendable, Equatable {
        case allow, deny, ask
    }

    private static let readOnlyActions: Set<String> = ["read", "glob", "grep", "list", "codesearch", "lsp"]
    private static let writeActions: Set<String> = ["edit", "write", "patch", "multiedit"]
    private static let destructivePatterns: [String] = [
        #"\brm\s+(-[a-zA-Z]*[rf][a-zA-Z]*\s+)+"#,
        #"\brm\s+-[a-zA-Z]*[rf]"#,
        #"\bmkfs\b"#, #"\bdd\s+if="#, #"\bshutdown\b"#, #"\breboot\b"#,
        #"\bgit\s+push\s+.*--force"#, #"\bgit\s+push\s+.*-f\b"#,
        #"\bgit\s+reset\s+--hard"#, #"\bgit\s+clean\s+-[a-zA-Z]*f"#,
        #"\bdrop\s+(table|database)\b"#, #"\btruncate\s+table\b"#,
        #"\bchmod\s+-R\s+777\b"#, #"\bchown\s+-R\b"#,
        #">\s*/dev/sd"#, #"\bkill\s+-9\s+1\b"#,
        #"\bcurl\b.*\|\s*(sudo\s+)?(ba)?sh"#, #"\bwget\b.*\|\s*(sudo\s+)?(ba)?sh"#,
    ]

    public static func isDestructive(command: String) -> Bool {
        destructivePatterns.contains { pattern in
            command.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    public func isTrusted(path: String) -> Bool {
        let normalized = (path as NSString).standardizingPath
        return trustedDirectories.contains { dir in
            let base = (dir as NSString).standardizingPath
            return normalized == base || normalized.hasPrefix(base + "/")
        }
    }

    /// App-side gate. `resources` are file paths for edit/write, command strings for bash.
    public func evaluate(action: String, resources: [String]) -> Decision {
        let action = action.lowercased()
        if Self.readOnlyActions.contains(action) { return .allow }

        switch mode {
        case .observe:
            return .deny
        case .build, .autonomous:
            break
        }

        if Self.writeActions.contains(action) {
            let paths = resources.isEmpty ? [""] : resources
            if paths.allSatisfy({ !$0.isEmpty && isTrusted(path: $0) }) { return .allow }
            return .ask
        }

        if action == "bash" || action == "shell" || action == "execute" {
            for command in resources {
                if Self.isDestructive(command: command) { return .ask }
            }
            if mode == .autonomous { return .allow }
            let allowed = resources.allSatisfy { command in
                commandAllowlist.contains { prefix in command.hasPrefix(prefix) }
            }
            return allowed && !resources.isEmpty ? .allow : .ask
        }

        // Network and unknown actions: explicit authorization unless autonomous.
        if action == "webfetch" || action == "websearch" {
            return mode == .autonomous ? .allow : .ask
        }
        return .ask
    }

    /// Server-side ruleset for session creation (defense in depth; app gate still applies).
    public func harnessRuleset() -> [HarnessPermissionRule] {
        var rules: [HarnessPermissionRule] = [
            HarnessPermissionRule(action: "read", resource: "*", effect: "allow"),
            HarnessPermissionRule(action: "glob", resource: "*", effect: "allow"),
            HarnessPermissionRule(action: "grep", resource: "*", effect: "allow"),
            HarnessPermissionRule(action: "list", resource: "*", effect: "allow"),
        ]
        switch mode {
        case .observe:
            rules.append(contentsOf: [
                HarnessPermissionRule(action: "edit", resource: "*", effect: "deny"),
                HarnessPermissionRule(action: "write", resource: "*", effect: "deny"),
                HarnessPermissionRule(action: "bash", resource: "*", effect: "deny"),
            ])
        case .build:
            rules.append(contentsOf: [
                HarnessPermissionRule(action: "edit", resource: "*", effect: "ask"),
                HarnessPermissionRule(action: "write", resource: "*", effect: "ask"),
                HarnessPermissionRule(action: "bash", resource: "*", effect: "ask"),
            ])
        case .autonomous:
            rules.append(contentsOf: [
                HarnessPermissionRule(action: "edit", resource: "*", effect: "allow"),
                HarnessPermissionRule(action: "write", resource: "*", effect: "allow"),
                // bash stays "ask" so the app gate can confirm destructive commands.
                HarnessPermissionRule(action: "bash", resource: "*", effect: "ask"),
            ])
        }
        return rules
    }
}