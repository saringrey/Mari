import Foundation
import Darwin
import Synchronization

/// Honest, measurable progress reported by `hf download` itself: the fraction of files
/// fetched. `nil` fraction means the bar has not appeared yet (connecting) — the UI shows
/// indeterminate progress rather than inventing a number.
public struct DownloadProgress: Sendable, Equatable {
    public var fraction: Double?
    public var completedFiles: Int
    public var totalFiles: Int

    public init(fraction: Double?, completedFiles: Int, totalFiles: Int) {
        self.fraction = fraction
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
    }

    /// Parses the last `Fetching N files: P%|…| n/N` bar in a chunk of `hf` stderr.
    /// The chunk may hold many carriage-return-separated updates; the newest wins.
    public static func parse(_ text: String) -> DownloadProgress? {
        let clean = text.replacingOccurrences(of: #"\u{001B}\[[0-9;]*m"#, with: "", options: .regularExpression)
        let pattern = #"Fetching (\d+) files:\s+(\d+)%\|[^|]*\|\s*(\d+)/(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(clean.startIndex..., in: clean)
        guard let match = regex.matches(in: clean, range: range).last,
              let percent = Range(match.range(at: 2), in: clean),
              let done = Range(match.range(at: 3), in: clean),
              let total = Range(match.range(at: 4), in: clean),
              let fraction = Double(clean[percent]),
              let completed = Int(clean[done]),
              let totalFiles = Int(clean[total]), totalFiles > 0 else { return nil }
        return DownloadProgress(fraction: fraction / 100.0, completedFiles: completed, totalFiles: totalFiles)
    }
}

public enum ModelDownloadError: Error, Sendable, Equatable {
    case runtimeMissing
    case spawnFailed(String)
    case failed(String)
    case cancelled
    case busy

