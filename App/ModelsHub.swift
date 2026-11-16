import SwiftUI
import AppKit
import MariCore

/// The model in use, shown in the top bar. Opens recents and the way into the Models page.
struct ModelSelector: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        MenuButton(minWidth: 250, entries: entries) {
            HStack(spacing: 6) {
                Image(systemName: appState.selectedLocalModel != nil ? "internaldrive" : "cloud")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.accentBright)
                    .accessibilityHidden(true)
                Text(appState.currentModelName)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .frame(maxWidth: 230)
            .background(Theme.chipFill, in: Theme.rowShape)
        }
        .accessibilityLabel("Model: \(appState.currentModelName)")
        .help(appState.harness.hasActiveWork ? "Wait for the agent to finish before changing models" : appState.currentModelName)
    }

    private func entries() -> [MenuEntry] {
        let busy = appState.harness.hasActiveWork
        var result: [MenuEntry] = []
        let recents = recentEntries(busy: busy)
        if !recents.isEmpty {
            result.append(.header("Recent"))
            result.append(contentsOf: recents)
            result.append(.separator)
        } else if appState.selectedModelID != nil || appState.selectedLocalModel != nil {
            result.append(.item(appState.currentModelName, checked: true) {})
            result.append(.separator)
        }
        result.append(.item("Browse all models…", icon: "square.grid.2x2") { appState.openModels() })
        result.append(.item("Model settings…", icon: "slider.horizontal.3") { appState.openModels(.parameters) })
        return result
    }

    private func recentEntries(busy: Bool) -> [MenuEntry] {
        appState.recentModelKeys.prefix(5).compactMap { key -> MenuEntry? in
            if key.hasPrefix("local:") {
                let id = String(key.dropFirst(6))
                guard let model = appState.local.models.first(where: { $0.id == id }) else { return nil }
                return .item(model.name, icon: "internaldrive", detail: model.sizeLabel,
                             checked: appState.selectedLocalModelID == id,
                             disabled: busy || !appState.local.runtimeInstalled(model.runtime)) {
                    appState.selectLocalModel(model)
                }
            }
            let id = String(key.dropFirst(7))
            guard let model = appState.models.first(where: { $0.id == id }) else { return nil }
            let agentBlocked = appState.workspaceMode == .agent && !model.supportsTools
            return .item(model.displayName, icon: "cloud", detail: agentBlocked ? "no tools" : nil,
                         checked: appState.selectedLocalModelID == nil && appState.selectedModelID == id,
                         disabled: busy || agentBlocked) {
                appState.selectVeniceModel(id)
            }
        }
    }
}

