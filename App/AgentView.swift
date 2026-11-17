import SwiftUI
import MariCore

/// Agent conversation: streamed messages, tool-call timeline, permission gates, diff review.
struct AgentView: View {
    @Environment(AppState.self) private var appState
    let session: AgentSession
    @State private var composerText = ""
    @State private var attachments: [ComposerAttachment] = []
    @State private var showDiff = false
    @State private var sending = false
    @FocusState private var focused: Bool

    private var harness: HarnessStore { appState.harness }
    private var pendingPermissions: [HarnessPermissionRequest] {
        harness.pendingPermissions.filter { $0.sessionID == session.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !pendingPermissions.isEmpty {
                permissionBanner
            }
            if session.messages.isEmpty && session.tools.isEmpty {
                EmptyStateView(title: "Ask anything. Zero restrictions.") {
                    if let directory = session.directory {
                        Text((directory as NSString).abbreviatingWithTildeInPath)
                            .font(Theme.monoSmall).foregroundStyle(Theme.textTertiary)
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 460, alignment: .leading)
                    }
                    if let error = session.errorMessage { errorRow(error).frame(maxWidth: 460) }
                }
            } else {
                transcript
            }
            composer
        }
        .sheet(isPresented: $showDiff) {
            DiffReviewView(diffs: session.diffs)
        }
        .onChange(of: session.unsentDraft, initial: true) {
            guard !session.unsentDraft.isEmpty else { return }
            if composerText.isEmpty {
                composerText = session.unsentDraft
            }
            session.unsentDraft = ""
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(session.messages) { message in
                        // Only the newest message can still be arriving; earlier ones are done
                        // even while the run goes on to its next step.
                        AgentMessageRow(message: message,
                                        isLive: session.isRunning && message.id == session.messages.last?.id)
                            .id(message.id)
                    }
                    if !session.tools.isEmpty {
                        toolTimeline
                    }
                    if let error = session.errorMessage {
                        errorRow(error)
                    }
                }
                .readingColumn()
                .padding(.horizontal, Theme.contentInset)
                .padding(.vertical, 20)
            }
            .scrollEdgeFade()
            .onChange(of: session.messages.last?.text, initial: true) {
                if let last = session.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onChange(of: session.tools.count) {
                if let last = session.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    // MARK: Permissions

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(pendingPermissions) { request in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.raised")
                            .foregroundStyle(Theme.warning)
                        Text("Permission requested: \(request.action)")
                            .font(Theme.bodySmall.weight(.semibold))
                            .foregroundStyle(Theme.text)
                    }
                    ForEach(request.resources, id: \.self) { resource in
                        Text(resource)
                            .font(Theme.monoSmall)
                            .foregroundStyle(Theme.textSecondary)
                            .textSelection(.enabled)
                            .lineLimit(3)
                    }
                    HStack(spacing: 8) {
                        Button("Allow once") { Task { await harness.reply(to: request, decision: .once) } }
                            .buttonStyle(.mari(size: .small))
                        Button("Always") { Task { await harness.reply(to: request, decision: .always) } }
                            .buttonStyle(.mari(.secondary, size: .small))
                            .help("Allow this action for the rest of the session")
                        Spacer(minLength: 8)
                        Button("Reject") { Task { await harness.reply(to: request, decision: .reject) } }
                            .buttonStyle(.mari(.danger, size: .small))
                    }
                }
                .padding(14)
                .background(Theme.warning.opacity(0.10), in: Theme.cardShape)
            }
        }
        .readingColumn()
        .padding(.horizontal, Theme.contentInset)
        .padding(.top, 12)
    }

    // MARK: Tool timeline

    private var toolTimeline: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(title: "Tool Activity")
                .padding(.bottom, 6)
            ForEach(session.tools.suffix(12)) { tool in
                HStack(spacing: 8) {
                    StatusDot(color: tool.state == .running ? Theme.accentBright : (tool.state == .success ? Theme.success : Theme.danger))
                    Text(tool.input)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    if tool.state == .failed, let output = tool.output {
                        Text(output.prefix(60))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.danger)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.hoverFill, in: Theme.rowShape)
            }
        }
        .padding(14)
        .panelStyle()
    }

    private func errorRow(_ error: String) -> some View {
        NoticeRow(text: error)
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if session.isRunning || sending {
                WorkingStatusLine(seed: abs(session.id.hashValue % 97))
                    .transition(.opacity)
            }
            if !attachments.isEmpty {
                AttachmentChips(attachments: $attachments)
            }
            TextField("Whats the move?", text: $composerText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.mono)
                .foregroundStyle(Theme.text)
                .lineLimit(2...8)
                .focused($focused)
                .onSubmit(transmit)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.background.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.text.opacity(focused ? 0.16 : 0.07), lineWidth: 1))
                .animation(Theme.quick, value: focused)
            HStack(spacing: 8) {
                ComposerCircleButton(systemName: "plus", label: "Attach files") {
                    attachments.append(contentsOf: AttachmentPicker.choose())
                }
                executionModePicker
                knowledgePicker
                skillsMenu
                Spacer(minLength: 6)
                if !session.diffs.isEmpty {
                    ComposerCircleButton(systemName: "doc.text.magnifyingglass",
                                         label: "Review changes (\(session.diffs.count) files)") { showDiff = true }
                }
                ModelSelector()
                    .layoutPriority(1)
                if sending {
                    ProgressView().controlSize(.small).accessibilityLabel("Preparing agent")
                } else if session.isRunning {
                    CyberSendButton(kind: .stop, label: "Stop agent") {
                        Task { await harness.interrupt(session) }
                    }
                } else {
                    CyberSendButton(
                        label: "Send task (⏎)",
                        isEnabled: !harness.isPreparing
                            && (!composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty),
                        action: transmit)
                }
            }
        }
        .composerCard(focused: focused)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var executionModePicker: some View { ExecutionModePicker() }

    private var knowledgePicker: some View {
        let active = appState.knowledge.first { $0.id == session.memoryID }
        return MenuButton(minWidth: 230) {
            var entries: [MenuEntry] = []
            if let active {
                entries.append(.item("Detach \(active.title)", icon: "xmark") { appState.attachKnowledge(nil, to: session) })
                entries.append(.separator)
            }
            if !appState.knowledge.isEmpty {
                entries.append(.header("Saved conversations"))
                entries.append(contentsOf: appState.knowledge.map { entry in
                    .item(entry.title, checked: entry.id == session.memoryID) { appState.attachKnowledge(entry, to: session) }
                })
                entries.append(.separator)
            }
            entries.append(.item("Manage saved conversations…", icon: "books.vertical") { appState.openSettings(.knowledge) })
            entries.append(.item("Compact session context", icon: "arrow.down.right.and.arrow.up.left",
                                 disabled: session.messages.isEmpty) { Task { await harness.compact(session, app: appState) } })
            return entries
        } label: {
            Image(systemName: active == nil ? "books.vertical" : "books.vertical.fill")
                .font(.system(size: 12))
                .foregroundStyle(active == nil ? Theme.textTertiary : Theme.accentBright)
                .frame(width: 24, height: 24)
        }
        .accessibilityLabel("Session knowledge")
        .help(active.map { "Attached: \($0.title)" } ?? "Attach a saved conversation as reference for this model")
        .disabled(harness.hasActiveWork)
    }

    private var skillsMenu: some View {
        let store = appState.skills
        let count = store.enabledCount
        return MenuButton(minWidth: 210) {
            var entries: [MenuEntry] = store.skills.map { skill in
                .item(skill.title, checked: skill.isEnabled) { store.toggle(skill) }
            }
            if !entries.isEmpty { entries.append(.separator) }
            entries.append(.item("Manage skills…", icon: "square.stack.3d.up") { appState.openSettings(.skills) })
            return entries
        } label: {
            HStack(spacing: 4) {
                Image(systemName: count > 0 ? "square.stack.3d.up.fill" : "square.stack.3d.up").font(.system(size: 12))
                if count > 0 { Text("\(count)").font(Theme.numeric) }
            }
            .foregroundStyle(count > 0 ? Theme.accentBright : Theme.textTertiary)
            .frame(height: 24)
        }
        .accessibilityLabel("Agent skills: \(count) enabled")
        .help(count > 0 ? "\(count) skill(s) active — injected into the agent's context" : "Enable skills to shape how the agent writes and reasons")
        .disabled(harness.hasActiveWork)
    }

    private func transmit() {
        let typed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = attachments
        let text = [typed, AttachmentPicker.contextBlock(attached)]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        guard !text.isEmpty, !session.isRunning, !sending, !harness.isPreparing else { return }
        composerText = ""
        attachments = []
        sending = true
        Task {
            let accepted = await harness.send(text, in: session, app: appState)
            if !accepted {
                if composerText.isEmpty { composerText = typed }
                attachments = attached
            }
            sending = false
        }
    }
}

