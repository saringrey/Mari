import XCTest
import Foundation
import SwiftTerm
import MariCore

/// Collects PTY output and exit status. Callbacks arrive on the process's
/// serial delivery queue; the lock makes them safe to read from the test thread.
private final class PTYCollector: LocalProcessDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private(set) var exitCode: Int32?
    private(set) var didTerminate = false
    var windowSize = winsize(ws_row: 25, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: buffer, as: UTF8.self)
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        lock.lock(); defer { lock.unlock() }
        buffer.append(contentsOf: slice)
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        lock.lock(); defer { lock.unlock() }
        self.exitCode = exitCode
        didTerminate = true
    }

    func getWindowSize() -> winsize {
        lock.lock(); defer { lock.unlock() }
        return windowSize
    }
}

final class PTYSmokeTests: XCTestCase {
    private var scratch: URL!
    private var queue: DispatchQueue!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("mari-pty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        queue = DispatchQueue(label: "pty.delivery")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func baseEnv() -> [String] {
        [
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME=\(scratch.path)",
            "TERM=xterm-256color",
            "LANG=en_US.UTF-8",
        ]
    }

    private func startShell(_ collector: PTYCollector, env: [String]) -> LocalProcess {
        let process = LocalProcess(delegate: collector, dispatchQueue: queue)
        process.startProcess(
            executable: "/bin/zsh",
            args: ["-l"],
            environment: env,
            currentDirectory: scratch.path
        )
        return process
    }

    private func poll(_ condition: @autoclosure () -> Bool, timeout: TimeInterval = 10, _ message: String) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            usleep(30_000)
        }
        XCTFail("timed out: \(message)")
    }

    func testEchoRoundtripAndCleanExit() {
        let collector = PTYCollector()
        let process = startShell(collector, env: baseEnv())
        process.send(data: Array("echo mari-pty-ok\n".utf8)[...])
        poll(collector.text.contains("mari-pty-ok"), "echo output never arrived")
        process.send(data: Array("exit\n".utf8)[...])
        poll(collector.didTerminate, "shell never exited")
        XCTAssertEqual(collector.exitCode, 0)
    }

    func testResizePropagatesToPTY() {
        let collector = PTYCollector()
        let process = startShell(collector, env: baseEnv())
        var size = winsize(ws_row: 40, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
        XCTAssertTrue(process.updateWindowSize(&size))
        process.send(data: Array("stty size\n".utf8)[...])
        poll(collector.text.contains("40 120"), "stty never reported the new size; got:\n\(collector.text)")
        process.send(data: Array("exit\n".utf8)[...])
        poll(collector.didTerminate, "shell never exited")
    }

    func testOSC7WorkingDirectoryTracking() throws {
        let zdotdir = try XCTUnwrap(ZshIntegration.install(to: scratch))
        let collector = PTYCollector()
        let process = startShell(collector, env: baseEnv() + ["ZDOTDIR=\(zdotdir.path)"])
        process.send(data: Array("cd /tmp\n".utf8)[...])
        poll(collector.text.contains("\u{1b}]7;file://") && collector.text.contains("/tmp"),
             "no OSC 7 report for /tmp; got:\n\(collector.text)")
        process.send(data: Array("exit\n".utf8)[...])
        poll(collector.didTerminate, "shell never exited")
    }

    func testTerminateKillsShellAndBackgroundJobs() {
        let collector = PTYCollector()
        let process = startShell(collector, env: baseEnv())
        process.send(data: Array("sleep 60 &\n".utf8)[...])
        poll(process.shellPid > 1, "shell pid never published")
        let pgid = process.shellPid
        // Give the shell a moment to fork the background job into the group.
        usleep(300_000)
        ProcessGroup.terminate(pgid: pgid, grace: 0.3)
        poll(collector.didTerminate, "shell never terminated")
        XCTAssertNil(collector.exitCode, "signal death should report nil exit code")
        poll(!ProcessGroup.isAlive(pgid: pgid), timeout: 3, "process group survived")
    }
}