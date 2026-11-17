import SwiftUI
import MariCore

/// A ready-to-add MCP server. A preset only writes a configuration the user can review and
/// edit; nothing runs until they press Connect. Commands use the same launchers the MCP
/// project documents, so they can be checked against the upstream README before use.
struct MCPPreset: Identifiable, Equatable {
    enum Group: String, CaseIterable, Identifiable {
        case local = "Local & unrestricted"
        case web = "Web & search"
        case development = "Development"
        case data = "Data & memory"

        var id: String { rawValue }

        var blurb: String {
            switch self {
            case .local: return "Runs entirely on this Mac, with no outside service."
            case .web: return "Fetches and browses the open web."
            case .development: return "Repositories, browsers and build tooling."
            case .data: return "Remembers things and queries local stores."
            }
        }
    }

    let id: String
    let name: String
    let group: Group
    let summary: String
    /// Extra caution shown on the row — permissions, keys, or the fact that it is a demo.
    var note: String?
    let kind: MCPServerConfig.TransportKind
    var command: String = ""
    var arguments: [String] = []
    var environment: [String: String] = [:]
    var urlString: String = ""

    /// `{project}` and `{home}` are filled in with the folder the agent has open and the
    /// user's home directory, so a preset points at something real instead of a placeholder.
    func config(projectDirectory: String?) -> MCPServerConfig {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let project = projectDirectory ?? home
        let args = arguments.map { $0.replacingOccurrences(of: "{project}", with: project)
                                     .replacingOccurrences(of: "{home}", with: home) }
        return MCPServerConfig(name: name, kind: kind, command: command, arguments: args,
                               environment: environment, urlString: urlString)
    }
}

enum MCPPresets {
    static let all: [MCPPreset] = [
        // Local & unrestricted
        MCPPreset(
            id: "filesystem", name: "Filesystem", group: .local,
            summary: "Reads, writes and searches folders you allow — the usual way to point an agent at real files.",
            note: "Grants file access to the folder in the arguments. Edit it before connecting.",
            kind: .stdio, command: "/usr/bin/env",
            arguments: ["npx", "-y", "@modelcontextprotocol/server-filesystem", "{project}"]),
        MCPPreset(
            id: "ollama", name: "Ollama", group: .local,
            summary: "Bridges a local Ollama daemon so the agent can list and run models on this Mac.",
            note: "Community server. Start Ollama first, then review the command.",
            kind: .stdio, command: "/usr/bin/env", arguments: ["npx", "-y", "ollama-mcp"]),
        MCPPreset(
            id: "everything", name: "Everything (demo)", group: .local,
            summary: "The MCP project's reference server: every tool type in one place, for trying the plumbing.",
            note: "Demo server with intentionally broad tools. Keep it disconnected unless testing.",
            kind: .stdio, command: "/usr/bin/env",
            arguments: ["npx", "-y", "@modelcontextprotocol/server-everything"]),
        MCPPreset(
            id: "time", name: "Time", group: .local,
            summary: "Time zone conversion and the current time anywhere, without a network call.",
            kind: .stdio, command: "uvx", arguments: ["mcp-server-time"]),

        // Web & search
        MCPPreset(
            id: "fetch", name: "Fetch", group: .web,
            summary: "Fetches a URL and converts it to Markdown the model can read.",
            kind: .stdio, command: "uvx", arguments: ["mcp-server-fetch"]),
        MCPPreset(
            id: "brave-search", name: "Brave Search", group: .web,
            summary: "Web and local search results through the Brave Search API.",
            note: "Needs BRAVE_API_KEY. Add the value after the server is created.",
            kind: .stdio, command: "/usr/bin/env",
            arguments: ["npx", "-y", "@modelcontextprotocol/server-brave-search"],
            environment: ["BRAVE_API_KEY": ""]),
        MCPPreset(
            id: "playwright", name: "Playwright", group: .web,
            summary: "Drives a real browser: navigate, click, fill forms and read the page.",
            note: "Installs a Chromium browser on first run.",
            kind: .stdio, command: "/usr/bin/env",
            arguments: ["npx", "-y", "@playwright/mcp@latest"]),
        MCPPreset(
            id: "puppeteer", name: "Puppeteer", group: .web,
            summary: "Headless Chrome screenshots and scripted interactions.",
            note: "Downloads a bundled Chromium on first run.",
            kind: .stdio, command: "/usr/bin/env",
            arguments: ["npx", "-y", "@modelcontextprotocol/server-puppeteer"]),

        // Development
        MCPPreset(
            id: "git", name: "Git", group: .development,
            summary: "Status, diffs, log and commits for one repository.",
            note: "Points at the open project folder. Change --repository to use another.",
            kind: .stdio, command: "uvx",
            arguments: ["mcp-server-git", "--repository", "{project}"]),
        MCPPreset(
            id: "github", name: "GitHub", group: .development,
            summary: "Issues, pull requests, code search and file reads from GitHub.",
            note: "Needs GITHUB_PERSONAL_ACCESS_TOKEN. Add the value after the server is created.",
            kind: .stdio, command: "/usr/bin/env",
            arguments: ["npx", "-y", "@modelcontextprotocol/server-github"],
            environment: ["GITHUB_PERSONAL_ACCESS_TOKEN": ""]),
        MCPPreset(
            id: "huggingface", name: "Hugging Face", group: .development,
            summary: "Searches models and datasets on the Hub over the hosted MCP endpoint.",
            kind: .http, urlString: "https://huggingface.co/mcp"),

        // Data & memory
        MCPPreset(
            id: "memory", name: "Memory", group: .data,
            summary: "A persistent knowledge graph the agent can write facts into and recall later.",
            kind: .stdio, command: "/usr/bin/env",
            arguments: ["npx", "-y", "@modelcontextprotocol/server-memory"]),
        MCPPreset(
            id: "sequential-thinking", name: "Sequential Thinking", group: .data,
            summary: "A scratchpad for step-by-step reasoning that survives between calls.",
            kind: .stdio, command: "/usr/bin/env",
            arguments: ["npx", "-y", "@modelcontextprotocol/server-sequential-thinking"]),
        MCPPreset(
            id: "sqlite", name: "SQLite", group: .data,
            summary: "Runs read and write queries against a local SQLite file.",
            note: "Creates {home}/mari-mcp.sqlite on first use. Change the path to use another database.",
            kind: .stdio, command: "uvx",
            arguments: ["mcp-server-sqlite", "--db-path", "{home}/mari-mcp.sqlite"]),
    ]