/// Observe / Build / Autonomous: how far the agent may act. Shared by the agent composer
/// and the composer that starts a new agent session.
struct ExecutionModePicker: View {
    @Environment(AppState.self) private var appState

    private var harness: HarnessStore { appState.harness }

    var body: some View {
        MenuButton(minWidth: 160) {
            ExecutionMode.allCases.map { mode in
                .item(mode.displayName, checked: harness.policy.mode == mode) { harness.policy.mode = mode }
            }
        } label: {
            HStack(spacing: 4) {
                Text(harness.policy.mode.displayName).font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.accentBright)
            .padding(.horizontal, 8).frame(height: 24)
            .background(Theme.selectedFill, in: Theme.rowShape)
        }
        .accessibilityLabel("Execution mode: \(harness.policy.mode.displayName)")
        .help("Observe reads only. Build edits the project and asks before commands. Autonomous can run routine commands.")
        .disabled(harness.hasActiveWork)
    }
}

/// The line above the agent composer while it works. Almost always "Working…" — the
/// odd joke is there so a long task is not a metronome.
struct WorkingStatusLine: View {
    var seed = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let phrases = [
        "Working…", "Working…", "Working…", "On it…", "Working…",
        "Still working…", "Working…", "One moment…",
        "Casting spells…", "Making sure my dog has water…", "Arguing with the compiler…",
        "Consulting the rubber duck…", "Untangling the spaghetti…", "Sharpening pencils…",
        "Turning it off and on again…", "Reading the fine print…", "Bribing the tests…",
        "Doing things, probably…",
    ]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 4.2)) { context in
            let tick = Int(context.date.timeIntervalSinceReferenceDate / 4.2)
            let index = (tick &+ seed) % Self.phrases.count
            HStack(spacing: 8) {
                SiriWaveIndicator(width: 64, height: 18, intensity: 0.85)
                Text(Self.phrases[abs(index)])
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Working")
        }
    }
}

