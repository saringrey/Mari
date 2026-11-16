import XCTest
import Foundation
@testable import MariCore

/// Drives real zsh inside a PTY (via script(1)) against the generated integration
/// files, verifying user-config sourcing and OSC 7 working-directory reporting.
final class ZshIntegrationTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("mari-zsh-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Runs `script -q /dev/null /bin/zsh -l` with the given env, feeds commands,
    /// returns everything the PTY emitted.
    private func runZsh(env: [String: String], commands: String, timeout: TimeInterval = 15) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", "/bin/zsh", "-l"]
        process.environment = env
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stdout
        try process.run()

        stdin.fileHandleForWriting.write(Data(commands.utf8))
        // Leave stdin open briefly so zsh drains the input before EOF.
        let collected = NSMutableData()
        let deadline = Date().addingTimeInterval(timeout)
        let handle = stdout.fileHandleForReading
        while Date() < deadline {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            collected.append(chunk)
            if !process.isRunning { break }
            usleep(30_000)
        }
        if process.isRunning {
            process.terminate()
            _ = try? handle.readToEnd()
        }
        try? stdin.fileHandleForWriting.close()
        waitUntilExit(process)
        return String(decoding: collected, as: UTF8.self)
    }

    private func waitUntilExit(_ process: Process) {
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning && Date() < deadline { usleep(30_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func makeUserHome(marker: String) throws -> URL {
        let home = scratch.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "echo \(marker)\nexport MARI_TEST_MARKER=loaded\n"
            .write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        return home
    }

    private func baseEnv(home: URL, zdotdir: URL) -> [String: String] {
        [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": home.path,
            "ZDOTDIR": zdotdir.path,
            "TERM": "xterm-256color",
            "LANG": "en_US.UTF-8",
        ]
    }

    func testSourcesUserZshrcAndEmitsOSC7() throws {
        let home = try makeUserHome(marker: "USER_ZSHRC_LOADED")
        let zdotdir = try XCTUnwrap(ZshIntegration.install(to: scratch))
        var env = baseEnv(home: home, zdotdir: zdotdir)
        env["MARI_USER_ZDOTDIR"] = home.path

        let output = try runZsh(env: env, commands: "echo MARKER=$MARI_TEST_MARKER\ncd /tmp\nexit\n")
        XCTAssertTrue(output.contains("USER_ZSHRC_LOADED"), "user .zshrc was not sourced:\n\(output)")
        XCTAssertTrue(output.contains("MARKER=loaded"), "user exports missing:\n\(output)")
        XCTAssertTrue(output.contains("\u{1b}]7;file://"), "no OSC 7 sequence:\n\(output)")
        XCTAssertTrue(output.contains("/tmp\u{7}") || output.contains("/tmp\u{1b}\\"),
                      "OSC 7 did not report /tmp after cd:\n\(output)")
    }

    func testHomeFallbackWithoutUserZdotdir() throws {
        let home = try makeUserHome(marker: "HOME_ZSHRC_LOADED")
        let zdotdir = try XCTUnwrap(ZshIntegration.install(to: scratch))
        let env = baseEnv(home: home, zdotdir: zdotdir) // no MARI_USER_ZDOTDIR

        let output = try runZsh(env: env, commands: "exit\n")
        XCTAssertTrue(output.contains("HOME_ZSHRC_LOADED"), "HOME fallback .zshrc not sourced:\n\(output)")
    }

    func testInstallIsIdempotent() throws {
        let first = try XCTUnwrap(ZshIntegration.install(to: scratch))
        let rc = first.appendingPathComponent(".zshrc")
        let content = try String(contentsOf: rc, encoding: .utf8)
        let second = try XCTUnwrap(ZshIntegration.install(to: scratch))
        XCTAssertEqual(first, second)
        XCTAssertEqual(try String(contentsOf: rc, encoding: .utf8), content)
    }
}