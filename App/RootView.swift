import SwiftUI
import MariCore

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var composerText = ""
    /// True while a message waits for the selected local model to finish loading.
    @State private var isWaitingForModel = false
    @State private var isRoutingChat = false
    @State private var setupDraft = ""
    @State private var isCreatingAgent = false
    @State private var showNewProject = false
    @State private var window: NSWindow?
    @State private var dragStartWidth: CGFloat?
    @State private var stormStartedAt: Date?
    @AppStorage("sidebarMode") private var sidebarModeName = SidebarMode.expanded.rawValue
    @AppStorage("sidebarWidth") private var sidebarWidth = 236.0
    @AppStorage("monitorVisible") private var monitorVisible = false
    @AppStorage("monitorWidth") private var monitorWidth = 300.0
    @AppStorage("monitorPage") private var monitorPage = MonitorPane.Page.live.rawValue
    private var appearance = WorkspaceAppearance()
    @Namespace private var modeThumb

    private var harness: HarnessStore { appState.harness }
    private var sidebarMode: SidebarMode { SidebarMode(rawValue: sidebarModeName) ?? .expanded }

    var body: some View {
        HStack(spacing: 0) {
            if sidebarMode != .hidden {
                LeftSidebar(
                    mode: sidebarMode, width: sidebarWidth, appearance: appearance,
                    setMode: setSidebarMode, newProject: { showNewProject = true },
                    newSession: startNewSession, onSecret: startStorm)
                    .frame(width: sidebarMode == .rail ? LeftSidebar.railWidth : sidebarWidth)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            if sidebarMode != .hidden {
                // No handle while hidden: the window's own resize edge owns that strip.
                PaneResizeHandle(onDrag: dragSidebar)
                    .frame(width: 0)
                    .zIndex(2)
            }
            VStack(spacing: 0) {
                topBar
                if appState.showModels {
                    ModelsHub()
                } else {
                    HStack(spacing: 0) {
                        centerPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.background.opacity(hasConversation ? 0.6 : 0))
                            .clipped()
                        if monitorVisible {
                            PaneResizeHandle(onDrag: dragMonitor)
                                .frame(width: 0)
                                .zIndex(2)
                            MonitorPane(appearance: appearance)
                                .frame(width: monitorWidth)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .clipped()
                }
            }
        }
        .overlay(alignment: .topLeading) {
            TrafficLights(window: window).padding(.leading, 13).padding(.top, 12)
        }
        .overlay {
            if let stormStartedAt { HeartStorm(startedAt: stormStartedAt) }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background { WorkspaceBackdrop(appearance: appearance).ignoresSafeArea() }
        .background { WindowChromeConfigurator { window = $0 } }
        .animation(reduceMotion ? nil : Theme.settle, value: sidebarMode)
        .animation(reduceMotion ? nil : Theme.settle, value: monitorVisible)
        .animation(reduceMotion ? nil : Theme.settle, value: appState.showModels)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: hasConversation)
        .onChange(of: ThemeStore.shared.theme) { appState.terminal.applyTheme() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .mariDebugSidebar)) { note in
            if let name = note.object as? String, let mode = SidebarMode(rawValue: name) { sidebarModeName = mode.rawValue }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mariDebugInspector)) { note in
            switch note.object as? String {
            case "closed": monitorVisible = false
            case "files": showMonitor(.files)
            case "parameters", "tune": showMonitor(.tune)
            default: showMonitor(.live)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mariDebugEgg)) { _ in startStorm() }
        #endif
        .tint(Theme.accentBright)
        .hintHost()
        .menuHost()
        .sheet(isPresented: Bindable(appState).showSettings) {
            SettingsView(showsCloseButton: true)
                .environment(appState)
                .frame(width: 860, height: 640)
        }
        .sheet(isPresented: $showNewProject) {
            NewProjectSheet().environment(appState)
        }
        .task {
            if appState.models.isEmpty { await appState.loadModels() }
            // OpenCode is started only when it is the chosen engine; Mari's own needs no server.
            if harness.engine == .openCode, !harness.isServerRunning {
                await harness.startServer(veniceAPIKey: appState.veniceAPIKey)
            }
            appState.files.setRoot(harness.projectDirectory)
            await configureOrchestration()
        }
        .onChange(of: harness.projectDirectory) {
            appState.files.setRoot(harness.projectDirectory)
            Task { await configureOrchestration() }
        }
        .onChange(of: harness.client?.baseURL.port) { Task { await configureOrchestration() } }
        .onChange(of: harness.selectedModelID) { Task { await configureOrchestration() } }
    }

    private func configureOrchestration() async {
        await appState.orchestration.configure(
            client: harness.client, projectDirectory: harness.projectDirectory, modelID: harness.selectedModelID)
    }

    private var hasConversation: Bool {
        if appState.workspaceMode == .agent {
            if !appState.editor.openFiles.isEmpty { return true }
            guard let session = harness.activeSession else { return false }
            return !session.messages.isEmpty || !session.tools.isEmpty
        }
        return !(appState.activeSession?.messages.isEmpty ?? true)
    }

    // MARK: Pane sizes

    private func setSidebarMode(_ mode: SidebarMode) { sidebarModeName = mode.rawValue }

    /// Dragging the sidebar's edge resizes it, snaps it to icons when it gets narrow,
    /// and hides it when dragged to the window edge.
    private func dragSidebar(_ translation: CGFloat, ended: Bool) {
        let start: CGFloat
        if let dragStartWidth {
            start = dragStartWidth
        } else {
            switch sidebarMode {
            case .expanded: start = sidebarWidth
            case .rail: start = LeftSidebar.railWidth
            case .hidden: start = 0
            }
            dragStartWidth = start
        }
        let proposed = start + translation
        if proposed < 30 {
            sidebarModeName = SidebarMode.hidden.rawValue
        } else if proposed < 150 {
            sidebarModeName = SidebarMode.rail.rawValue
        } else {
            sidebarModeName = SidebarMode.expanded.rawValue
            sidebarWidth = min(LeftSidebar.widthRange.upperBound, max(LeftSidebar.widthRange.lowerBound, proposed))
        }
        if ended { dragStartWidth = nil }
    }

    private func dragMonitor(_ translation: CGFloat, ended: Bool) {
        let start = dragStartWidth ?? monitorWidth
        if dragStartWidth == nil { dragStartWidth = start }
        let proposed = start - translation
        if proposed < 120 {
            monitorVisible = false
        } else {
            monitorWidth = min(520, max(240, proposed))
        }
        if ended { dragStartWidth = nil }
    }

    private func showMonitor(_ page: MonitorPane.Page) {
        monitorPage = page.rawValue
        monitorVisible = true
    }

    private func startStorm() {
        guard !reduceMotion else { return }
        let started = Date()
        stormStartedAt = started
        Task {
            try? await Task.sleep(nanoseconds: UInt64(HeartStorm.duration * 1_000_000_000))
            if stormStartedAt == started { stormStartedAt = nil }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 7) {
            if sidebarMode == .hidden {
                // Room for the window controls, which sit over the bar when the sidebar is away.
                Color.clear.frame(width: 62, height: 1)
                IconButton(systemName: "sidebar.left", label: sidebarMode.toggleLabel, size: 26) {
                    setSidebarMode(.expanded)
                }
            }
            dragRegion
            if appState.workspaceMode == .agent {
                projectButton.layoutPriority(1)
            } else if let session = appState.activeSession, !session.messages.isEmpty {
                Text(session.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 220)
            }
            ModelSelector().layoutPriority(1)
            dragRegion
            modeToggle.frame(width: 124).layoutPriority(3)
            IconButton(systemName: "plus", label: newSessionLabel, size: 26) { startNewSession() }
                .disabled(appState.workspaceMode == .agent && harness.projectDirectory != nil && !harness.isReady)
            IconButton(systemName: "terminal", label: "\(appState.terminal.isVisible ? "Hide" : "Show") Terminal (⌘J)",
                       isActive: appState.terminal.isVisible, size: 26) {
                appState.showModels = false
                appState.terminal.toggle(projectDirectory: harness.projectDirectory)
            }
            Button { appState.showModels ? (appState.showModels = false) : appState.openModels() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "cube").font(.system(size: 11.5, weight: .medium))
                    Text("Models").font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(appState.showModels ? Theme.onAccent : Theme.text)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(appState.showModels ? Theme.accent : Theme.chipFill, in: Theme.rowShape)
                .contentShape(Rectangle())
                .fixedSize()
            }
            .buttonStyle(.plain)
            .layoutPriority(3)
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .help("Find, choose and shape models (⇧⌘M)")
            IconButton(systemName: "sidebar.right", label: "\(monitorVisible ? "Hide" : "Show") Model Monitor",
                       isActive: monitorVisible && !appState.showModels, size: 26) {
                if appState.showModels {
                    appState.showModels = false
                    monitorVisible = true
                } else {
                    monitorVisible.toggle()
                }
            }
            .keyboardShortcut("2", modifiers: [.command, .option])
        }
        .foregroundStyle(Theme.text)
        .padding(.leading, 10)
        .padding(.trailing, 9)
        .frame(height: 40)
        .background { WorkspaceGlass(appearance: appearance, minimumOpacity: 0.70, textureStrength: 0.2) }
        .background {
            // The sidebar shortcut lives here so it works whichever size the sidebar is.
            Button("Change sidebar size") { setSidebarMode(sidebarMode.next) }
                .keyboardShortcut("1", modifiers: [.command, .option])
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var dragRegion: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .frame(minWidth: 6, maxWidth: .infinity)
            .accessibilityHidden(true)
    }

    /// The project in use, as its path. Opens the other projects.
    private var projectButton: some View {
        let path = harness.projectDirectory
        return MenuButton(minWidth: 230) {
            var entries: [MenuEntry] = appState.recentProjects.map { project in
                .item((project as NSString).lastPathComponent, icon: "folder", checked: project == path) {
                    harness.projectDirectory = project
                }
            }
            if !entries.isEmpty { entries.append(.separator) }
            entries.append(.item("New project…", icon: "plus") { showNewProject = true })
            if let path {
                entries.append(.item("Show in Finder", icon: "arrow.up.forward.square") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
                })
            }
            return entries
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder").font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
                Text(path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No project")
                    .font(Theme.monoSmall)
                    .foregroundStyle(path == nil ? Theme.textTertiary : Theme.text)
                    .lineLimit(1).truncationMode(.head)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .frame(maxWidth: 240)
            .background(Theme.chipFill, in: Theme.rowShape)
        }
        .accessibilityLabel("Project: \(path ?? "none")")
        .help(path ?? "Add a project for the agent to work in")
    }

    private var newSessionLabel: String {
        appState.workspaceMode == .agent ? "New Agent Session" : "New Chat"
    }

    private func startNewSession() {
        appState.showModels = false
        if appState.workspaceMode == .agent {
            if harness.projectDirectory == nil {
                showNewProject = true
            } else {
                Task { await harness.newSession() }
            }
        } else {
            appState.newSession()
        }
    }

    private var modeToggle: some View {
        HStack(spacing: 2) {
            ForEach(AppState.WorkspaceMode.allCases, id: \.self) { mode in
                let isSelected = appState.workspaceMode == mode
                Button {
                    withAnimation(reduceMotion ? nil : Theme.settle) { appState.workspaceMode = mode }
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Theme.text : Theme.textTertiary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: max(1, Theme.rowRadius - 2), style: .continuous)
                                    .fill(Theme.selectedFill)
                                    .matchedGeometryEffect(id: "thumb", in: modeThumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.chipFill, in: Theme.rowShape)
    }

    // MARK: Center

    @ViewBuilder
    private var centerPane: some View {
        VStack(spacing: 0) {
            if appState.workspaceMode == .agent && !appState.editor.openFiles.isEmpty {
                FileEditorView()
            } else if appState.workspaceMode == .agent {
                agentPane
            } else {
                chatPane
            }
            if appState.terminal.isVisible {
                TerminalResizeHandle()
                TerminalPaneView()
                    .frame(height: appState.terminal.paneHeight)
            }
        }
    }

    @ViewBuilder
    private var agentPane: some View {
        if harness.isRestoring {
            ProgressView("Restoring agent sessions…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let session = harness.activeSession {
            AgentView(session: session).id(session.id)
        } else {
            agentSetupState
        }
    }

    private var agentSetupState: some View {
        VStack(spacing: 0) {
            EmptyStateView(title: "Ask anything. Zero restrictions.") {
                if let error = harness.serverError {
                    NoticeRow(text: error).frame(maxWidth: 360)
                }
                HStack(spacing: 7) {
                    if harness.projectDirectory == nil {
                        Button { showNewProject = true } label: {
                            Label("New project", systemImage: "plus")
                        }
                        .buttonStyle(.mari(.secondary, size: .small))
                    }
                    if !harness.isReady {
                        Button("Start the agent server") {
                            Task { await harness.startServer(veniceAPIKey: appState.veniceAPIKey) }
                        }
                        .buttonStyle(.mari(.secondary, size: .small))
                    }
                }
            }
            ComposerBar(
                text: $setupDraft,
                placeholder: harness.projectDirectory == nil ? "Add a project to start an agent…" : "Tell the agent what to build…",
                isSendBlocked: harness.projectDirectory == nil || !harness.isReady || isCreatingAgent,
                onSend: startAgentFromDraft,
                onStop: {}
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }

    private func startAgentFromDraft() {
        let text = setupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isCreatingAgent, harness.projectDirectory != nil, harness.isReady else { return }
        isCreatingAgent = true
        Task {
            defer { isCreatingAgent = false }
            if let session = await harness.newSession() {
                setupDraft = ""
                if !(await harness.send(text, in: session, app: appState)) {
                    session.unsentDraft = text
                }
            }
        }
    }

    // MARK: Chat pane (direct Venice)

    private var chatPane: some View {
        VStack(spacing: 0) {
            if appState.isRestoringChat {
                ProgressView("Restoring chats…")
                    .controlSize(.small)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = appState.activeSession {
                if session.messages.isEmpty {
                    EmptyStateView(title: "Ask anything. Zero restrictions.") { EmptyView() }
                } else {
                    ChatView(session: session)
                }
                composer(session: session)
            } else {
                Text("No chat open")
                    .font(Theme.bodySmall)
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func composer(session: ChatSession) -> some View {
        VStack(spacing: 8) {
            if isWaitingForModel, let model = appState.selectedLocalModel {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading \(model.name). Your message sends when it is ready.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 6)
            }
            if let error = session.errorMessage {
                NoticeRow(text: error) { session.errorMessage = nil }
            }
            ComposerBar(
                text: $composerText,
                placeholder: "Ask me anything privately…",
                isBusy: session.isStreaming,
                isSendBlocked: isRoutingChat,
                stopLabel: "Stop generation",
                onSend: { transmit(session: session) },
                onStop: { session.cancel() }
            ) {
                IconButton(systemName: "slider.horizontal.3", label: "Tune this chat", size: 24) {
                    showMonitor(.tune)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .mariDebugSend)) { note in
            composerText = (note.object as? String) ?? ""
            transmit(session: session)
        }
        #endif
    }

    private func transmit(session: ChatSession) {
        let text = composerText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isRoutingChat, !session.isStreaming else { return }
        isRoutingChat = true
        composerText = ""
        session.errorMessage = nil
        Task {
            // A local model that is not in memory yet is loaded first; the message waits for it.
            isWaitingForModel = appState.selectedLocalModel != nil && appState.local.endpoint == nil
            defer {
                isWaitingForModel = false
                isRoutingChat = false
            }
            do {
                let route = try await appState.chatRoute()
                session.send(text: text, route: route, parameters: appState.chatGeneration)
            } catch {
                session.errorMessage = (error as? AppState.ChatRouteError)?.message ?? error.localizedDescription
                if composerText.isEmpty { composerText = text }   // hand the unsent message back
            }
        }
    }
}

struct ChatView: View {
    let session: ChatSession

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(session.messages) { message in
                        MessageBubble(message: message)
                            .id(message.id)
                    }
                }
                .readingColumn()
                .padding(.horizontal, Theme.contentInset)
                .padding(.vertical, 20)
            }
            .scrollEdgeFade()
            .onChange(of: session.messages.last, initial: true) {
                if let last = session.messages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }
}

struct MessageBubble: View {
    let message: ChatSession.DisplayMessage

    var body: some View {
        MessageRow(
            speaker: message.role == .user ? .person : .assistant(name: "Mari"),
            text: message.text,
            isStreaming: message.isStreaming
        )
    }
}

/// Empty workspace copy sits over the wallpaper, aligned to the activity pane.
struct EmptyStateView<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(Theme.displayFont(size: 34))
                .tracking(-0.6)
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: 400, alignment: .leading)
        .shadow(color: .black.opacity(0.55), radius: 12, y: 2)
        .padding(.horizontal, 27)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// A warning with a way to dismiss it, shown above a composer.
struct NoticeRow: View {
    let text: String
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(Theme.warning)
            Text(text)
                .font(Theme.caption)
                .foregroundStyle(Theme.text.opacity(0.9))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let onDismiss {
                Button("Dismiss", action: onDismiss)
                    .buttonStyle(.mari(.quiet, size: .small))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .background(Theme.warning.opacity(0.08), in: Theme.controlShape)
        .overlay(Theme.controlShape.strokeBorder(Theme.warning.opacity(0.22), lineWidth: 1))
    }
}