struct AgentMessageRow: View {
    let message: AgentSession.Message
    var isLive = false

    var body: some View {
        MessageRow(speaker: speaker, text: message.text, isStreaming: message.isStreaming && isLive,
                   reasoning: message.reasoning)
    }

    private var speaker: MessageRow.Speaker {
        switch message.role {
        case .system: return .system
        case .user: return .person
        case .assistant: return .assistant(name: "Agent")
        }
    }
}

/// Unified-diff review with per-file addition/deletion counts.
struct DiffReviewView: View {
    let diffs: [HarnessFileDiff]
    @Environment(\.dismiss) private var dismiss
    @State private var selectedFile: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Changes")
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.mari(.secondary, size: .small))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Theme.contentInset)
            .padding(.vertical, 14)
            Hairline()
            if diffs.isEmpty {
                Spacer()
                Text("No file changes in this session.")
                    .font(Theme.bodySmall)
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
            } else {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(diffs) { diff in
                            Button {
                                selectedFile = diff.file
                            } label: {
                                HStack(spacing: 6) {
                                    Text(diff.file)
                                        .font(Theme.monoSmall)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("+\(diff.additions)")
                                        .font(Theme.numeric)
                                        .foregroundStyle(Theme.success)
                                    Text("−\(diff.deletions)")
                                        .font(Theme.numeric)
                                        .foregroundStyle(Theme.danger)
                                }
                                .foregroundStyle(selectedFile == diff.file ? Theme.text : Theme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .rowHighlight(selected: (selectedFile ?? diffs.first?.file) == diff.file)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    .padding(8)
                    .frame(width: 260)
                    .background(Theme.backgroundDeep)
                    Hairline(vertical: true)
                    ScrollView {
                        if let file = selectedFile ?? diffs.first?.file,
                           let diff = diffs.first(where: { $0.file == file }) {
                            DiffPatchView(patch: diff.patch)
                                .padding(Theme.panelInset)
                        }
                    }
                }
            }
        }
        .frame(width: 860, height: 560)
        .background(Theme.background)
    }
}

struct DiffPatchView: View {
    let patch: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(patch.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : String(line))
                    .font(Theme.monoSmall)
                    .foregroundStyle(color(for: String(line)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 1)
                    .background(background(for: String(line)))
            }
        }
        .textSelection(.enabled)
    }

    private func color(for line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return Theme.success }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return Theme.danger }
        if line.hasPrefix("@@") { return Theme.accentBright }
        return Theme.textSecondary
    }

    private func background(for line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return Theme.success.opacity(0.08) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return Theme.danger.opacity(0.08) }
        return .clear
    }
}