    public var userMessage: String {
        switch self {
        case .runtimeMissing:
            return "The Hugging Face CLI (hf) is not installed. Install it with: brew install hf"
        case .spawnFailed(let detail): return "The download could not start. \(detail)"
        case .failed(let detail): return detail
        case .cancelled: return "Download cancelled."
        case .busy: return "Another download is already running."
        }
    }
}

/// Downloads models from Hugging Face into the cache `LocalModelScanner` already reads,
/// so a finished download appears under "On this Mac" and can be loaded with no extra step.
///
/// Uses the installed `hf` CLI (verified: `hf download`, `hf cache rm`). One download runs
/// at a time; cancelling terminates only the owned `hf` process, and a partial download
/// resumes on the next attempt. Every process is stopped on app quit.
public actor ModelDownloader {
    public enum State: Sendable, Equatable {
        case idle
        case downloading
        case finished
        case failed(String)
        case cancelled
    }

    public private(set) var state: State = .idle
    public private(set) var progress: DownloadProgress?
    public private(set) var activeRepoID: String?

    private var process: Process?
    private var continuation: CheckedContinuation<Int32, Error>?
    private var cancelled = false
    private var outputBuffer = ""
    private let ownedPID = Mutex<pid_t>(0)

    public init() {}

    // MARK: Arguments (pure, unit-tested)

    public static func downloadArguments(repoID: String) -> [String] {
        ["download", repoID, "--max-workers", "4"]
    }

    public static func deleteArguments(repoID: String) -> [String] {
        ["cache", "rm", "model/\(repoID)", "--yes"]
    }

    /// Finds the `hf` executable the same way `LocalRuntimeLocator` finds runtimes.
    public static func locateHF(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        var directories = ["/opt/homebrew/bin", "/usr/local/bin",
                           home.appendingPathComponent(".local/bin").path,
                           home.appendingPathComponent("bin").path, "/usr/bin"]
        for entry in (environment["PATH"] ?? "").split(separator: ":").map(String.init) where !directories.contains(entry) {
            directories.append(entry)
        }
        return hfPath(in: directories)
    }

    /// First executable `hf` in the given directories, in order.
    public static func hfPath(in directories: [String]) -> String? {
        for directory in directories {
            let candidate = (directory as NSString).appendingPathComponent("hf")
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    // MARK: Download

    public func download(repoID: String, executable: String) async throws {
        guard state != .downloading else { throw ModelDownloadError.busy }
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            state = .failed(ModelDownloadError.runtimeMissing.userMessage)
            throw ModelDownloadError.runtimeMissing
        }
        cancelled = false
        progress = nil
        outputBuffer = ""
        activeRepoID = repoID
        state = .downloading

        let code: Int32
        do {
            code = try await run(executable: executable, arguments: Self.downloadArguments(repoID: repoID))
        } catch {
            activeRepoID = nil
            let failure = (error as? ModelDownloadError) ?? .spawnFailed(error.localizedDescription)
            state = .failed(failure.userMessage)
            throw failure
        }
        activeRepoID = nil
        if cancelled {
            state = .cancelled
            throw ModelDownloadError.cancelled
        }
        if code == 0 {
            let total = progress?.totalFiles ?? 0
            progress = DownloadProgress(fraction: 1, completedFiles: total, totalFiles: total)
            state = .finished
        } else {
            let message = "The download failed (hf status \(code)). \(outputTail())"
            state = .failed(message)
            throw ModelDownloadError.failed(message)
        }
    }

    /// Stops the running download. The partial files stay in the cache and resume next time.
    public func cancel() {
        guard state == .downloading else { return }
        cancelled = true
        let pid = ownedPID.withLock { $0 }
        guard pid > 1 else { return }
        kill(pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }

    // MARK: Delete

    public func delete(repoID: String, executable: String) async throws {
        guard state != .downloading else { throw ModelDownloadError.busy }
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw ModelDownloadError.runtimeMissing
        }
        outputBuffer = ""
        let code = try await run(executable: executable, arguments: Self.deleteArguments(repoID: repoID))
        guard code == 0 else {
            throw ModelDownloadError.failed("Could not remove \(repoID). \(outputTail())")
        }
    }

    /// Synchronous kill for app termination, when there is no time to await.
    public nonisolated func emergencyStop() {
        let pid = ownedPID.withLock { $0 }
        guard pid > 1 else { return }
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline, kill(pid, 0) == 0 { usleep(50_000) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    // MARK: Process plumbing

    private func run(executable: String, arguments: [String]) async throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOME"] = NSHomeDirectory()
        environment.removeValue(forKey: "HF_HUB_OFFLINE")   // a download must reach the Hub
        environment["HF_HUB_DISABLE_TELEMETRY"] = "1"
        proc.environment = environment

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { await self?.ingest(text) }
        }
        proc.terminationHandler = { [weak self] finished in
            pipe.fileHandleForReading.readabilityHandler = nil
            let code = finished.terminationStatus
            Task { await self?.handleExit(code: code) }
        }

        // Store the continuation before running so a fast exit cannot resume a nil one.
        let code = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int32, Error>) in
            self.continuation = cont
            self.process = proc
            do {
                try proc.run()
                self.ownedPID.withLock { $0 = proc.processIdentifier }
            } catch {
                self.continuation = nil
                self.process = nil
                cont.resume(throwing: ModelDownloadError.spawnFailed(error.localizedDescription))
            }
        }
        process = nil
        ownedPID.withLock { $0 = 0 }
        return code
    }

    private func ingest(_ text: String) {
        outputBuffer += text
        if outputBuffer.count > 12_000 { outputBuffer = String(outputBuffer.suffix(6_000)) }
        if let parsed = DownloadProgress.parse(text) { progress = parsed }
    }

    private func handleExit(code: Int32) {
        let cont = continuation
        continuation = nil
        cont?.resume(returning: code)
    }

    private func outputTail() -> String {
        let clean = outputBuffer.replacingOccurrences(of: #"\u{001B}\[[0-9;]*m"#, with: "", options: .regularExpression)
        return clean.split(whereSeparator: \.isNewline).suffix(2).joined(separator: " ").prefix(300).description
    }
}