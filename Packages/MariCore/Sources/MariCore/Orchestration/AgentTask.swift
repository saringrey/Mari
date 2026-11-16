import Foundation

/// A unit of orchestrated work: one role, one prompt, one harness session.
public struct AgentTask: Identifiable, Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        case queued
        case running
        case succeeded
        case failed
        case cancelled
    }

    public let id: UUID
    public var role: AgentRole
    public var title: String
    public var prompt: String
    public var status: Status
    public var dependsOn: [UUID]
    public var isolateInWorktree: Bool
    public var sessionID: String?
    public var parentSessionID: String?
    public var worktreePath: String?
    public var worktreeBranch: String?
    public var resultSummary: String?
    public var errorMessage: String?
    public var attempts: Int
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        role: AgentRole,
        title: String,
        prompt: String,
        status: Status = .queued,
        dependsOn: [UUID] = [],
        isolateInWorktree: Bool? = nil,
        sessionID: String? = nil,
        parentSessionID: String? = nil,
        worktreePath: String? = nil,
        worktreeBranch: String? = nil,
        resultSummary: String? = nil,
        errorMessage: String? = nil,
        attempts: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.title = title
        self.prompt = prompt
        self.status = status
        self.dependsOn = dependsOn
        self.isolateInWorktree = isolateInWorktree ?? role.prefersWorktreeIsolation
        self.sessionID = sessionID
        self.parentSessionID = parentSessionID
        self.worktreePath = worktreePath
        self.worktreeBranch = worktreeBranch
        self.resultSummary = resultSummary
        self.errorMessage = errorMessage
        self.attempts = attempts
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var isTerminal: Bool {
        switch status {
        case .succeeded, .failed, .cancelled: true
        case .queued, .running: false
        }
    }
}