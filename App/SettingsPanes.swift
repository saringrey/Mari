import SwiftUI
import AppKit
import MariCore

/// A heading and one line of explanation, shared by the settings panes.
struct SettingsIntro: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            Text(detail)
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 540, alignment: .leading)
        }
    }
}

/// One labelled row inside a settings panel.
struct SettingsRow<Content: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.bodySmall)
                    .foregroundStyle(Theme.text)
                if let detail {
                    Text(detail)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

private struct SwitchTrailing: View {
    @Binding var value: Bool
    var body: some View {
        Toggle("", isOn: $value)
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(Theme.accentBright)
    }
}

private struct PanelStack<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelStyle()
    }
}

/// Settings → General: the defaults that shape every launch.
struct GeneralPane: View {
    @Environment(AppState.self) private var appState
    @AppStorage("sidebarMode") private var sidebarMode = "expanded"
    @AppStorage("monitorVisible") private var monitorVisible = false
    @AppStorage("confirmDeletes") private var confirmDeletes = true

    private var workspace: Binding<AppState.WorkspaceMode> {
        Binding(get: { appState.workspaceMode }, set: { appState.workspaceMode = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsIntro(
                title: "General",
                detail: "How Mari opens and behaves. These settings apply to this Mac.")

            PanelStack {
                SettingsRow(title: "Workspace", detail: "Agent edits files and runs commands; Chat only answers.") {
                    Picker("Workspace", selection: workspace) {
                        ForEach(AppState.WorkspaceMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Sidebar", detail: "How much of the left sidebar is showing.") {
                    Picker("Sidebar", selection: $sidebarMode) {
                        Text("Full").tag("expanded")
                        Text("Icons").tag("rail")
                        Text("Hidden").tag("hidden")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Model monitor", detail: "Show the live activity pane on launch.") {
                    SwitchTrailing(value: $monitorVisible)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Confirm before deleting", detail: "Ask before a chat, session or project is removed.") {
                    SwitchTrailing(value: $confirmDeletes)
                }
            }

            PanelStack {
                SettingsRow(title: "Models", detail: "Everything about choosing and shaping a model.") {
                    Button("Open Models") { appState.openModels() }
                        .buttonStyle(.mari(.secondary, size: .small))
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Default model", detail: appState.currentModelName) {
                    Button("Change") { appState.openModels() }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
}

/// Settings → Chat: what a direct chat keeps and how it is asked.
struct ChatPane: View {
    @Environment(AppState.self) private var appState
    @AppStorage("chatTimestamps") private var chatTimestamps = false

    private var saveHistory: Binding<Bool> {
        Binding(get: { appState.savesChatHistory }, set: { appState.savesChatHistory = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsIntro(
                title: "Chat",
                detail: "Chat talks straight to a model. It keeps what you ask it to keep, and nothing more.")

            PanelStack {
                SettingsRow(title: "Save chat history", detail: "Write chats to the local database so they return after a relaunch.") {
                    SwitchTrailing(value: saveHistory)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Show timestamps", detail: "Print the time beside each message.") {
                    SwitchTrailing(value: $chatTimestamps)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Generation defaults", detail: "Sampling, context and reply length for chat.") {
                    Button("Tune") { appState.openModels(.parameters) }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "System prompt", detail: "What the model is told before the first message.") {
                    Button("Edit") { appState.openModels(.prompt) }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
            }

            Text("Chat history stays in Application Support/MariNative/mari.sqlite. Turning it off keeps new chats in memory for this launch only.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
}

/// Settings → Agent: which engine runs sessions and what it is allowed to do.
struct AgentPane: View {
    @Environment(AppState.self) private var appState

    private var harness: HarnessStore { appState.harness }

    private var engine: Binding<AgentEngine> {
        Binding(get: { harness.engine }, set: { harness.engine = $0 })
    }

    private var mode: Binding<ExecutionMode> {
        Binding(get: { harness.policy.mode }, set: { harness.policy.mode = $0 })
    }

    private var localLimit: Binding<Int> {
        Binding(
            get: { harness.localReplyLimit },
            set: { harness.localReplyLimit = max(256, min(8192, $0)) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsIntro(
                title: "Agent",
                detail: "Sessions run under one of two engines. The engine a session starts with stays with it.")

            PanelStack {
                SettingsRow(title: "Engine", detail: harness.engine.note) {
                    Picker("Engine", selection: engine) {
                        ForEach(AgentEngine.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Private agent profile", detail: "Run OpenCode apart from your signed-in account, so its provider policy does not apply.") {
                    SwitchTrailing(
                        value: Binding(get: { harness.usesPrivateProfile },
                                       set: { harness.usesPrivateProfile = $0 }))
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Execution mode", detail: "Observe reads, Build edits in a trusted project, Autonomous also runs commands.") {
                    Picker("Execution mode", selection: mode) {
                        ForEach(ExecutionMode.allCases, id: \.self) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Local reply limit", detail: "Longest reply a local model writes in one agent step.") {
                    Stepper(value: localLimit, in: 256...8192, step: 256) {
                        Text("\(harness.localReplyLimit) tokens")
                            .font(Theme.numeric)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 96, alignment: .trailing)
                    }
                    .labelsHidden()
                }
            }

            PanelStack {
                SettingsRow(title: "Skills", detail: "Instruction blocks injected into every agent session.") {
                    Button("Manage") { appState.openSettings(.skills) }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Saved conversations", detail: "Attach a past conversation as a reference.") {
                    Button("Manage") { appState.openSettings(.knowledge) }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
}

/// Settings → Usage: what this launch has spent, read from the live sessions.
struct UsagePane: View {
    @Environment(AppState.self) private var appState

    private var chatTokens: Int {
        appState.sessions.reduce(0) { $0 + $1.totalUsage.totalTokens }
    }

    private var chatCost: Double {
        appState.sessions.reduce(0) { $0 + $1.totalCostUSD }
    }

    private var agentCost: Double {
        appState.harness.sessions.reduce(0) { $0 + $1.costUSD }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsIntro(
                title: "Usage",
                detail: "Counts from the chats and agent sessions open in this launch. Nothing is fetched from a server.")

            HStack(spacing: 12) {
                statCard("Chats", value: "\(appState.sessions.count)")
                statCard("Chat tokens", value: chatTokens.formatted())
                statCard("Chat cost", value: usd(chatCost))
                statCard("Agent cost", value: usd(agentCost))
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Recent chats")
                if appState.sessions.isEmpty {
                    Text("No chats yet.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(appState.sessions.suffix(6).reversed()) { session in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(session.title)
                                    .font(Theme.bodySmall)
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 8)
                                Text("\(session.totalUsage.totalTokens.formatted()) tok")
                                    .font(Theme.numeric)
                                    .foregroundStyle(Theme.textTertiary)
                                Text(usd(session.totalCostUSD))
                                    .font(Theme.numeric)
                                    .foregroundStyle(Theme.textSecondary)
                                    .frame(width: 62, alignment: .trailing)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            if session.id != appState.sessions.suffix(6).reversed().last?.id {
                                Hairline().padding(.leading, 14)
                            }
                        }
                    }
                    .panelStyle()
                }
            }

            HStack(spacing: 12) {
                statCard("Models available", value: "\(appState.models.count)")
                statCard("On this Mac", value: "\(appState.local.models.count)")
                statCard("Skills enabled", value: "\(appState.skills.enabledCount)")
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
    }

    private func statCard(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(Theme.displayFont(size: 24))
                .foregroundStyle(Theme.text)
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .panelStyle()
    }

    private func usd(_ value: Double) -> String {
        value < 0.005 ? "$0.00" : value.formatted(.currency(code: "USD"))
    }
}

/// Settings → Privacy: what is kept, and the buttons that erase it.
struct PrivacyPane: View {
    @Environment(AppState.self) private var appState
    @AppStorage("confirmDeletes") private var confirmDeletes = true
    @State private var pendingErase: EraseTarget?

    private enum EraseTarget: Identifiable {
        case chats, knowledge, projects
        var id: Int { switch self { case .chats: return 0; case .knowledge: return 1; case .projects: return 2 } }

        var title: String {
            switch self {
            case .chats: return "Delete all chats?"
            case .knowledge: return "Delete saved conversations?"
            case .projects: return "Forget all projects?"
            }
        }

        var message: String {
            switch self {
            case .chats: return "Every chat stored on this Mac is removed. Files on disk are untouched."
            case .knowledge: return "Saved conversations used as agent references are removed."
            case .projects: return "Projects are removed from the sidebar list. Their files are untouched."
            }
        }

        var confirm: String {
            switch self {
            case .chats: return "Delete chats"
            case .knowledge: return "Delete saved"
            case .projects: return "Forget projects"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsIntro(
                title: "Privacy",
                detail: "Mari keeps chats and settings on this Mac only. There is no telemetry and no account server.")

            PanelStack {
                SettingsRow(title: "Save chat history", detail: "New chats are written to the local database.") {
                    SwitchTrailing(
                        value: Binding(get: { appState.savesChatHistory },
                                       set: { appState.savesChatHistory = $0 }))
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Chats on this Mac", detail: "\(appState.sessions.count) open") {
                    Button("Delete all…") { request(.chats) }
                        .buttonStyle(.mari(.danger, size: .small))
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Saved conversations", detail: "\(appState.knowledge.count) saved") {
                    Button("Delete all…") { request(.knowledge) }
                        .buttonStyle(.mari(.danger, size: .small))
                        .disabled(appState.knowledge.isEmpty)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Recent projects", detail: "\(appState.recentProjects.count) remembered") {
                    Button("Forget all…") { request(.projects) }
                        .buttonStyle(.mari(.danger, size: .small))
                        .disabled(appState.recentProjects.isEmpty)
                }
            }

            PanelStack {
                SettingsRow(title: "API key", detail: appState.veniceAPIKey == nil ? "Not set" : "Stored in the macOS Keychain") {
                    if appState.veniceAPIKey != nil {
                        Button("Remove") { appState.saveAPIKey("") }
                            .buttonStyle(.mari(.danger, size: .small))
                    }
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Database", detail: "mari.sqlite, with write-ahead logging") {
                    Button("Reveal") {
                        if let directory = AppPaths.dataDirectory {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory.path)
                        }
                    }
                    .buttonStyle(.mari(.quiet, size: .small))
                }
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
        .confirmationDialog(
            pendingErase?.title ?? "",
            isPresented: Binding(
                get: { pendingErase != nil },
                set: { if !$0 { pendingErase = nil } }
            ),
            presenting: pendingErase
        ) { target in
            Button(target.confirm, role: .destructive) { erase(target) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text(target.message)
        }
    }

    private func request(_ target: EraseTarget) {
        guard confirmDeletes else { erase(target); return }
        pendingErase = target
    }

    private func erase(_ target: EraseTarget) {
        switch target {
        case .chats: appState.deleteAllChats()
        case .knowledge: appState.deleteAllKnowledge()
        case .projects: appState.clearRecentProjects()
        }
    }
}

/// Settings → About: version, engine and the places this app came from.
struct AboutPane: View {
    @Environment(AppState.self) private var appState

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                MariHeartMark(color: Theme.accentBright, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Mari")
                        .font(Theme.displayFont(size: 34))
                        .foregroundStyle(Theme.text)
                    Text("A native macOS workspace for models and coding agents.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            PanelStack {
                SettingsRow(title: "Version", detail: "Built with Swift 6 and SwiftUI") {
                    Text(version)
                        .font(Theme.numeric)
                        .foregroundStyle(Theme.textSecondary)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Agent engine", detail: "Chosen in Agent settings") {
                    Text(appState.harness.engine.displayName)
                        .font(Theme.bodySmall)
                        .foregroundStyle(Theme.textSecondary)
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Plan") {
                    DeveloperBadge(size: 15)
                }
            }

            PanelStack {
                SettingsRow(title: "Venice AI", detail: "Inference for chat and the agent") {
                    Button("Open") { open("https://venice.ai") }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "OpenCode", detail: "Optional coding harness") {
                    Button("Open") { open("https://opencode.ai") }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
                Hairline().padding(.leading, 14)
                SettingsRow(title: "Diagnostics", detail: "Read-only runtime status") {
                    Button("Show") { appState.openSettings(.diagnostics) }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
            }

            Text("Mari is a developer build. It asks for nothing but the model you choose.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: 620, alignment: .leading)
    }

    private func open(_ string: String) {
        guard let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }
}