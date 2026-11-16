import Foundation

/// Default multi-agent roles. Each role carries its responsibility brief and
/// the execution policy it should run under.
public enum AgentRole: String, Codable, Sendable, CaseIterable, Identifiable {
    case planner
    case builder
    case reviewer
    case tester
    case researcher

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .planner: "Planner"
        case .builder: "Builder"
        case .reviewer: "Reviewer"
        case .tester: "Tester"
        case .researcher: "Researcher"
        }
    }

    /// Roles that only read never need write access; default them to observe.
    public var defaultPolicyMode: ExecutionMode {
        switch self {
        case .planner, .reviewer, .researcher: .observe
        case .builder, .tester: .build
        }
    }

    /// Whether the role mutates the workspace and therefore deserves an isolated worktree.
    public var prefersWorktreeIsolation: Bool {
        switch self {
        case .builder, .tester: true
        case .planner, .reviewer, .researcher: false
        }
    }

    public var responsibilityBrief: String {
        switch self {
        case .planner:
            "You are the PLANNER. Analyze requirements, inspect the codebase, and produce a concrete implementation plan. Do not modify files."
        case .builder:
            "You are the BUILDER. Write and modify code to fulfill the assigned task. Keep changes focused and consistent with existing conventions."
        case .reviewer:
            "You are the REVIEWER. Inspect diffs, architecture, correctness, and regressions. Report findings; do not modify files."
        case .tester:
            "You are the TESTER. Run builds, tests, and verification commands. Report results faithfully, including failures."
        case .researcher:
            "You are the RESEARCHER. Retrieve relevant documentation and investigate integration requirements. Summarize findings; do not modify files."
        }
    }
}