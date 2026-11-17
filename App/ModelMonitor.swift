import SwiftUI
import MariCore

/// One thing the model did during a run: a stretch of thinking, a tool call, a reply, a note.
struct MonitorEvent: Identifiable, Equatable {
    enum Kind { case thinking, tool, reply, note, failure }
    enum ToolState { case running, succeeded, failed }

    let id: String
    var kind: Kind
    var title: String
    var body: String
    var result: String = ""
    var toolState: ToolState?
    var startedAt = Date()
    var endedAt: Date?
}

/// A session's live record for the monitor pane. In memory only; it restarts with the app.
@MainActor
@Observable
final class ModelMonitorLog {
    private(set) var events: [MonitorEvent] = []
    private(set) var modelName = ""
    private(set) var runStartedAt: Date?
    private(set) var runEndedAt: Date?
    private(set) var firstOutputAt: Date?
    private(set) var lastOutputAt: Date?
    /// Characters written in the current or most recent run, thinking included.
    private(set) var outputCharacters = 0
    var lastUsage: (input: Int, output: Int)?
    /// Tokens the model read on its latest step: how full its context window is right now.
    var contextTokens: Int?

    private static let limit = 400

    var isRunning: Bool { runStartedAt != nil && runEndedAt == nil }

    /// What the model is doing right now, in a word or two.
    var phase: String {
        guard isRunning else { return events.last?.kind == .failure ? "Stopped on an error" : "Idle" }
        guard let last = events.last else { return "Starting" }
        switch last.kind {
        case .thinking: return "Thinking"
        case .reply: return "Writing"
        case .tool: return last.toolState == .running ? "Running a tool" : "Working"
        case .note, .failure: return "Working"
        }
    }

    /// Rough output speed. Token counts arrive only at the end of a step, so this
    /// estimates four characters to a token while text is streaming.
    var tokensPerSecond: Double? {
        guard let first = firstOutputAt, let last = lastOutputAt, outputCharacters > 40 else { return nil }
        let seconds = last.timeIntervalSince(first)
        guard seconds > 0.4 else { return nil }
        return Double(outputCharacters) / 4 / seconds
    }

    var secondsToFirstOutput: Double? {
        guard let start = runStartedAt, let first = firstOutputAt else { return nil }
        return first.timeIntervalSince(start)
    }

    func beginRun(model: String) {
        modelName = model
        runStartedAt = Date()
        runEndedAt = nil
        firstOutputAt = nil
        lastOutputAt = nil
        outputCharacters = 0
        append(MonitorEvent(id: "run-\(UUID().uuidString)", kind: .note, title: "Sent to \(model)", body: ""))
    }

    func endRun(failed: Bool, message: String?) {
        guard runStartedAt != nil, runEndedAt == nil else { return }
        runEndedAt = Date()
        for index in events.indices where events[index].endedAt == nil { events[index].endedAt = runEndedAt }
        if failed {
            append(MonitorEvent(id: "fail-\(UUID().uuidString)", kind: .failure, title: "Run failed", body: message ?? ""))
        } else if let message {
            append(MonitorEvent(id: "end-\(UUID().uuidString)", kind: .note, title: message, body: ""))
        }
    }

    func thinking(id: String, delta: String) { stream(id: "think-" + id, kind: .thinking, title: "Thinking", delta: delta) }
    func reply(id: String, delta: String) { stream(id: "reply-" + id, kind: .reply, title: "Reply", delta: delta) }

    func toolStarted(id: String, title: String, detail: String) {
        closeOpenStreams()
        append(MonitorEvent(id: "tool-" + id, kind: .tool, title: title.isEmpty ? "Tool call" : title,
                            body: detail, toolState: .running))
    }

    func toolFinished(id: String, failed: Bool, output: String) {
        guard let index = events.lastIndex(where: { $0.id == "tool-" + id }) else { return }
        events[index].toolState = failed ? .failed : .succeeded
        events[index].result = output
        events[index].endedAt = Date()
    }

    func note(_ text: String) {
        append(MonitorEvent(id: "note-\(UUID().uuidString)", kind: .note, title: text, body: ""))
    }

    func clear() { events = [] }

    private func stream(id: String, kind: MonitorEvent.Kind, title: String, delta: String) {
        let now = Date()
        if firstOutputAt == nil { firstOutputAt = now }
        lastOutputAt = now
        outputCharacters += delta.count
        if let last = events.indices.last, events[last].id == id {
            events[last].body += delta
        } else {
            closeOpenStreams()
            append(MonitorEvent(id: id, kind: kind, title: title, body: delta))
        }
    }

