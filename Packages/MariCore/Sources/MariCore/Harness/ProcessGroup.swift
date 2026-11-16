import Foundation

/// Process-group signaling for PTY children.
/// `forkpty` makes the child a session leader, so its pid equals its process-group id;
/// signaling the negative pid reaches the shell and every job it spawned.
public enum ProcessGroup {
    /// Signals the whole group. Refuses pgid <= 1: kill(-1) broadcasts to every
    /// process the user owns, and kill(0) hits the caller's own group.
    @discardableResult
    public static func signal(_ signal: Int32, pgid: pid_t) -> Bool {
        guard pgid > 1 else { return false }
        return kill(-pgid, signal) == 0
    }

    public static func isAlive(pgid: pid_t) -> Bool {
        guard pgid > 1 else { return false }
        if kill(-pgid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// SIGTERM now; SIGKILL after `grace` if any group member survives. Non-blocking.
    public static func terminate(pgid: pid_t, grace: TimeInterval = 0.5) {
        guard signal(SIGTERM, pgid: pgid) else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            if isAlive(pgid: pgid) { signal(SIGKILL, pgid: pgid) }
        }
    }
}