    static func presets(in group: MCPPreset.Group) -> [MCPPreset] {
        all.filter { $0.group == group }
    }
}

/// Catalog of popular servers, grouped, each row adding a reviewable configuration.
struct MCPPresetsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var store: MCPStore { appState.mcp }

    private var filtered: [MCPPreset] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return MCPPresets.all }
        return MCPPresets.all.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.summary.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("MCP presets")
                        .font(Theme.display)
                        .foregroundStyle(Theme.text)
                    Text("Common servers, including the local and unrestricted ones. Adding writes a configuration only — you review it, then press Connect in the server pane.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                IconButton(systemName: "xmark", label: "Close presets", size: 26) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 10)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                TextField("Search presets", text: $search)
                    .textFieldStyle(.plain)
                    .font(Theme.bodySmall)
                    .foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .fieldStyle()
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(MCPPreset.Group.allCases) { group in
                        let presets = filtered.filter { $0.group == group }
                        if !presets.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionHeader(title: group.rawValue)
                                Text(group.blurb)
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.textTertiary)
                                VStack(spacing: 0) {
                                    ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                                        row(preset)
                                        if index < presets.count - 1 { Hairline().padding(.leading, 14) }
                                    }
                                }
                                .panelStyle()
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
    }

    private func row(_ preset: MCPPreset) -> some View {
        let added = store.servers.contains { $0.name == preset.name }
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(preset.name)
                        .font(Theme.bodySmall.weight(.medium))
                        .foregroundStyle(Theme.text)
                    Text(preset.kind == .stdio ? "stdio" : "http")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                Text(preset.summary)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = preset.note {
                    Text(note)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.warning.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if added {
                Label("Added", systemImage: "checkmark")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.success)
            } else {
                PillButton(title: "Add", kind: .quiet) {
                    store.addServer(preset.config(projectDirectory: appState.harness.projectDirectory))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