    private func closeOpenStreams() {
        let now = Date()
        for index in events.indices where events[index].endedAt == nil && events[index].kind != .tool {
            events[index].endedAt = now
        }
    }

    private func append(_ event: MonitorEvent) {
        events.append(event)
        if events.count > Self.limit { events.removeFirst(events.count - Self.limit) }
    }
}

/// The right-hand pane: what the model is doing now, the settings worth changing mid-session,
/// and the project's files.
struct MonitorPane: View {
    enum Page: String, CaseIterable { case live = "Live", tune = "Tune", files = "Files" }

    @Environment(AppState.self) private var appState
    @AppStorage("monitorPage") private var pageName = Page.live.rawValue
    @AppStorage("monitorVerbose") private var verbose = true
    let appearance: WorkspaceAppearance

    private var harness: HarnessStore { appState.harness }
    private var isAgent: Bool { appState.workspaceMode == .agent }
    private var page: Page {
        let saved = Page(rawValue: pageName) ?? .live
        return saved == .files && !isAgent ? .live : saved
    }
    private var log: ModelMonitorLog? {
        isAgent ? harness.activeSession?.monitor : appState.activeSession?.monitor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Page.allCases.filter { $0 != .files || isAgent }, id: \.self) { item in
                    Button { pageName = item.rawValue } label: {
                        Text(item.rawValue)
                            .font(.system(size: 12, weight: page == item ? .semibold : .regular))
                            .foregroundStyle(page == item ? Theme.text : Theme.textSecondary)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(page == item ? Theme.selectedFill : .clear, in: Theme.rowShape)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 8)

            switch page {
            case .live: live
            case .tune: tune
            case .files: files
            }
        }
        .foregroundStyle(Theme.text)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            // Only the glass feathers, so the pane opens out of the conversation instead
            // of starting on a hard vertical rule. Rows and labels stay fully opaque.
            WorkspaceGlass(appearance: appearance)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black.opacity(0.30), location: 0.02),
                    .init(color: .black.opacity(0.78), location: 0.06),
                    .init(color: .black, location: 0.10),
                    .init(color: .black, location: 1.0),
                ], startPoint: .leading, endPoint: .trailing))
        }
    }

    // MARK: Live

    @ViewBuilder
    private var live: some View {
        if let log {
            VStack(alignment: .leading, spacing: 0) {
                status(log).padding(.horizontal, 12).padding(.bottom, 10)
                meters(log).padding(.horizontal, 12).padding(.bottom, 10)
                HStack {
                    Text("Activity").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.eyebrow)
                    Spacer()
                    Toggle("Verbose", isOn: $verbose)
                        .toggleStyle(.switch).controlSize(.mini)
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .help("Show full thinking and tool input and output")
                    if !log.events.isEmpty {
                        IconButton(systemName: "trash", label: "Clear activity", size: 22) { log.clear() }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
                feed(log)
            }
        } else {
            placeholder(isAgent ? "Open or start an agent session to watch the model work."
                                : "Open a chat to watch the model work.")
        }
    }

    private func status(_ log: ModelMonitorLog) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                StatusDot(color: log.isRunning ? Theme.accentBright : Theme.textTertiary, pulsing: log.isRunning)
                    .id(log.isRunning)
                Text(log.phase).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                if log.isRunning, let start = log.runStartedAt {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        Text(Self.clock(context.date.timeIntervalSince(start)))
                            .font(Theme.numeric).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            Text(appState.currentModelName)
                .font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                .lineLimit(1).truncationMode(.middle)
            Text(runtimeLine).font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(1)
        }
    }

    private var runtimeLine: String {
        if let model = appState.selectedLocalModel {
            if let endpoint = appState.local.endpoint, appState.local.activeModelID == model.id {
                return "\(endpoint.runtime.displayName) on this Mac, port \(endpoint.port)"
            }
            return "On this Mac, not loaded"
        }
        return isAgent && activeEngine == .openCode ? "Venice through OpenCode" : "Venice"
    }

    /// The engine behind the open agent session, or the one a new session would get.
    private var activeEngine: AgentEngine {
        harness.activeSession.map { AgentEngine.of(sessionID: $0.id) } ?? harness.engine
    }

    private func meters(_ log: ModelMonitorLog) -> some View {
        let usage = usageNumbers(log)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 0) {
                meter("Speed", log.tokensPerSecond.map { "≈\(Int($0.rounded())) tok/s" } ?? "–")
                meter("First output", log.secondsToFirstOutput.map { String(format: "%.1fs", $0) } ?? "–")
            }
            HStack(alignment: .top, spacing: 0) {
                meter(isAgent ? "In, session" : "In", usage.input.map { $0.formatted(.number.notation(.compactName)) } ?? "–")
                meter(isAgent ? "Out, session" : "Out", usage.output.map { $0.formatted(.number.notation(.compactName)) } ?? "–")
                if let cost = usage.cost, cost > 0 { meter("Cost", String(format: "$%.4f", cost)) }
            }
            if let input = isAgent ? log.contextTokens : usage.input, let window = contextWindow, window > 0 {
                let fraction = min(1, Double(input) / Double(window))
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Context").font(Theme.caption).foregroundStyle(Theme.textTertiary)
                        Spacer()
                        Text("\(Int((fraction * 100).rounded()))% of \(window.formatted(.number.notation(.compactName)))")
                            .font(Theme.numeric).foregroundStyle(Theme.textSecondary)
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Theme.chipFill)
                            Rectangle().fill(fraction > 0.85 ? Theme.warning : Theme.accent)
                                .frame(width: geometry.size.width * fraction)
                        }
                    }
                    .frame(height: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5))
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private func meter(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(Theme.caption).foregroundStyle(Theme.textTertiary)
            Text(value).font(.system(size: 13, weight: .medium, design: .monospaced)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func usageNumbers(_ log: ModelMonitorLog) -> (input: Int?, output: Int?, cost: Double?) {
        if isAgent, let session = harness.activeSession {
            return (session.usage.map { Int($0.input) } ?? log.lastUsage?.input,
                    session.usage.map { Int($0.output) } ?? log.lastUsage?.output, session.costUSD)
        }
        if let session = appState.activeSession, session.totalUsage.promptTokens + session.totalUsage.completionTokens > 0 {
            return (session.totalUsage.promptTokens, session.totalUsage.completionTokens, session.totalCostUSD)
        }
        return (log.lastUsage?.input, log.lastUsage?.output, nil)
    }

    private var contextWindow: Int? {
        if let model = appState.selectedLocalModel { return appState.agentContextLength(for: model) }
        return appState.selectedVeniceModel.map(\.contextTokens)
    }

    private func feed(_ log: ModelMonitorLog) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if log.events.isEmpty {
                        Text("Nothing yet. Thinking, tool calls and replies appear here as they happen.")
                            .font(Theme.caption).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(log.events) { event in
                        MonitorEventRow(event: event, verbose: verbose).id(event.id)
                    }
                    Color.clear.frame(height: 1).id("monitor-end")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .onChange(of: log.events.last?.body.count) { proxy.scrollTo("monitor-end", anchor: .bottom) }
            .onChange(of: log.events.count) { proxy.scrollTo("monitor-end", anchor: .bottom) }
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: Tune

    private var tune: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isAgent { agentTuning } else { chatTuning }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var chatTuning: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Changes apply to the next reply.").font(Theme.caption).foregroundStyle(Theme.textSecondary)
            HStack(spacing: 6) {
                preset("Precise", temperature: 0.2, topP: 0.9)
                preset("Balanced", temperature: 0.7, topP: 0.95)
                preset("Loose", temperature: 1.1, topP: 1.0)
            }
            if let session = appState.activeSession, session.messages.contains(where: { $0.role == .user }) {
                Button {
                    Task {
                        guard let route = try? await appState.chatRoute() else { return }
                        session.retryLast(route: route, parameters: appState.chatGeneration)
                    }
                } label: {
                    Label("Ask the last message again", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.mari(.secondary, size: .small))
                .disabled(session.isStreaming)
                .help("Replaces the last reply with a new one made with the settings below")
            }
        }
        ParameterEditor(compact: true)
    }

    private func preset(_ name: String, temperature: Double, topP: Double) -> some View {
        let active = appState.generation[.temperature] == temperature && appState.generation[.topP] == topP
        return Button(name) {
            appState.generation[.temperature] = temperature
            appState.generation[.topP] = topP
        }
        .buttonStyle(.mari(active ? .primary : .secondary, size: .small))
        .help("Temperature \(temperature.formatted()), top-p \(topP.formatted())")
    }

    @ViewBuilder
    private var agentTuning: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How far the agent may act").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.eyebrow)
            HStack(spacing: 6) {
                ForEach(ExecutionMode.allCases, id: \.self) { mode in
                    Button(mode.displayName) { harness.policy.mode = mode }
                        .buttonStyle(.mari(harness.policy.mode == mode ? .primary : .secondary, size: .small))
                }
            }
            .disabled(harness.hasActiveWork)
            Text("Observe reads only. Build edits the project and asks before commands. Autonomous also runs routine commands.")
                .font(Theme.caption).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if activeEngine == .mari {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sampling").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.eyebrow)
                Text("Applies to the agent's next step.").font(Theme.caption).foregroundStyle(Theme.textTertiary)
                HStack(spacing: 6) {
                    preset("Precise", temperature: 0.2, topP: 0.9)
                    preset("Balanced", temperature: 0.7, topP: 0.95)
                    preset("Loose", temperature: 1.1, topP: 1.0)
                }
                ParameterEditor(compact: true, showsPrompt: false)
            }
            if appState.selectedLocalModel != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Local model").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.eyebrow)
                    LoadOptionsEditor(compact: true)
                }
                .disabled(harness.hasActiveWork)
            }
        } else if let model = appState.selectedLocalModel {
            VStack(alignment: .leading, spacing: 8) {
                Text("Local model").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.eyebrow)
                HStack {
                    Text("Reply limit").font(Theme.caption)
                    Spacer()
                    Text("\(harness.localReplyLimit.formatted()) tokens").font(Theme.monoSmall).foregroundStyle(Theme.accentBright)
                }
                Slider(value: Binding(get: { Double(harness.localReplyLimit) },
                                      set: { harness.localReplyLimit = Int(($0 / 256).rounded()) * 256 }),
                       in: 256...8192)
                    .controlSize(.small)
                    .accessibilityLabel("Reply limit")
                ReadoutRow(label: "Context budget", value: appState.agentContextLength(for: model).formatted())
                Text("The reply limit applies from your next message; the agent server restarts to pick it up.")
                    .font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                LoadOptionsEditor(compact: true)
            }
            .disabled(harness.hasActiveWork)
        } else {
            Text("OpenCode chooses sampling for Venice models in agent sessions. Chat exposes every sampling setting.")
                .font(Theme.caption).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Button("All model settings") { appState.openModels(.parameters) }
            .buttonStyle(.mari(.quiet, size: .small))
    }

    // MARK: Files

    private var files: some View {
        VStack(alignment: .leading, spacing: 6) {
            if harness.projectDirectory != nil {
                HStack {
                    Text(harness.projectDirectory.map { ($0 as NSString).lastPathComponent } ?? "")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.eyebrow).lineLimit(1)
                    Spacer()
                    IconButton(systemName: "arrow.clockwise", label: "Refresh file tree", size: 22) { appState.files.reload() }
                }
                .padding(.horizontal, 12)
                FileBrowserView()
            } else {
                placeholder("Add a project to browse its files.")
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(Theme.caption).foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct MonitorEventRow: View {
    let event: MonitorEvent
    let verbose: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 13)
                    .accessibilityHidden(true)
                Text(event.title)
                    .font(event.kind == .tool ? Theme.monoSmall : .system(size: 11.5, weight: .medium))
                    .foregroundStyle(event.kind == .note ? Theme.textSecondary : Theme.text)
                    .lineLimit(verbose || expanded ? 3 : 1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(timing).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textTertiary)
            }
            if showsBody {
                Text(shown(event.body))
                    .font(event.kind == .reply ? Theme.caption : Theme.monoSmall)
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 19)
            }
            if showsBody, !event.result.isEmpty {
                Text(shown(event.result))
                    .font(Theme.monoSmall)
                    .foregroundStyle(event.toolState == .failed ? Theme.danger : Theme.textTertiary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 19)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if hasDetail { expanded.toggle() } }
        .accessibilityElement(children: .combine)
    }

    private var hasDetail: Bool { !event.body.isEmpty || !event.result.isEmpty }
    private var showsBody: Bool { hasDetail && (verbose || expanded || event.kind == .failure) }

    /// The tail while streaming, so the newest text is what stays on screen.
    private func shown(_ text: String) -> String {
        let cap = expanded ? 4000 : 900
        guard text.count > cap else { return text }
        return event.endedAt == nil ? "…" + text.suffix(cap) : text.prefix(cap) + "…"
    }

    private var icon: String {
        switch event.kind {
        case .thinking: return "brain"
        case .reply: return "text.alignleft"
        case .note: return "arrow.turn.down.right"
        case .failure: return "exclamationmark.triangle"
        case .tool:
            switch event.toolState {
            case .failed: return "xmark.circle"
            case .succeeded: return "checkmark.circle"
            default: return "wrench.and.screwdriver"
            }
        }
    }

    private var tint: Color {
        switch event.kind {
        case .failure: return Theme.danger
        case .tool: return event.toolState == .failed ? Theme.danger : (event.toolState == .succeeded ? Theme.success : Theme.accentBright)
        case .thinking: return Theme.accentBright
        default: return Theme.textTertiary
        }
    }

    private var timing: String {
        guard let end = event.endedAt else { return event.kind == .note ? "" : "live" }
        let seconds = end.timeIntervalSince(event.startedAt)
        return seconds < 0.05 ? "" : String(format: "%.1fs", seconds)
    }
}
