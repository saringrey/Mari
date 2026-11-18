import Foundation

/// What one turn of Mari's own agent needs to reach a model.
public struct NativeAgentConfiguration: Sendable {
    public var client: VeniceClient
    public var model: String
    public var dialect: ParameterDialect
    /// Sampling only. The system prompt comes from `systemPrompt`.
    public var parameters: GenerationParameters
    public var systemPrompt: String
    /// The model's context window in tokens, used to decide when to summarize.
    public var contextLength: Int
    /// Observe mode: the model is offered no tool that changes anything.
    public var readOnly: Bool
    public var maxSteps: Int

    public init(client: VeniceClient, model: String, dialect: ParameterDialect, parameters: GenerationParameters,
                systemPrompt: String, contextLength: Int, readOnly: Bool, maxSteps: Int = 40) {
        self.client = client
        self.model = model
        self.dialect = dialect
        self.parameters = parameters
        self.systemPrompt = systemPrompt
        self.contextLength = contextLength
        self.readOnly = readOnly
        self.maxSteps = maxSteps
    }
}

/// Mari's built-in coding agent: a tool loop that talks to any OpenAI-compatible endpoint
/// (a model on this Mac, or Venice) with no other program in between.
///
/// It reports through the same `HarnessEvent`s the OpenCode client produces, so the app
/// shows, gates and records both engines the same way. Anything that changes the project,
/// runs a command, or reads outside the project is first raised as a permission request.
public actor NativeAgent {
    public nonisolated let sessionID: String
    public nonisolated let directory: URL

    private let emit: @Sendable (HarnessEvent) -> Void
    private var history: [ChatMessage] = []
    private var runTask: Task<Void, Never>?
    private var waiting: [String: CheckedContinuation<PermissionDecision, Never>] = [:]
    private var alwaysAllowed: Set<String> = []
    /// First-seen content of every file a tool changed (`nil`: the file did not exist).
    private var originals: [String: String?] = [:]
    private var usage = HarnessUsage()
    private var cost = 0.0
    private var shell: Process?

    public init(sessionID: String, directory: URL, emit: @escaping @Sendable (HarnessEvent) -> Void) {
        self.sessionID = sessionID
        self.directory = Self.canonical(directory)
        self.emit = emit
    }

    public var isRunning: Bool { runTask != nil }

    /// Rebuilds the conversation from a saved transcript. Tool calls are not saved, so a
    /// restored session remembers what was said, not every file it read.
    public func seed(_ messages: [ChatMessage]) {
        guard history.isEmpty else { return }
        history = messages
    }

    // MARK: - Running

    public func send(_ text: String, configuration: NativeAgentConfiguration) {
        guard runTask == nil else { return }
        history.append(ChatMessage(role: .user, content: text))
        runTask = Task {
            await self.run(configuration)
            self.runTask = nil
        }
    }

    public func interrupt() {
        runTask?.cancel()
        shell?.terminate()
        for (_, continuation) in waiting { continuation.resume(returning: .reject) }
        waiting.removeAll()
    }

    public func resolvePermission(id: String, decision: PermissionDecision) {
        waiting.removeValue(forKey: id)?.resume(returning: decision)
    }

    private func post(_ payload: HarnessEvent.Payload) {
        emit(HarnessEvent(sessionID: sessionID, payload: payload))
    }

    private func run(_ configuration: NativeAgentConfiguration) async {
        post(.executionStarted)
        do {
            var finished = false
            for _ in 0..<configuration.maxSteps {
                try Task.checkCancellation()
                try await compactIfNeeded(configuration)
                let calls = try await step(configuration)
                if calls.isEmpty {
                    finished = true
                    break
                }
                for call in calls {
                    try Task.checkCancellation()
                    let result = await execute(call, readOnly: configuration.readOnly)
                    history.append(ChatMessage(role: .tool, content: result, toolCallID: call.id, name: call.function.name))
                }
            }
            if !finished {
                history.append(ChatMessage(role: .assistant, content: "Stopped after \(configuration.maxSteps) steps."))
                post(.textDelta(messageID: "msg-\(UUID().uuidString)",
                                text: "Stopped after \(configuration.maxSteps) steps. Send a message to continue."))
            }
            post(.executionSucceeded)
        } catch is CancellationError {
            sealDanglingToolCalls()
            post(.executionInterrupted)
        } catch VeniceError.cancelled {
            sealDanglingToolCalls()
            post(.executionInterrupted)
        } catch {
            sealDanglingToolCalls()
            if Task.isCancelled {
                post(.executionInterrupted)
            } else {
                post(.executionFailed(error: (error as? VeniceError)?.userMessage ?? error.localizedDescription))
            }
        }
    }

    /// One model call. Streams text and thinking out as they arrive and returns the tool calls it asked for.
    private func step(_ configuration: NativeAgentConfiguration) async throws -> [ToolCall] {
        let messageID = "msg-\(UUID().uuidString)"
        var request = ChatRequest(
            model: configuration.model,
            messages: [ChatMessage(role: .system, content: configuration.systemPrompt)] + history,
            stream: true,
            // Local models are given the tools as text in the system prompt and call them with
            // <tool_call> blocks, because their chat templates rarely honour structured tools.
            tools: configuration.dialect == .venice ? NativeAgentTools.definitions(readOnly: configuration.readOnly) : nil,
            veniceParameters: configuration.dialect == .venice ? VeniceParameters(includeVeniceSystemPrompt: false) : nil)
        configuration.parameters.apply(to: &request, dialect: configuration.dialect)

        var text = ""
        var partial: [Int: (id: String, name: String, arguments: String)] = [:]
        var stepUsage: TokenUsage?
        for try await event in configuration.client.streamChat(request, localDialect: configuration.dialect) {
            try Task.checkCancellation()
            switch event {
            case .delta(let delta):
                text += delta
                post(.textDelta(messageID: messageID, text: delta))
            case .reasoningDelta(let delta):
                post(.reasoningDelta(messageID: messageID, text: delta))
            case .toolCallDelta(let index, let id, let name, let argumentsDelta):
                var entry = partial[index] ?? (id: "", name: "", arguments: "")
                if let id, !id.isEmpty { entry.id = id }
                if let name, !name.isEmpty { entry.name = name }
                if let argumentsDelta { entry.arguments += argumentsDelta }
                partial[index] = entry
            case .usage(let reported):
                stepUsage = reported
            case .cost(let reported):
                cost += reported.usd
            case .finished:
                break
            }
        }

        var calls = partial.keys.sorted().compactMap { index -> ToolCall? in
            guard let entry = partial[index], !entry.name.isEmpty else { return nil }
            return ToolCall(id: entry.id.isEmpty ? "call-\(UUID().uuidString)" : entry.id,
                            function: .init(name: entry.name, arguments: entry.arguments.isEmpty ? "{}" : entry.arguments))
        }
        var spoken = text
        if calls.isEmpty {
            // Some local chat templates print the call as text instead of returning it.
            let parsed = NativeAgentTools.callsWrittenAsText(in: text)
            calls = parsed.calls
            spoken = parsed.remainder
        }
        history.append(ChatMessage(role: .assistant, content: spoken, toolCalls: calls.isEmpty ? nil : calls))

        if let stepUsage {
            usage.input += Double(stepUsage.promptTokens)
            usage.output += Double(stepUsage.completionTokens)
            usage.reasoning += Double(stepUsage.reasoningTokens ?? 0)
        } else {
            // No usage reported: estimate, so the context meter still moves.
            usage.input += Double(Self.estimatedTokens(request.messages))
            usage.output += Double(text.count / 4)
        }
        post(.usageUpdated(cost: cost, usage: usage))
        return calls
    }

    /// A stopped run can leave a tool call without its result, which most servers reject on the next request.
    private func sealDanglingToolCalls() {
        guard let index = history.lastIndex(where: { $0.role == .assistant && !($0.toolCalls ?? []).isEmpty }) else { return }
        let answered = Set(history[index...].compactMap { $0.role == .tool ? $0.toolCallID : nil })
        for call in history[index].toolCalls ?? [] where !answered.contains(call.id) {
            history.append(ChatMessage(role: .tool, content: "Not run: the user stopped the agent.",
                                       toolCallID: call.id, name: call.function.name))
        }
    }

    // MARK: - Context

    static func estimatedTokens(_ messages: [ChatMessage]) -> Int {
        let characters = messages.reduce(0) { total, message in
            total + (message.content?.count ?? 0)
                + (message.toolCalls ?? []).reduce(0) { $0 + $1.function.arguments.count + $1.function.name.count }
        }
        return characters * 10 / 35
    }

    private func compactIfNeeded(_ configuration: NativeAgentConfiguration) async throws {
        let budget = Int(Double(configuration.contextLength) * 0.70)
        let fixed = Self.estimatedTokens([ChatMessage(role: .system, content: configuration.systemPrompt)]) + 900
        guard fixed + Self.estimatedTokens(history) > budget else { return }
        // Cheapest first: old tool output is rarely needed word for word.
        let keepFrom = max(0, history.count - 8)
        for index in history.indices where index < keepFrom && history[index].role == .tool {
            if let content = history[index].content, content.count > 400 {
                history[index].content = String(content.prefix(300)) + "\n[older output shortened]"
            }
        }
        guard fixed + Self.estimatedTokens(history) > budget else { return }
        try await summarize(configuration)
    }

    /// Replaces everything but the latest exchange with a summary written by the model.
    public func compact(_ configuration: NativeAgentConfiguration) async throws {
        guard runTask == nil else { return }
        try await summarize(configuration)
    }

    private func summarize(_ configuration: NativeAgentConfiguration) async throws {
        // Keep from the last message the user sent, so no tool result is separated from its call.
        guard let lastUser = history.lastIndex(where: { $0.role == .user }), lastUser > 0 else { return }
        let older = history[..<lastUser]
        let transcript = older.map { message -> String in
            var line = "\(message.role.rawValue): \(message.content ?? "")"
            for call in message.toolCalls ?? [] { line += "\n[called \(call.function.name) \(call.function.arguments.prefix(300))]" }
            return String(line.prefix(2400))
        }.joined(separator: "\n\n")
        let limit = max(4000, configuration.contextLength * 2)
        var request = ChatRequest(
            model: configuration.model,
            messages: [
                ChatMessage(role: .system, content: "You condense a coding session so work can continue. Write a brief factual summary: the goal, what was done and to which files, what was learned, and what remains. No preamble."),
                ChatMessage(role: .user, content: String(transcript.suffix(limit))),
            ],
            stream: false,
            veniceParameters: configuration.dialect == .venice ? VeniceParameters(includeVeniceSystemPrompt: false) : nil)
        if configuration.dialect == .venice { request.maxCompletionTokens = 700 } else { request.maxTokens = 700 }
        let summary = try await configuration.client.complete(request).content
        guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        history = [ChatMessage(role: .user, content: "Summary of this session so far:\n\(summary)"),
                   ChatMessage(role: .assistant, content: "Understood. Continuing from that summary.")]
            + Array(history[lastUser...])
    }

    // MARK: - Tools

    private func execute(_ call: ToolCall, readOnly: Bool) async -> String {
        let arguments = (try? JSONDecoder().decode(JSONValue.self, from: Data(call.function.arguments.utf8)))?.objectValue
        post(.toolCalled(toolID: call.id, input: .object(arguments ?? ["arguments": .string(call.function.arguments)])))
        guard let arguments else {
            return fail(call, "The arguments were not valid JSON. Send one JSON object.")
        }
        do {
            let output: String
            switch call.function.name {
            case "read_file": output = try await readFile(arguments)
            case "list_files": output = try listFiles(arguments)
            case "search": output = try search(arguments)
            case "write_file":
                guard !readOnly else { throw ToolError("This session is read-only.") }
                output = try await writeFile(arguments)
            case "edit_file":
                guard !readOnly else { throw ToolError("This session is read-only.") }
                output = try await editFile(arguments)
            case "run_command":
                guard !readOnly else { throw ToolError("This session is read-only.") }
                output = try await runCommand(arguments)
            default:
                throw ToolError("There is no tool named \(call.function.name).")
            }
            post(.toolSuccess(toolID: call.id, content: .string(output)))
            return output
        } catch let error as ToolError {
            return fail(call, error.message)
        } catch is CancellationError {
            return fail(call, "Stopped by the user.")
        } catch {
            return fail(call, error.localizedDescription)
        }
    }

    private func fail(_ call: ToolCall, _ message: String) -> String {
        post(.toolFailed(toolID: call.id, error: message))
        return "Error: \(message)"
    }

    private struct ToolError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// One spelling per file: symlinks resolved (so /tmp and /private/tmp agree), including for a
    /// file that does not exist yet, whose existing parent is resolved instead.
    static func canonical(_ url: URL) -> URL {
        let standard = url.standardizedFileURL
        if FileManager.default.fileExists(atPath: standard.path) { return standard.resolvingSymlinksInPath() }
        let parent = standard.deletingLastPathComponent()
        guard parent.path != standard.path, parent.path != "/" else { return standard }
        return canonical(parent).appendingPathComponent(standard.lastPathComponent)
    }

    private func resolve(_ path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        return Self.canonical(expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : directory.appendingPathComponent(expanded))
    }

    private func isInsideProject(_ url: URL) -> Bool {
        let root = directory.path, target = Self.canonical(url).path
        return target == root || target.hasPrefix(root + "/")
    }

    private func relative(_ url: URL) -> String {
        let root = directory.path + "/", path = Self.canonical(url).path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }

    /// Asks the app whether an action may go ahead. The app applies the execution mode and,
    /// where that says to ask, the person decides.
    private func permit(_ action: String, _ resources: [String]) async throws {
        if alwaysAllowed.contains(action) { return }
        let id = "perm-\(UUID().uuidString)"
        let decision = await withCheckedContinuation { (continuation: CheckedContinuation<PermissionDecision, Never>) in
            waiting[id] = continuation
            post(.permissionAsked(HarnessPermissionRequest(id: id, sessionID: sessionID, action: action, resources: resources)))
        }
        try Task.checkCancellation()
        switch decision {
        case .once: return
        case .always: alwaysAllowed.insert(action)
        case .reject: throw ToolError("The user did not allow this. Do not retry it; ask what they would like instead.")
        }
    }

    private func readFile(_ arguments: [String: JSONValue]) async throws -> String {
        guard let path = arguments["path"]?.stringValue, !path.isEmpty else { throw ToolError("Give a path.") }
        let url = resolve(path)
        if !isInsideProject(url) { try await permit("read outside project", [url.path]) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw ToolError("No file at \(relative(url)).")
        }
        guard !isDirectory.boolValue else { throw ToolError("\(relative(url)) is a folder. Use list_files.") }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw ToolError("\(relative(url)) is not UTF-8 text.")
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let offset = max(1, arguments["offset"]?.intValue ?? 1)
        let limit = min(2000, max(1, arguments["limit"]?.intValue ?? 400))
        guard offset <= max(lines.count, 1) else { throw ToolError("The file has \(lines.count) lines.") }
        let slice = lines.dropFirst(offset - 1).prefix(limit)
        var output = slice.enumerated().map { "\(offset + $0.offset)\t\($0.element)" }.joined(separator: "\n")
        if output.count > 60_000 { output = String(output.prefix(60_000)) + "\n[cut: lines are very long]" }
        let last = offset + slice.count - 1
        if last < lines.count { output += "\n[lines \(offset)-\(last) of \(lines.count); pass offset to read on]" }
        return output.isEmpty ? "[the file is empty]" : output
    }

    private func remember(_ url: URL) {
        guard originals[url.path] == nil else { return }
        originals[url.path] = .some(try? String(contentsOf: url, encoding: .utf8))
    }

    private func writeFile(_ arguments: [String: JSONValue]) async throws -> String {
        guard let path = arguments["path"]?.stringValue, !path.isEmpty else { throw ToolError("Give a path.") }
        guard let content = arguments["content"]?.stringValue else { throw ToolError("Give the content to write.") }
        let url = resolve(path)
        try await permit("write", [url.path])
        remember(url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return "Wrote \(relative(url)) (\(content.count) characters)."
    }

    private func editFile(_ arguments: [String: JSONValue]) async throws -> String {
        guard let path = arguments["path"]?.stringValue, !path.isEmpty else { throw ToolError("Give a path.") }
        guard let old = arguments["old_string"]?.stringValue, !old.isEmpty,
              let new = arguments["new_string"]?.stringValue else {
            throw ToolError("Give old_string (the exact text to replace) and new_string.")
        }
        let url = resolve(path)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw ToolError("No readable text file at \(relative(url)). Use write_file to create one.")
        }
        let count = text.components(separatedBy: old).count - 1
        guard count > 0 else {
            throw ToolError("old_string was not found in \(relative(url)). It must match exactly, including spaces and line breaks. Read the file again.")
        }
        let replaceAll = arguments["replace_all"]?.boolValue ?? false
        guard count == 1 || replaceAll else {
            throw ToolError("old_string appears \(count) times in \(relative(url)). Include more surrounding text, or set replace_all.")
        }
        try await permit("edit", [url.path])
        remember(url)
        let updated: String
        if replaceAll {
            updated = text.replacingOccurrences(of: old, with: new)
        } else if let range = text.range(of: old) {
            updated = text.replacingCharacters(in: range, with: new)
        } else {
            updated = text
        }
        try updated.write(to: url, atomically: true, encoding: .utf8)
        return "Edited \(relative(url)) (\(replaceAll ? count : 1) replacement\(count == 1 || !replaceAll ? "" : "s"))."
    }

    private static let skippedFolders: Set<String> = [".git", "node_modules", ".build", "build", "DerivedData", ".venv", "__pycache__", "dist"]

    private func walk(_ root: URL, limit: Int, visit: (URL) -> Bool) {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants]) else { return }
        var seen = 0
        for case let url as URL in enumerator {
            if Self.skippedFolders.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            seen += 1
            if seen > limit || !visit(url) { return }
        }
    }

    private func matches(_ name: String, glob: String?) -> Bool {
        guard let glob, !glob.isEmpty else { return true }
        return fnmatch(glob, name, 0) == 0 || fnmatch(glob, (name as NSString).lastPathComponent, 0) == 0
    }

    private func listFiles(_ arguments: [String: JSONValue]) throws -> String {
        let root = resolve(arguments["path"]?.stringValue ?? ".")
        guard isInsideProject(root) else { throw ToolError("list_files only looks inside the project.") }
        let glob = arguments["pattern"]?.stringValue
        var found: [String] = []
        walk(root, limit: 20_000) { url in
            let name = relative(url)
            if matches(name, glob: glob) { found.append(name) }
            return found.count < 400
        }
        guard !found.isEmpty else { return "No files\(glob.map { " matching \($0)" } ?? "")." }
        return found.sorted().joined(separator: "\n") + (found.count >= 400 ? "\n[first 400 shown; narrow the pattern]" : "")
    }

    private func search(_ arguments: [String: JSONValue]) throws -> String {
        guard let pattern = arguments["pattern"]?.stringValue, !pattern.isEmpty else { throw ToolError("Give a pattern.") }
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            throw ToolError("That is not a valid regular expression.")
        }
        let root = resolve(arguments["path"]?.stringValue ?? ".")
        guard isInsideProject(root) else { throw ToolError("search only looks inside the project.") }
        let glob = arguments["glob"]?.stringValue
        var hits: [String] = []
        walk(root, limit: 20_000) { url in
            let name = relative(url)
            guard matches(name, glob: glob),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_500_000,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return true }
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let string = String(line)
                if regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil {
                    hits.append("\(name):\(number + 1): \(string.trimmingCharacters(in: .whitespaces).prefix(220))")
                    if hits.count >= 120 { return false }
                }
            }
            return true
        }
        guard !hits.isEmpty else { return "No matches for \(pattern)." }
        return hits.joined(separator: "\n") + (hits.count >= 120 ? "\n[first 120 shown; narrow the search]" : "")
    }

    private func runCommand(_ arguments: [String: JSONValue]) async throws -> String {
        guard let command = arguments["command"]?.stringValue,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolError("Give a command.") }
        try await permit("shell", [command])
        let timeout = min(600, max(1, arguments["timeout_seconds"]?.intValue ?? 120))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let collected = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty { collected.append(data) }
        }
        shell = process
        defer { shell = nil }

        let running = ProcessBox(process)
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: ToolError("Could not start the command: \(error.localizedDescription)"))
                return
            }
            let deadline = DispatchTime.now() + .seconds(timeout)
            DispatchQueue.global().asyncAfter(deadline: deadline) {
                if running.process.isRunning {
                    collected.timedOut()
                    running.process.terminate()
                }
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = pipe.fileHandleForReading.availableData
        if !rest.isEmpty { collected.append(rest) }
        try Task.checkCancellation()

        var output = collected.text()
        if output.count > 30_000 {
            output = String(output.prefix(12_000)) + "\n[… middle of the output cut …]\n" + String(output.suffix(16_000))
        }
        if collected.didTimeOut { return "\(output)\n[stopped: still running after \(timeout) seconds]" }
        let body = output.isEmpty ? "(no output)" : output
        return status == 0 ? body : "\(body)\n[exit status \(status)]"
    }

    // MARK: - Changes

    /// What this session's tools changed, as unified diffs against each file's first-seen content.
    public func diffs() -> [HarnessFileDiff] {
        originals.keys.sorted().compactMap { path -> HarnessFileDiff? in
            let original = originals[path] ?? nil
            let current = try? String(contentsOfFile: path, encoding: .utf8)
            guard original != current else { return nil }
            let name = relative(URL(fileURLWithPath: path))
            let patch = Self.unifiedDiff(old: original ?? "", new: current ?? "", name: name)
            let lines = patch.split(separator: "\n")
            let additions = lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count
            let deletions = lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
            let status = original == nil ? "added" : (current == nil ? "deleted" : "modified")
            return HarnessFileDiff(file: name, patch: patch, additions: additions, deletions: deletions, status: status)
        }
    }

    static func unifiedDiff(old: String, new: String, name: String) -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mari-diff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let before = folder.appendingPathComponent("before"), after = folder.appendingPathComponent("after")
            try old.write(to: before, atomically: true, encoding: .utf8)
            try new.write(to: after, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
            process.arguments = ["-u", "--label", "a/\(name)", "--label", "b/\(name)", before.path, after.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return ""
        }
    }
}