/// One place for models: what is installed, what Venice offers, what can be downloaded,
/// how replies are sampled, what the model is told, and how restrictions are removed.
struct ModelsHub: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Models").font(Theme.displayFont(size: 30)).foregroundStyle(Theme.text)
                Text("In use: \(appState.currentModelName)")
                    .font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Done") { appState.showModels = false }
                    .buttonStyle(.mari(.secondary, size: .small))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 12)

            HStack(spacing: 0) {
                rail.frame(width: 178)
                ScrollView {
                    Group {
                        switch appState.modelsTab {
                        case .local:
                            VStack(alignment: .leading, spacing: 22) {
                                LocalModelsPane()
                                AgentProfileSection()
                            }
                        case .venice: VeniceModelsPane()
                        case .catalog: ModelLibraryPane()
                        case .parameters: parameters
                        case .prompt: SystemPromptPane()
                        case .unrestrict: UnrestrictPane()
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .background(Theme.background)
        .hintHost()
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(AppState.ModelsTab.allCases) { tab in
                let isSelected = appState.modelsTab == tab
                Button { appState.modelsTab = tab } label: {
                    HStack(spacing: 9) {
                        Image(systemName: icon(for: tab))
                            .font(.system(size: 12))
                            .foregroundStyle(isSelected ? Theme.accentBright : Theme.textTertiary)
                            .frame(width: 18)
                        Text(tab.rawValue)
                            .font(Theme.bodySmall)
                            .foregroundStyle(isSelected ? Theme.text : Theme.textSecondary)
                        Spacer()
                        if tab == .venice, appState.veniceAPIKey == nil {
                            StatusDot(color: Theme.warning).accessibilityLabel("No key saved")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .rowHighlight(selected: isSelected)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func icon(for tab: AppState.ModelsTab) -> String {
        switch tab {
        case .local: return "internaldrive"
        case .venice: return "cloud"
        case .catalog: return "square.and.arrow.down"
        case .parameters: return "slider.horizontal.3"
        case .prompt: return "text.quote"
        case .unrestrict: return "lock.open"
        }
    }

    private var parameters: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Parameters").font(Theme.display).foregroundStyle(Theme.text)
                Text("These shape every reply in Chat, for Venice and local models alike. Anything left unset uses the model's own default. Agent sessions use OpenCode's sampling; their limits are under Tune in the monitor.")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 520, alignment: .leading)
            }
            ParameterEditor().frame(maxWidth: 520, alignment: .leading)
        }
    }
}

/// Which engine runs agent sessions, and, for OpenCode, whether it shares the user's account.
private struct AgentProfileSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var harness = appState.harness
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Agent engine")
            HStack(spacing: 6) {
                ForEach(AgentEngine.allCases) { engine in
                    Button(engine.displayName) { harness.engine = engine }
                        .buttonStyle(.mari(harness.engine == engine ? .primary : .secondary, size: .small))
                        .accessibilityAddTraits(harness.engine == engine ? .isSelected : [])
                }
            }
            .disabled(harness.hasActiveWork)
            Text(harness.engine.note)
                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("New sessions use this engine. A session keeps the engine it was started with.")
                .font(Theme.caption).foregroundStyle(Theme.textTertiary)

            if harness.engine == .openCode {
                if let error = harness.serverError { NoticeRow(text: error) }
                if harness.providerBlocked && !harness.usesPrivateProfile {
                    NoticeRow(text: "OpenCode refused the last model. Your OpenCode account allows only its own providers, which blocks models on this Mac and Venice in agent sessions.")
                }
                Toggle(isOn: $harness.usesPrivateProfile) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Private agent profile").font(Theme.bodySmall).foregroundStyle(Theme.text)
                        Text("Runs OpenCode apart from your OpenCode account, so that account's provider rules, MCP servers and saved sessions do not apply to it. Sessions started before the change stay with the profile that made them.")
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .disabled(harness.hasActiveWork)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
    }
}

/// Venice: the key, and every text model Venice offers.
private struct VeniceModelsPane: View {
    @Environment(AppState.self) private var appState
    @State private var keyDraft = ""
    @State private var saved = false
    @State private var search = ""
    @State private var toolsOnly = false
    @FocusState private var keyFocused: Bool
    @FocusState private var searchFocused: Bool

    private var filtered: [ModelInfo] {
        appState.models.filter { model in
            (!toolsOnly || model.supportsTools)
                && (search.isEmpty || model.displayName.localizedCaseInsensitiveContains(search)
                    || model.id.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Venice").font(Theme.display).foregroundStyle(Theme.text)
                Text("Venice models answer in Chat. The ones that can use tools also run agent sessions.")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    StatusDot(color: appState.veniceAPIKey == nil ? Theme.warning : Theme.success)
                    Text(appState.veniceAPIKey == nil ? "No API key saved" : "API key saved in the macOS Keychain")
                        .font(Theme.bodySmall).foregroundStyle(Theme.textSecondary)
                    if appState.veniceAPIKey != nil {
                        PillButton(title: "Remove key", kind: .quiet) {
                            appState.saveAPIKey("")
                            saved = false
                        }
                    }
                }
                HStack(spacing: 8) {
                    SecureField(appState.veniceAPIKey == nil ? "Paste your Venice API key" : "Paste a new key to replace it", text: $keyDraft)
                        .textFieldStyle(.plain)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .focused($keyFocused)
                        .fieldStyle(focused: keyFocused)
                        .onSubmit(saveKey)
                        .accessibilityLabel("Venice API key")
                    Button("Save key", action: saveKey)
                        .buttonStyle(.mari(size: .small))
                        .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .frame(maxWidth: 520)
                Text(saved ? "Key saved." : "Create a key at venice.ai/settings/api. It is stored only in your Keychain.")
                    .font(Theme.caption)
                    .foregroundStyle(saved ? Theme.success : Theme.textTertiary)
                    .textSelection(.enabled)
            }

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    TextField("Search \(appState.models.count) models", text: $search)
                        .textFieldStyle(.plain).font(Theme.bodySmall).focused($searchFocused)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .fieldStyle(focused: searchFocused)
                .frame(maxWidth: 300)
                Toggle("Can use tools", isOn: $toolsOnly)
                    .toggleStyle(.switch).controlSize(.mini).font(Theme.caption)
                Spacer()
                PillButton(title: appState.isLoadingModels ? "Refreshing…" : "Refresh", kind: .quiet) {
                    Task { await appState.loadModels() }
                }
                .disabled(appState.isLoadingModels)
            }
            if let error = appState.modelLoadError { NoticeRow(text: error) }

            LazyVStack(spacing: 0) {
                ForEach(filtered) { model in
                    VeniceModelRow(model: model)
                }
            }
            .panelStyle()
            if filtered.isEmpty {
                Text(appState.models.isEmpty ? "No models loaded yet. Refresh to fetch the list." : "No model matches that search.")
                    .font(Theme.caption).foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
    }

    private func saveKey() {
        guard !keyDraft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        appState.saveAPIKey(keyDraft)
        keyDraft = ""
        saved = true
        Task { await appState.loadModels() }
    }
}

private struct VeniceModelRow: View {
    @Environment(AppState.self) private var appState
    let model: ModelInfo

    var body: some View {
        let isCurrent = appState.selectedLocalModelID == nil && appState.selectedModelID == model.id
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.displayName).font(Theme.bodySmall.weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                Text(facts).font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if isCurrent {
                Label("In use", systemImage: "checkmark").font(Theme.caption).foregroundStyle(Theme.accentBright)
            } else {
                PillButton(title: "Use", kind: .quiet) { appState.selectVeniceModel(model.id) }
                    .disabled(appState.harness.hasActiveWork)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .rowHighlight(selected: isCurrent)
    }

    private var facts: String {
        var parts: [String] = []
        if model.contextTokens > 0 { parts.append("\(model.contextTokens.formatted(.number.notation(.compactName))) context") }
        parts.append(model.supportsTools ? "tools" : "no tools")
        if model.optimizedForCode { parts.append("code") }
        parts.append(model.privacyTier)
        return parts.joined(separator: ", ")
    }
}

/// What the model is told before each conversation.
private struct SystemPromptPane: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("System prompt").font(Theme.display).foregroundStyle(Theme.text)
                Text("Sent with every Chat reply, to Venice and local models alike. Leave it empty to use Mari's default.")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
            TextEditor(text: $appState.generation.systemPrompt)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.text)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 220, maxHeight: 360)
                .background(Theme.panel, in: Theme.controlShape)
                .accessibilityLabel("System prompt")
            HStack(spacing: 8) {
                Button("Start from Mari's default") {
                    appState.generation.systemPrompt = GenerationParameters.defaultSystemPrompt
                }
                .buttonStyle(.mari(.secondary, size: .small))
                Button("Clear") { appState.generation.systemPrompt = "" }
                    .buttonStyle(.mari(.quiet, size: .small))
                    .disabled(appState.generation.systemPrompt.isEmpty)
                Spacer()
                Text("\(appState.generation.systemPrompt.count.formatted()) characters")
                    .font(Theme.numeric).foregroundStyle(Theme.textTertiary)
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "Agent sessions")
                Text("Agents get a fixed working brief instead, plus any skills and saved conversation you attach in the composer:")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                Text(AppState.agentInstructions)
                    .font(Theme.monoSmall).foregroundStyle(Theme.textTertiary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.panel, in: Theme.controlShape)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }
}

