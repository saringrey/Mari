import Foundation
import Darwin
import Synchronization

/// Owns the `opencode serve` subprocess: spawn, readiness, supervision, graceful shutdown.
/// The password is generated per launch, passed via OPENCODE_SERVER_PASSWORD, never logged.
public actor OpenCodeSupervisor {
    public enum State: Sendable, Equatable {
        case stopped
        case starting
        case running(port: Int)
        case failed(String)
    }

    public private(set) var state: State = .stopped
    public let binaryPath: String

    private var process: Process?
    private var password: String?
    private var port: Int?
    private var logLines: [String] = []
    private var stateContinuations: [UUID: AsyncStream<State>.Continuation] = [:]
    private var unexpectedExits = 0
    private var lastStart: (apiKey: String?, extraEnv: [String: String])?
    private var restartTask: Task<Void, Never>?
    private let maxLogLines = 400
    private let maxRestarts = 3
    private let childPID = Mutex<pid_t>(0)

    public init(binaryPath: String = "/opt/homebrew/bin/opencode") {
        self.binaryPath = binaryPath
    }

    public func stateStream() -> AsyncStream<State> {
        AsyncStream { continuation in
            let id = UUID()
            stateContinuations[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        stateContinuations.removeValue(forKey: id)
    }

    private func setState(_ newState: State) {
        state = newState
        for continuation in stateContinuations.values { continuation.yield(newState) }
    }

    public func recentLog() -> [String] { logLines }

    /// Client for the currently running server, if any. Reconnect after auto-restarts.
    public func currentClient() -> OpenCodeClient? {
        guard case .running(let port) = state, let password else { return nil }
        return OpenCodeClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, password: password)
    }

    /// Start the server (idempotent). Returns a client bound to the running instance.
    @discardableResult
    public func start(veniceAPIKey: String? = nil, extraEnv: [String: String] = [:]) async throws -> OpenCodeClient {
        try await performStart(veniceAPIKey: veniceAPIKey, extraEnv: extraEnv, isRestart: false)
    }

    private func performStart(veniceAPIKey: String?, extraEnv: [String: String], isRestart: Bool) async throws -> OpenCodeClient {
        if case .running(let port) = state, let password {
            return OpenCodeClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, password: password)
        }
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            let message = "opencode binary not found at \(binaryPath). Install with: brew install opencode"
            setState(.failed(message))
            throw HarnessError.spawnFailed(message)
        }

        setState(.starting)
        let newPassword = Self.generatePassword()
        let newPort = try Self.freePort()
        password = newPassword
        port = newPort
        lastStart = (veniceAPIKey, extraEnv)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = ["serve", "--port", String(newPort), "--hostname", "127.0.0.1"]
        var env: [String: String] = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "OPENCODE_SERVER_PASSWORD": newPassword,
        ]
        if let veniceAPIKey, !veniceAPIKey.isEmpty { env["VENICE_API_KEY"] = veniceAPIKey }
        for (key, value) in extraEnv { env[key] = value }
        proc.environment = env

        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardOutput = stdout
        proc.standardError = stderr
        let secrets = [newPassword] + (veniceAPIKey.map { [$0] } ?? [])
        capture(stdout, secrets: secrets)
        capture(stderr, secrets: secrets)

        proc.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { await self?.handleTermination(status: status) }
        }

        do { try proc.run() }
        catch {
            let message = "spawn failed: \(error.localizedDescription)"
            setState(.failed(message))
            throw HarnessError.spawnFailed(message)
        }
        process = proc
        childPID.withLock { $0 = proc.processIdentifier }

        let client = OpenCodeClient(baseURL: URL(string: "http://127.0.0.1:\(newPort)")!, password: newPassword)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            try Task.checkCancellation()
            if !proc.isRunning {
                let tail = logLines.suffix(5).joined(separator: "\n")
                let message = "opencode exited during startup. \(tail)"
                setState(.failed(message))
                throw HarnessError.spawnFailed(message)
            }
            if let info = try? await client.info(), !info.version.isEmpty {
                if !isRestart { unexpectedExits = 0 }
                setState(.running(port: newPort))
                return client
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        await stop()
        let message = "server did not become ready within 20s"
        setState(.failed(message))
        throw HarnessError.readinessTimeout(seconds: 20)
    }

    /// Graceful SIGTERM, bounded wait, then SIGKILL. Best-effort process-group cleanup.
    public func stop() async {
        restartTask?.cancel()
        restartTask = nil
        lastStart = nil
        guard let proc = process, proc.isRunning else {
            process = nil
            setState(.stopped)
            return
        }
        let pid = proc.processIdentifier
        proc.terminationHandler = nil
        kill(pid, SIGTERM)
        kill(-pid, SIGTERM) // best-effort: owns group only if opencode is a group leader
        let deadline = Date().addingTimeInterval(5)
        while proc.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if proc.isRunning {
            kill(pid, SIGKILL)
            kill(-pid, SIGKILL)
            proc.waitUntilExit()
        }
        process = nil
        childPID.withLock { $0 = 0 }
        setState(.stopped)
    }

    /// Synchronous best-effort kill for app termination, where async stop() would not run.
    public nonisolated func emergencyStop() {
        let pid = childPID.withLock { $0 }
        guard pid > 1 else { return }
        kill(pid, SIGTERM)
        kill(-pid, SIGTERM)
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline, kill(pid, 0) == 0 {
            usleep(50_000)
        }
        if kill(pid, 0) == 0 {
            kill(pid, SIGKILL)
            kill(-pid, SIGKILL)
        }
    }

    private func handleTermination(status: Int32) {
        process = nil
        childPID.withLock { $0 = 0 }
        switch state {
        case .running:
            unexpectedExits += 1
            let tail = logLines.suffix(5).joined(separator: "\n")
            if unexpectedExits <= maxRestarts, let lastStart {
                let delay = UInt64(pow(2.0, Double(unexpectedExits - 1))) * 1_000_000_000
                setState(.starting)
                restartTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: delay)
                    guard !Task.isCancelled, let self else { return }
                    _ = try? await self.performStart(veniceAPIKey: lastStart.apiKey, extraEnv: lastStart.extraEnv, isRestart: true)
                }
            } else {
                setState(.failed("opencode exited unexpectedly (status \(status)) after \(unexpectedExits) attempts. \(tail)"))
            }
        case .starting:
            // The readiness loop in start() reports startup failures itself.
            break
        case .stopped, .failed:
            break
        }
    }

    private func capture(_ pipe: Pipe, secrets: [String]) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let redacted = Redactor.redact(text, additionalSecrets: secrets)
            Task { await self?.appendLog(redacted) }
        }
    }

    private func appendLog(_ text: String) {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            logLines.append(String(line))
        }
        if logLines.count > maxLogLines { logLines.removeFirst(logLines.count - maxLogLines) }
    }

    // MARK: - Helpers

    static func generatePassword() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HarnessError.spawnFailed("socket() failed") }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bindResult == 0 else { throw HarnessError.spawnFailed("bind() failed") }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let getResult = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard getResult == 0 else { throw HarnessError.spawnFailed("getsockname() failed") }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}