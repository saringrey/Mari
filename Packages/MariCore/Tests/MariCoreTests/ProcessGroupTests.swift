import XCTest
import Darwin
@testable import MariCore

final class ProcessGroupTests: XCTestCase {
    /// Spawns /bin/sh in its own session (POSIX_SPAWN_SETSID), mimicking forkpty semantics:
    /// child pid == process-group id, and the shell's jobs share that group.
    private func spawnSessionLeader(_ command: String) -> pid_t {
        var attr: posix_spawnattr_t?
        XCTAssertEqual(posix_spawnattr_init(&attr), 0)
        defer { posix_spawnattr_destroy(&attr) }
        XCTAssertEqual(posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID)), 0)

        let argv: [UnsafeMutablePointer<CChar>?] = [
            strdup("/bin/sh"), strdup("-c"), strdup(command), nil
        ]
        defer { for case let ptr? in argv { free(ptr) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, "/bin/sh", nil, &attr, argv, environ)
        XCTAssertEqual(rc, 0, "posix_spawn failed: \(String(cString: strerror(rc)))")
        return pid
    }

    private func waitExit(_ pid: pid_t, timeout: TimeInterval = 5) -> Int32? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var status: Int32 = 0
            let rc = waitpid(pid, &status, WNOHANG)
            if rc == pid {
                // Darwin wait.h: low 7 bits = terminating signal (0 = normal exit, 0x7F = stopped)
                let termsig = status & 0x7F
                if termsig != 0 && termsig != 0x7F { return termsig }
                return (status >> 8) & 0xFF
            }
            usleep(20_000)
        }
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
        return nil
    }

    func testRefusesDangerousGroupIds() {
        XCTAssertFalse(ProcessGroup.signal(SIGTERM, pgid: 0))
        XCTAssertFalse(ProcessGroup.signal(SIGTERM, pgid: 1))
        XCTAssertFalse(ProcessGroup.signal(SIGTERM, pgid: -5))
        XCTAssertFalse(ProcessGroup.isAlive(pgid: 0))
        XCTAssertFalse(ProcessGroup.isAlive(pgid: 1))
    }

    func testTerminateKillsSessionLeader() {
        let pid = spawnSessionLeader("sleep 30")
        XCTAssertTrue(ProcessGroup.isAlive(pgid: pid))
        ProcessGroup.terminate(pgid: pid, grace: 0.2)
        let signal = waitExit(pid)
        XCTAssertEqual(signal, SIGTERM, "expected death by SIGTERM, got \(String(describing: signal))")
    }

    func testTerminateKillsWholeGroupIncludingBackgroundJobs() {
        // sh stays in the foreground waiting; sleep runs in the same process group.
        let pid = spawnSessionLeader("sleep 30 & wait")
        XCTAssertTrue(ProcessGroup.isAlive(pgid: pid))
        ProcessGroup.terminate(pgid: pid, grace: 0.2)
        XCTAssertNotNil(waitExit(pid), "shell did not exit")

        // The backgrounded sleep must also die; launchd reaps it once orphaned.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline && ProcessGroup.isAlive(pgid: pid) { usleep(50_000) }
        XCTAssertFalse(ProcessGroup.isAlive(pgid: pid), "process group survived termination")
    }

    func testEscalatesToSIGKILLWhenTERMIsIgnored() {
        // sh traps TERM and keeps waiting; only SIGKILL can end it.
        // Readiness pipe: signal only after the trap is installed, not before exec.
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        var actions: posix_spawn_file_actions_t?
        XCTAssertEqual(posix_spawn_file_actions_init(&actions), 0)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&actions, fds[0])

        var attr: posix_spawnattr_t?
        XCTAssertEqual(posix_spawnattr_init(&attr), 0)
        defer { posix_spawnattr_destroy(&attr) }
        XCTAssertEqual(posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID)), 0)
        let argv: [UnsafeMutablePointer<CChar>?] = [
            strdup("/bin/sh"), strdup("-c"), strdup("trap '' TERM; echo ready; sleep 30 & wait"), nil
        ]
        defer { for case let ptr? in argv { free(ptr) } }
        var pid: pid_t = 0
        XCTAssertEqual(posix_spawn(&pid, "/bin/sh", &actions, &attr, argv, environ), 0)
        close(fds[1])
        var byte: UInt8 = 0
        XCTAssertEqual(read(fds[0], &byte, 1), 1) // 'r' of ready — trap is live
        close(fds[0])

        ProcessGroup.terminate(pgid: pid, grace: 0.3)
        let signal = waitExit(pid, timeout: 6)
        XCTAssertEqual(signal, SIGKILL, "expected SIGKILL escalation, got \(String(describing: signal))")
    }
}