/// Lets the timeout closure reach the process it may need to stop.
private final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
}

/// Collects a command's output from the pipe's reading queue.
private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var timeout = false
    private static let limit = 4_000_000

    func append(_ chunk: Data) {
        lock.lock()
        if data.count < Self.limit { data.append(chunk) }
        lock.unlock()
    }

    func timedOut() {
        lock.lock()
        timeout = true
        lock.unlock()
    }

    var didTimeOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timeout
    }

    func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}

/// The tools Mari's agent offers a model, and the words that introduce them.
public enum NativeAgentTools {
    private static func tool(_ name: String, _ description: String, _ properties: [String: JSONValue],
                             required: [String]) -> ToolDefinition {
        ToolDefinition(function: .init(name: name, description: description, parameters: .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required.map(JSONValue.string)),
        ])))
    }

    private static func string(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func integer(_ description: String) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description)])
    }

    public static func definitions(readOnly: Bool) -> [ToolDefinition] {
        var tools = [
            tool("read_file", "Read a text file. Lines come back numbered.",
                 ["path": string("File path, relative to the project."),
                  "offset": integer("First line to read, starting at 1."),
                  "limit": integer("How many lines to read. Default 400.")], required: ["path"]),
            tool("list_files", "List files in the project, optionally only those matching a glob such as *.swift.",
                 ["path": string("Folder to list. Default: the project root."),
                  "pattern": string("Glob matched against each path or file name.")], required: []),
            tool("search", "Find lines matching a regular expression across the project's text files.",
                 ["pattern": string("Regular expression."),
                  "path": string("Folder to search. Default: the project root."),
                  "glob": string("Only search files matching this glob.")], required: ["pattern"]),
        ]
        guard !readOnly else { return tools }
        tools += [
            tool("write_file", "Create a file, or replace a whole file, with the given content.",
                 ["path": string("File path, relative to the project."),
                  "content": string("The complete new content.")], required: ["path", "content"]),
            tool("edit_file", "Replace exact text in a file. Read the file first; old_string must match exactly and be unique unless replace_all is set.",
                 ["path": string("File path, relative to the project."),
                  "old_string": string("The exact text to replace."),
                  "new_string": string("The text to put in its place."),
                  "replace_all": .object(["type": .string("boolean"), "description": .string("Replace every occurrence.")])],
                 required: ["path", "old_string", "new_string"]),
            tool("run_command", "Run a shell command in the project folder and return its output.",
                 ["command": string("The command line, run with zsh."),
                  "timeout_seconds": integer("Stop the command after this long. Default 120.")], required: ["command"]),
        ]
        return tools
    }

    /// The system prompt for a session: Mari's brief, where the work is, how to call a tool on
    /// this model, and anything attached.
    public static func systemPrompt(base: String, directory: String, readOnly: Bool,
                                    attachments: [String], dialect: ParameterDialect = .venice) -> String {
        var parts = [base, "Project folder: \(directory)\nPaths you give to tools are relative to it."]
        if readOnly {
            parts.append("This session is read-only: you can read, list and search, but not change files or run commands. Describe the change you would make, with the exact file and text, and tell the user to switch from Observe to Build if they want you to make it.")
        } else {
            parts.append("Read a file before editing it. After changing code, run a relevant check when one exists. If the user declines an action, do not retry it.")
        }
        // How a tool is called depends on the model. Venice models call functions natively; local
        // models get a text protocol the engine parses, because most local chat templates do not
        // support structured tool calls — without this the model only describes the tools instead
        // of using them.
        if dialect == .venice {
            parts.append("Call a tool through the function-calling interface. Never paste the tool list or their schemas back to the user; call the tools to do the work, then answer in plain language.")
        } else {
            parts.append(textToolProtocol(readOnly: readOnly))
        }
        parts.append(contentsOf: attachments.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        return parts.joined(separator: "\n\n")
    }

    /// Tools as text a local model can emit. The engine parses these `<tool_call>` blocks back out
    /// (`callsWrittenAsText`), so a model whose chat template has no structured tool support can
    /// still act instead of merely narrating its toolbox.
    static func textToolProtocol(readOnly: Bool) -> String {
        let listed = definitions(readOnly: readOnly).map { tool -> String in
            let schema = (try? JSONEncoder().encode(tool.function.parameters ?? .object([:])))
                .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "- \(tool.function.name): \(tool.function.description ?? "")\n  arguments schema: \(schema)"
        }.joined(separator: "\n")
        return """
        You act only by calling a tool. To call one, write a block exactly like this and nothing else on that line:
        <tool_call>{"name": "<tool>", "arguments": {<arguments as JSON>}}</tool_call>
        Make one tool call, then stop and wait — its result returns as a tool message before you continue. Do not guess a result, and never answer a request to do something by listing or describing these tools: call them. When the task is done and no tool is needed, reply to the user in plain language with no tool_call block.

        Available tools:
        \(listed)
        """
    }

    /// Pulls `<tool_call>{"name": …, "arguments": {…}}</tool_call>` blocks out of a reply.
    static func callsWrittenAsText(in text: String) -> (calls: [ToolCall], remainder: String) {
        guard text.contains("<tool_call>"),
              let regex = try? NSRegularExpression(pattern: "<tool_call>\\s*(\\{.*?\\})\\s*</tool_call>",
                                                   options: [.dotMatchesLineSeparators]) else { return ([], text) }
        var calls: [ToolCall] = []
        let whole = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: whole) {
            guard let range = Range(match.range(at: 1), in: text),
                  let object = (try? JSONDecoder().decode(JSONValue.self, from: Data(text[range].utf8)))?.objectValue,
                  let name = object["name"]?.stringValue else { continue }
            let arguments = object["arguments"] ?? object["parameters"] ?? .object([:])
            let encoded: String
            if case .string(let already) = arguments {
                encoded = already
            } else {
                encoded = (try? JSONEncoder().encode(arguments)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            }
            calls.append(ToolCall(id: "call-\(UUID().uuidString)", function: .init(name: name, arguments: encoded)))
        }
        guard !calls.isEmpty else { return ([], text) }
        let remainder = regex.stringByReplacingMatches(in: text, range: whole, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (calls, remainder)
    }
}