/// The ways to get a model that does not refuse: pick one that ships that way, or edit one.
private struct UnrestrictPane: View {
    @Environment(AppState.self) private var appState
    @State private var source = ""
    @State private var name = ""
    @FocusState private var focus: Int?

    private var scriptPath: String? { Bundle.main.path(forResource: "prepare-local-model", ofType: "sh") }
    private var nameIsValid: Bool {
        name.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil
    }
    private var sourceIsValid: Bool {
        let trimmed = source.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "'\"\\$`;&|<>\n")) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Unrestrict").font(Theme.display).foregroundStyle(Theme.text)
                Text("Three ways to a model that answers without refusing, from least to most effort.")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }

            option("Use one that already is",
                   "The catalog lists abliterated, uncensored and Heretic models that run on this Mac.") {
                Button("Open the catalog") { appState.modelsTab = .catalog }
                    .buttonStyle(.mari(.secondary, size: .small))
            }

            option("Take Venice's prompt out of the way",
                   "Mari already sends Chat requests without Venice's own system prompt, so only your prompt shapes the reply.") {
                Button("Edit your system prompt") { appState.modelsTab = .prompt }
                    .buttonStyle(.mari(.secondary, size: .small))
            }

            option("Edit a checkpoint yourself",
                   "Heretic finds and removes a model's refusal direction, then Mari converts the result to MLX in ~/Models. Expect a long run and a download the size of the model.") {
                VStack(alignment: .leading, spacing: 8) {
                    field("Hugging Face model ID or folder", text: $source, tag: 0, placeholder: "Qwen/Qwen2.5-0.5B-Instruct")
                    field("Name for the result", text: $name, tag: 1, placeholder: "My-Qwen-Unrestricted")
                    HStack(spacing: 8) {
                        Button("Type the command into Terminal") { prepare() }
                            .buttonStyle(.mari(size: .small))
                            .disabled(scriptPath == nil || !nameIsValid || !sourceIsValid)
                        Text(hint).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    }
                }
                .frame(maxWidth: 480, alignment: .leading)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }

    private var hint: String {
        if scriptPath == nil { return "The preparation script is missing from this build." }
        if !name.isEmpty && !nameIsValid { return "Use letters, numbers, dots, hyphens or underscores." }
        return "Nothing runs until you press Return there."
    }

    private func option<Action: View>(_ title: String, _ text: String, @ViewBuilder action: () -> Action) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.bodySmall.weight(.semibold)).foregroundStyle(Theme.text)
            Text(text).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            action()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelStyle()
    }

    private func field(_ label: String, text: Binding<String>, tag: Int, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain).font(Theme.monoSmall).foregroundStyle(Theme.text)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .focused($focus, equals: tag)
                .fieldStyle(focused: focus == tag)
                .accessibilityLabel(label)
        }
    }

    private func prepare() {
        guard let scriptPath, nameIsValid, sourceIsValid else { return }
        let command = "bash '\(scriptPath)' '\(source.trimmingCharacters(in: .whitespaces))' '\(name)'"
        appState.showModels = false
        appState.terminal.type(command, projectDirectory: appState.harness.projectDirectory)
    }
}

