import Foundation

public enum WorktreeError: Error, Equatable {
    case notAGitRepo(String)
    case gitFailed(String)
}

/// Git worktree isolation for mutating agents. Worktrees live in a sibling
/// `<repo>-mari-worktrees/` directory so the user's tree stays untouched.
/// Branches are kept after cleanup so work remains recoverable/mergeable.
public struct WorktreeManager: Sendable {
    public init() {}

    public func worktreeRoot(forRepo repoPath: String) -> URL {
        let repo = URL(fileURLWithPath: repoPath).standardizedFileURL
        return repo.deletingLastPathComponent()
            .appendingPathComponent("\(repo.lastPathComponent)-mari-worktrees", isDirectory: true)
    }

    public func create(repoPath: String, taskID: UUID, baseRef: String = "HEAD") throws -> (path: String, branch: String) {
        let shortID = String(taskID.uuidString.prefix(8)).lowercased()
        let branch = "mari/\(shortID)"
        let path = worktreeRoot(forRepo: repoPath).appendingPathComponent(shortID, isDirectory: true).path
        try FileManager.default.createDirectory(atPath: worktreeRoot(forRepo: repoPath).path, withIntermediateDirectories: true)
        _ = try git(["-C", repoPath, "worktree", "add", "-b", branch, path, baseRef])
        return (path, branch)
    }

    /// Remove the worktree directory; the branch (and its commits) survives.
    public func remove(repoPath: String, worktreePath: String) throws {
        _ = try git(["-C", repoPath, "worktree", "remove", "--force", worktreePath])
    }

    /// Remove worktree AND delete its branch. Destructive — caller must confirm.
    public func discard(repoPath: String, worktreePath: String, branch: String) throws {
        _ = try git(["-C", repoPath, "worktree", "remove", "--force", worktreePath])
        _ = try git(["-C", repoPath, "branch", "-D", branch])
    }

    public func isGitRepo(_ path: String) -> Bool {
        (try? git(["-C", path, "rev-parse", "--is-inside-work-tree"]))?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    @discardableResult
    private func git(_ args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        proc.environment = env
        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardOutput = stdout
        proc.standardError = stderr
        do { try proc.run() } catch {
            throw WorktreeError.gitFailed("git spawn failed: \(error.localizedDescription)")
        }
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let message = String(data: errData, encoding: .utf8) ?? "git exit \(proc.terminationStatus)"
            throw WorktreeError.gitFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }
}