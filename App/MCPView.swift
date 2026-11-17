import SwiftUI
import MariCore

struct MCPView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var showAdd = false
    @State private var showPresets = false
    @State private var selectedToolName: String?
    @State private var argsText = ""
    /// Shown inside Settings, which already has a title and a close button.
    var embedded = false

    private var store: MCPStore { appState.mcp }

    var body: some View {
        VStack(spacing: 0) {
            if !embedded {
                HStack(spacing: 10) {
                    Text("MCP Servers")
                        .font(Theme.display)
                        .foregroundStyle(Theme.text)
                    Spacer()
                    IconButton(systemName: "xmark", label: "Close", size: 26) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 14)
            }

            HStack(spacing: 0) {
                serverList.frame(width: embedded ? 210 : 240)
                detailPane
            }
        }
        .background(Theme.background)
        .sheet(isPresented: $showAdd) {
            AddMCPServerView { config in
                store.addServer(config)
            }
            .frame(width: 520, height: 560)
        }
        .sheet(isPresented: $showPresets) {
            MCPPresetsSheet()
                .environment(appState)
                .frame(width: 660, height: 640)
        }
        .onChange(of: store.selectedServerID) {
            selectedToolName = nil
            argsText = ""
        }
    }

    // MARK: Server list

    private var serverList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SectionHeader(title: "Configured")
                Spacer()
                Button("Presets") { showPresets = true }
                    .buttonStyle(.mari(.quiet, size: .small))
                    .help("Add a common MCP server, including local and unrestricted ones")
                Button {
                    showAdd = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Theme.accent))
                }
                .buttonStyle(.plain)
                .help("Add MCP server")
            }
            .padding(.horizontal, Theme.panelInset)
            .padding(.top, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(store.servers) { server in
                        serverRow(server)
                    }
                    if store.servers.isEmpty {
                        Text("No servers yet. Add one to expose its tools.")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, Theme.panelInset)
                            .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)
            }
        }
        .background(Theme.backgroundDeep)
    }

    private func serverRow(_ server: MCPServerConfig) -> some View {
        Button {
            store.selectedServerID = server.id
        } label: {
            HStack(spacing: 8) {
                StatusDot(color: stateColor(store.states[server.id] ?? .disconnected), pulsing: store.states[server.id] == .connecting)
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(Theme.bodySmall)
                        .lineLimit(1)
                        .foregroundStyle(server.id == store.selectedServerID ? Theme.text : Theme.textSecondary)
                    Text(server.kind == .stdio ? "stdio" : "http")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .rowHighlight(selected: server.id == store.selectedServerID)
        }
        .buttonStyle(.plain)
        .themedContextMenu {
            [.item("Remove server", icon: "minus.circle", destructive: true) { store.removeServer(server.id) }]
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detailPane: some View {
        if let server = store.selectedServer {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    detailHeader(server)
                    Hairline()
                    connectionControls(server)
                    if case .failed(let message) = store.states[server.id] ?? .disconnected {
                        Text(message)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.warning)
                            .textSelection(.enabled)
                    }
                    if let info = store.serverInfos[server.id] {
                        Text("\(info.name) v\(info.version) · protocol \(store.states[server.id] == .connected ? "connected" : "")")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    toolsSection(server)
                    if let toolName = selectedToolName {
                        callSection(server, toolName: toolName)
                    }
                    Spacer(minLength: 0)
                }
                .padding(Theme.contentInset)
            }
        } else {
            VStack(spacing: 14) {
                Spacer()
                MariHeartMark(color: Theme.text, size: 36)
                Text("Select a server")
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                Text("Connect to discover its tools, then invoke them here.")
                    .font(Theme.bodySmall)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(_ server: MCPServerConfig) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(server.name)
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            Text(server.kind == .stdio ? ([server.command] + server.arguments).joined(separator: " ") : server.urlString)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .lineLimit(3)
        }
    }

    private func connectionControls(_ server: MCPServerConfig) -> some View {
        let state = store.states[server.id] ?? .disconnected
        return HStack(spacing: 10) {
            if state == .connected {
                Button {
                    Task { await store.disconnect(server.id) }
                } label: {
                    capsuleLabel("Disconnect", fill: Theme.glassFill, color: Theme.text)
                }
                .buttonStyle(.plain)
                Button {
                    Task { await store.refreshTools(server.id) }
                } label: {
                    capsuleLabel("Refresh tools", fill: Theme.glassFill, color: Theme.text)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    Task { await store.connect(server.id) }
                } label: {
                    capsuleLabel(state == .connecting ? "Connecting…" : "Connect", fill: Theme.accent, color: Theme.onAccent)
                }
                .buttonStyle(.plain)
                .disabled(state == .connecting)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func toolsSection(_ server: MCPServerConfig) -> some View {
        SectionHeader(title: "Tools")
        let tools = store.tools[server.id] ?? []
        if tools.isEmpty {
            Text(store.states[server.id] == .connected ? "This server exposes no tools." : "Connect to list tools.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(tools) { tool in
                    Button {
                        selectedToolName = tool.name
                        argsText = ""
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tool.displayName)
                                .font(Theme.bodySmall.weight(.semibold))
                                .foregroundStyle(selectedToolName == tool.name ? Theme.text : Theme.textSecondary)
                            if let description = tool.description {
                                Text(description)
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.textTertiary)
                                    .lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .panelStyle(raised: selectedToolName == tool.name)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func callSection(_ server: MCPServerConfig, toolName: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Hairline()
            SectionHeader(title: "Call \(toolName)")
            Text("Arguments (JSON object)")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
            TextField("{\"key\": \"value\"}", text: $argsText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.text)
                .lineLimit(2...6)
                .padding(12)
                .panelStyle(raised: true)
            HStack {
                Button {
                    Task { await store.callTool(serverID: server.id, name: toolName, argumentsJSON: argsText) }
                } label: {
                    capsuleLabel("Call tool", fill: Theme.accent, color: Theme.onAccent)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            if let result = store.results[server.id] {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        StatusDot(color: result.isError ? Theme.danger : Theme.success)
                        Text(result.isError ? "Error" : "Result")
                            .font(.system(.caption2, design: .default).weight(.semibold))
                            .tracking(1.4)
                            .foregroundStyle(result.isError ? Theme.danger : Theme.success)
                    }
                    Text(result.text)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .panelStyle(raised: true)
            }
            Text("Tool output is untrusted server data. Review it before acting on it.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private func capsuleLabel(_ title: String, fill: Color, color: Color) -> some View {
        Text(title)
            .font(Theme.bodySmall.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, Theme.panelInset)
            .padding(.vertical, 9)
            .background(Theme.pill.fill(fill))
            .overlay(Theme.pill.strokeBorder(Theme.glassBorder, lineWidth: 1))
    }

    private func stateColor(_ state: MCPStore.ConnectionState) -> Color {
        switch state {
        case .disconnected: return Theme.textTertiary
        case .connecting: return Theme.accentBright
        case .connected: return Theme.success
        case .failed: return Theme.danger
        }
    }
}

// MARK: - Add server form

struct AddMCPServerView: View {
    var onSave: (MCPServerConfig) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var kind: MCPServerConfig.TransportKind = .stdio
    @State private var command = ""
    @State private var arguments = ""
    @State private var environment = ""
    @State private var urlString = ""
    @State private var headers = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add MCP Server")
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            Hairline()

            field("Name", text: $name, placeholder: "filesystem")

            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "Transport")
                Picker("", selection: $kind) {
                    ForEach(MCPServerConfig.TransportKind.allCases, id: \.self) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if kind == .stdio {
                field("Command", text: $command, placeholder: "/opt/homebrew/bin/npx", mono: true)
                field("Arguments (space-separated)", text: $arguments, placeholder: "-y @modelcontextprotocol/server-filesystem /path", mono: true)
                multiline("Environment (KEY=VALUE per line)", text: $environment, placeholder: "API_KEY=…")
                Text("Connecting runs this command locally. Only add servers you trust.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warning)
            } else {
                field("URL", text: $urlString, placeholder: "https://example.com/mcp", mono: true)
                multiline("Headers (KEY=VALUE per line)", text: $headers, placeholder: "Authorization=Bearer …")
            }

            if let error = validationError {
                Text(error)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warning)
            }

            Spacer()
            HStack {
                Button {
                    dismiss()
                } label: {
                    Text("Cancel")
                }
                .buttonStyle(.mari(.quiet))
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    onSave(makeConfig())
                    dismiss()
                } label: {
                    Text("Add Server")
                }
                .buttonStyle(.mari())
                .disabled(validationError != nil)
            }
        }
        .padding(22)
        .background(Theme.background)
    }

    private var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Name is required." }
        if kind == .stdio {
            if command.trimmingCharacters(in: .whitespaces).isEmpty { return "Command is required for stdio." }
        } else {
            let trimmed = urlString.trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: trimmed), url.scheme != nil, url.host != nil else { return "A valid URL is required for HTTP." }
        }
        return nil
    }

    private func makeConfig() -> MCPServerConfig {
        let args = arguments.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        return MCPServerConfig(
            name: name.trimmingCharacters(in: .whitespaces),
            kind: kind,
            command: command.trimmingCharacters(in: .whitespaces),
            arguments: args,
            environment: Self.parsePairs(environment),
            urlString: urlString.trimmingCharacters(in: .whitespaces),
            headers: Self.parsePairs(headers)
        )
    }

    static func parsePairs(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { result[key] = value }
        }
        return result
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: title)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(mono ? Theme.monoSmall : Theme.body)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .fieldStyle()
        }
    }

    private func multiline(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: title)
            TextField(placeholder, text: text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.text)
                .lineLimit(2...5)
                .padding(12)
                .panelStyle(raised: true)
        }
    }
}