/// Sets up a project: an existing folder, or a new one, with an optional first session.
struct NewProjectSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var isNewFolder = true
    @State private var name = ""
    @State private var parent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents").path
    @State private var existing: String?
    @State private var initGit = true
    @State private var startSession = true
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var canCreate: Bool {
        isNewFolder ? (!trimmedName.isEmpty && !trimmedName.contains("/") && !trimmedName.hasPrefix(".")) : existing != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New project").font(Theme.displayFont(size: 26)).foregroundStyle(Theme.text)

            HStack(spacing: 6) {
                choice("Create a folder", selected: isNewFolder) { isNewFolder = true }
                choice("Use an existing folder", selected: !isNewFolder) { isNewFolder = false }
            }

            if isNewFolder {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Name").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    TextField("my-project", text: $name)
                        .textFieldStyle(.plain).font(Theme.mono).foregroundStyle(Theme.text)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .focused($nameFocused)
                        .fieldStyle(focused: nameFocused)
                        .onSubmit(create)
                        .accessibilityLabel("Project name")
                }
                locationRow(label: "Inside", path: parent) {
                    if let url = pickFolder(prompt: "Choose", message: "Choose where the project folder is created.") { parent = url.path }
                }
                Toggle("Start a git repository", isOn: $initGit).toggleStyle(.switch).controlSize(.small).font(Theme.bodySmall)
            } else {
                locationRow(label: "Folder", path: existing ?? "None chosen") {
                    if let url = pickFolder(prompt: "Open Project", message: "Choose the folder the agent will work in.") { existing = url.path }
                }
            }
            Toggle("Open an agent session in it", isOn: $startSession).toggleStyle(.switch).controlSize(.small).font(Theme.bodySmall)

            if let error { NoticeRow(text: error) }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.mari(.quiet, size: .small))
                    .keyboardShortcut(.cancelAction)
                Button(isNewFolder ? "Create project" : "Add project", action: create)
                    .buttonStyle(.mari(size: .small))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .onAppear { nameFocused = true }
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.mari(selected ? .primary : .secondary, size: .small))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func locationRow(label: String, path: String, choose: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) {
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(Theme.monoSmall).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Choose…", action: choose).buttonStyle(.mari(.secondary, size: .small))
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
            .background(Theme.panel, in: Theme.controlShape)
        }
    }

    private func pickFolder(prompt: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func create() {
        guard canCreate else { return }
        error = nil
        let path: String
        if isNewFolder {
            let url = URL(fileURLWithPath: parent).appendingPathComponent(trimmedName)
            if FileManager.default.fileExists(atPath: url.path) {
                error = "A folder named \(trimmedName) already exists there. Choose another name, or use the existing folder."
                return
            }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                self.error = "Could not create the folder: \(error.localizedDescription)"
                return
            }
            if initGit {
                let git = Process()
                git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                git.arguments = ["init", "--quiet"]
                git.currentDirectoryURL = url
                try? git.run()
                git.waitUntilExit()
            }
            path = url.path
        } else {
            guard let existing else { return }
            path = existing
        }
        appState.workspaceMode = .agent
        appState.harness.projectDirectory = path
        if startSession { Task { await appState.harness.newSession() } }
        dismiss()
    }
}
