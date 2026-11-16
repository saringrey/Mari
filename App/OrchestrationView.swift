import SwiftUI
import MariCore

/// Multi-agent task board: role-based submission, dependency handoffs,
/// permission gates, and per-task lifecycle controls.
struct OrchestrationView: View {
    @Environment(AppState.self) private var appState
    @State private var role: AgentRole = .planner
    @State private var title = ""
    @State private var prompt = ""
    @State private var dependsOn: Set<UUID> = []

    private var store: OrchestrationStore { appState.orchestration }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if !store.pendingPermissions.isEmpty {
                    permissionBanner
                }
                if store.isConfigured {
                    composer
                } else {
                    setupNotice
                }
                if let error = store.errorMessage {
                    errorRow(error)
                }
                if store.tasks.isEmpty {
                    emptyState
                } else {
                    taskList
                }
            }
            .padding(Theme.contentInset)
        }
        .background(Theme.background)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Agent Team")
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            Text("Coordinated roles with dependency handoffs. Builders and testers run in isolated git worktrees; read-only roles share the workspace.")
                .font(Theme.bodySmall)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var setupNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle")
                .foregroundStyle(Theme.accentBright)
            Text("Start the agent server and open a project directory to queue tasks.")
                .font(Theme.bodySmall)
                .foregroundStyle(Theme.textSecondary)
            Spacer()
        }
        .padding(Theme.panelInset)
        .panelStyle(raised: true)
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "New Task")
            HStack(spacing: 10) {
                rolePicker
                TextField("Title (optional)", text: $title)
                    .textFieldStyle(.plain)
                    .font(Theme.bodySmall)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.pill.fill(Theme.glassFill))
                    .overlay(Theme.pill.strokeBorder(Theme.glassBorder, lineWidth: 1))
            }
            TextField("Describe the task…", text: $prompt, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .lineLimit(2...6)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.glassFill))
                .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.glassBorder, lineWidth: 1))
            HStack(spacing: 10) {
                dependencyPicker
                Spacer()
                Button {
                    submit()
                } label: {
                    Text("Queue Task")
                        .font(Theme.bodySmall.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, Theme.panelInset)
                        .padding(.vertical, 8)
                        .background(Theme.pill.fill(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.accent.opacity(0.4) : Theme.accent))
                }
                .buttonStyle(.plain)
                .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.panelInset)
        .panelStyle(raised: true)
    }

    private var rolePicker: some View {
        Menu {
            ForEach(AgentRole.allCases) { candidate in
                Button {
                    role = candidate
                } label: {
                    Text(candidate.displayName + (candidate.prefersWorktreeIsolation ? "  [worktree]" : ""))
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(role.displayName)
                    .font(Theme.bodySmall.weight(.semibold))
                    .foregroundStyle(roleColor(role))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.pill.fill(Theme.glassFill))
            .overlay(Theme.pill.strokeBorder(Theme.glassBorder, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(role.responsibilityBrief)
    }

    private var dependencyPicker: some View {
        Menu {
            if store.tasks.isEmpty {
                Text("No tasks yet")
            } else {
                ForEach(store.tasks) { task in
                    Button {
                        if dependsOn.contains(task.id) { dependsOn.remove(task.id) } else { dependsOn.insert(task.id) }
                    } label: {
                        Text((dependsOn.contains(task.id) ? "✓ " : "") + task.title + " (" + task.role.displayName + ")")
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption)
                    .foregroundStyle(Theme.accentBright)
                Text(dependsOn.isEmpty ? "Depends on…" : "\(dependsOn.count) dependenc\(dependsOn.count == 1 ? "y" : "ies")")
                    .font(Theme.bodySmall)
                    .foregroundStyle(Theme.text)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.pill.fill(Theme.glassFill))
            .overlay(Theme.pill.strokeBorder(Theme.glassBorder, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("This task waits until all selected tasks succeed, and receives their results as context.")
    }

    private func submit() {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? String(trimmedPrompt.prefix(48)) : trimmedTitle
        let deps = store.tasks.map(\.id).filter { dependsOn.contains($0) }
        Task {
            await store.submit(role: role, title: finalTitle, prompt: trimmedPrompt, dependsOn: deps)
            title = ""
            prompt = ""
            dependsOn = []
        }
    }

    // MARK: Permissions

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(store.pendingPermissions) { request in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.raised")
                            .foregroundStyle(Theme.warning)
                        Text("Permission requested: \(request.action)")
                            .font(Theme.bodySmall.weight(.semibold))
                            .foregroundStyle(Theme.text)
                        if let task = store.tasks.first(where: { $0.sessionID == request.sessionID }) {
                            Text(task.title)
                                .font(Theme.caption)
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    ForEach(request.resources, id: \.self) { resource in
                        Text(resource)
                            .font(Theme.monoSmall)
                            .foregroundStyle(Theme.textSecondary)
                            .textSelection(.enabled)
                            .lineLimit(3)
                    }
                    HStack(spacing: 8) {
                        permissionButton("Allow once", filled: true) {
                            Task { await store.reply(to: request, decision: .once) }
                        }
                        permissionButton("Always allow", filled: false) {
                            Task { await store.reply(to: request, decision: .always) }
                        }
                        permissionButton("Reject", filled: false, danger: true) {
                            Task { await store.reply(to: request, decision: .reject) }
                        }
                    }
                }
                .padding(12)
                .panelStyle(raised: true)
            }
        }
    }

    private func permissionButton(_ title: String, filled: Bool, danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.caption.weight(.semibold))
                .foregroundStyle(danger ? Theme.danger : (filled ? Theme.text : Theme.textSecondary))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.pill.fill(filled ? Theme.accent : Theme.chipFill))
                .overlay(Theme.pill.strokeBorder(danger ? Theme.danger.opacity(0.4) : Theme.chipBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Task list

    private var taskList: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Tasks")
            ForEach(store.tasks) { task in
                taskRow(task)
            }
        }
    }

    private func taskRow(_ task: AgentTask) -> some View {
        let isSelected = store.selectedTaskID == task.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusDot(color: statusColor(task.status))
                Text(task.role.displayName.uppercased())
                    .font(.system(.caption2, design: .default).weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(roleColor(task.role))
                Text(task.title)
                    .font(Theme.bodySmall.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
                Text(task.status.rawValue)
                    .font(Theme.caption)
                    .foregroundStyle(statusColor(task.status))
                if task.attempts > 1 {
                    Text("attempt \(task.attempts)")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if let branch = task.worktreeBranch {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.caption2)
                    Text(branch)
                        .font(Theme.monoSmall)
                }
                .foregroundStyle(Theme.ornament)
            }
            if let error = task.errorMessage {
                Text(error)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.danger)
                    .textSelection(.enabled)
            }
            if isSelected {
                if !task.prompt.isEmpty {
                    Text(task.prompt)
                        .font(Theme.bodySmall)
                        .foregroundStyle(Theme.textSecondary)
                        .textSelection(.enabled)
                }
                if let summary = task.resultSummary, !summary.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("RESULT")
                            .font(.system(.caption2, design: .default).weight(.semibold))
                            .tracking(1.2)
                            .foregroundStyle(Theme.textTertiary)
                        Text(summary)
                            .font(Theme.monoSmall)
                            .foregroundStyle(Theme.textSecondary)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.chipFill.opacity(0.5)))
                }
            }
            HStack(spacing: 8) {
                if !task.isTerminal {
                    rowButton("Cancel", danger: true) { Task { await store.cancel(task.id) } }
                } else {
                    rowButton("Retry") { Task { await store.retry(task.id) } }
                    rowButton("Remove", danger: true) { Task { await store.remove(task.id) } }
                }
                Spacer()
            }
        }
        .padding(Theme.panelInset)
        .panelStyle(raised: isSelected)
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(isSelected ? Theme.glassBorder : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectedTaskID = isSelected ? nil : task.id
        }
    }

    private func rowButton(_ title: String, danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.caption.weight(.semibold))
                .foregroundStyle(danger ? Theme.danger : Theme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.pill.fill(Theme.chipFill))
                .overlay(Theme.pill.strokeBorder(danger ? Theme.danger.opacity(0.4) : Theme.chipBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            MariHeartMark(color: Theme.text, size: 32)
            Text("No tasks yet")
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            Text("Queue a planner to draft an approach, then hand its plan to a builder.")
                .font(Theme.bodySmall)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private func errorRow(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text(error).font(Theme.bodySmall).textSelection(.enabled)
            Spacer()
            Button("Dismiss") { store.errorMessage = nil }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
        }
        .foregroundStyle(Theme.warning)
        .padding(12)
        .panelStyle(raised: true)
    }

    private func statusColor(_ status: AgentTask.Status) -> Color {
        switch status {
        case .queued: return Theme.textTertiary
        case .running: return Theme.accentBright
        case .succeeded: return Theme.success
        case .failed: return Theme.danger
        case .cancelled: return Theme.warning
        }
    }

    private func roleColor(_ role: AgentRole) -> Color {
        switch role {
        case .planner: return Theme.ornament
        case .builder: return Theme.accentBright
        case .reviewer: return Theme.text
        case .tester: return Theme.success
        case .researcher: return Theme.warning
        }
    }
}