import SwiftUI
import MariCore

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var serverInfo: HarnessServerInfo?

    @Environment(\.dismiss) private var dismiss
    /// The standalone Settings window (⌘,) has its own close button; the sheet needs one.
    var showsCloseButton = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MariHeartMark(color: Theme.text, size: 22)
                Text("Settings")
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                Spacer()
                if showsCloseButton {
                    IconButton(systemName: "xmark", label: "Close settings", size: 26) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            HStack(spacing: 0) {
                rail.frame(width: 190)
                if appState.settingsPane == .mcp {
                    MCPView(embedded: true)
                } else {
                    ScrollView {
                        Group {
                            switch appState.settingsPane {
                            case .account: AccountPane()
                            case .general: GeneralPane()
                            case .appearance: WorkspaceAppearancePane()
                            case .chat: ChatPane()
                            case .agent: AgentPane()
                            case .skills: SkillsPane()
                            case .marketplaces: MarketplaceBrowser(scrolling: false)
                            case .knowledge: knowledgePane
                            case .mcp: EmptyView()
                            case .usage: UsagePane()
                            case .privacy: PrivacyPane()
                            case .diagnostics: diagnosticsSection
                            case .about: AboutPane()
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .background(Theme.background)
        .tint(Theme.accentBright)
        .hintHost()
        .menuHost()
        .task { await refreshDiagnostics() }
    }

    // MARK: Rail

    private var rail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(AppState.SettingsCategory.allCases) { category in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(category.rawValue)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .textCase(.uppercase)
                            .tracking(0.8)
                            .padding(.leading, 10)
                            .padding(.top, 6)
                            .padding(.bottom, 2)
                        ForEach(category.panes) { pane in
                            railButton(pane)
                        }
                    }
                }
                railFooter
            }
            .padding(.vertical, 8)
        }
        .padding(.horizontal, 10)
        .background(Theme.backgroundDeep)
    }

    private func railButton(_ pane: AppState.SettingsPane) -> some View {
        let isSelected = appState.settingsPane == pane
        return Button {
            appState.settingsPane = pane
        } label: {
            HStack(spacing: 9) {
                Image(systemName: pane.icon)
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? Theme.accentBright : Theme.textTertiary)
                    .frame(width: 18)
                Text(pane.rawValue)
                    .font(Theme.bodySmall)
                    .foregroundStyle(isSelected ? Theme.text : Theme.textSecondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .rowHighlight(selected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var railFooter: some View {
        Button { appState.openModels() } label: {
            HStack(spacing: 9) {
                Image(systemName: "cube").font(.system(size: 12)).foregroundStyle(Theme.textTertiary).frame(width: 18)
                Text("Models").font(Theme.bodySmall).foregroundStyle(Theme.textSecondary)
                Spacer()
                Image(systemName: "arrow.up.forward").font(.system(size: 9)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .rowHighlight()
        }
        .buttonStyle(.plain)
        .help("Models, keys, parameters and prompts have their own page")
    }

    private var knowledgePane: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Knowledge")
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            Text("Save a conversation from the session’s context menu. Attach it from the book menu in the agent composer to give the selected model a reference for its next task.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = appState.knowledgeError { NoticeRow(text: error) }
            if appState.knowledge.isEmpty {
                Text("No saved conversations").foregroundStyle(Theme.textTertiary)
            }
            ForEach(appState.knowledge) { entry in
                DisclosureGroup {
                    Text(entry.transcript)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack {
                        Text(entry.title).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer()
                        Button("Remove") { Task { await appState.deleteKnowledge(entry) } }
                            .buttonStyle(.mari(.quiet, size: .small))
                            .accessibilityLabel("Remove \(entry.title) from Knowledge")
                    }
                }
                .padding(10)
                .panelStyle()
            }
        }
    }

    // MARK: Diagnostics

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Diagnostics")
                        .font(Theme.display)
                        .foregroundStyle(Theme.text)
                    Text("Read-only runtime status. Secrets are never shown here.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                PillButton(title: "Refresh", kind: .quiet) {
                    Task { await refreshDiagnostics() }
                }
            }
            let rows: [(String, String)] = [
                ("App", appVersion),
                ("Agent engine", appState.harness.engine == .mari ? "Mari (built in)" : "OpenCode"),
                ("OpenCode server", serverStateText),
                ("OpenCode", serverInfo.map { "v\($0.version) · pid \($0.pid)" } ?? "—"),
                ("Project", appState.harness.projectDirectory ?? "none"),
                ("Database", databaseText),
                ("Venice key", appState.veniceAPIKey == nil ? "not set" : "stored in Keychain"),
                ("Venice models", "\(appState.models.count) available"),
                ("Local models", localText),
                ("MCP servers", mcpText),
            ]
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    diagRow(row.0, row.1)
                    if index < rows.count - 1 {
                        Hairline().padding(.leading, 16)
                    }
                }
            }
            .panelStyle()
        }
    }

    private func diagRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 104, alignment: .leading)
            Text(value)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.text.opacity(0.82))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "v\(version) (\(build))"
    }

    private var serverStateText: String {
        switch appState.harness.serverState {
        case .stopped: return "stopped"
        case .starting: return "starting…"
        case .running(let port): return "running · 127.0.0.1:\(port)"
        case .failed(let message): return "failed · \(message)"
        }
    }

    private var databaseText: String {
        guard let directory = AppPaths.dataDirectory else { return "unavailable" }
        let url = directory.appendingPathComponent("mari.sqlite")
        guard FileManager.default.fileExists(atPath: url.path) else { return "not created yet" }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return "\(url.lastPathComponent) · \(size / 1024) KB"
    }

    private var localText: String {
        let store = appState.local
        let loaded = store.endpoint.map { " · \(store.activeModel?.name ?? "one") loaded on port \($0.port)" } ?? ""
        return "\(store.models.count) found\(loaded)"
    }

    private var mcpText: String {
        let total = appState.mcp.servers.count
        let connected = appState.mcp.servers.filter { appState.mcp.states[$0.id] == .connected }.count
        return "\(connected) connected / \(total) configured"
    }

    private func refreshDiagnostics() async {
        guard let client = appState.harness.client else { serverInfo = nil; return }
        serverInfo = try? await client.info()
    }
}
