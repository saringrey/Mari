import SwiftUI
import MariCore

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var composerText = ""
    @State private var attachments: [ComposerAttachment] = []
    /// True while a message waits for the selected local model to finish loading.
    @State private var isWaitingForModel = false
    @State private var isRoutingChat = false
    @State private var setupDraft = ""
    @State private var setupAttachments: [ComposerAttachment] = []
    @State private var isCreatingAgent = false
    @State private var showNewProject = false
    @State private var window: NSWindow?
    @State private var dragStartWidth: CGFloat?
    @State private var stormStartedAt: Date?
    /// Width of the top bar's right-hand controls, which the centred model keeps clear of.
    @State private var trailingControlsWidth: CGFloat = 330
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
                            // The conversation sits on a near-opaque surface: text over a moving
                            // background is what made replies hard to read. Its leading edge
                            // fades in, so the sidebar and the pane cross-fade instead of meeting.
                            .background {
                                // Surfaces cross-fade at both seams instead of butting up: the
                                // fade only touches the surface, never the text on top of it.
                                HStack(spacing: 0) {
                                    LinearGradient(colors: [.clear, surfaceFill],
                                                   startPoint: .leading, endPoint: .trailing)
                                        .frame(width: 26)
                                    surfaceFill
                                    LinearGradient(colors: [surfaceFill, .clear],
                                                   startPoint: .leading, endPoint: .trailing)
                                        .frame(width: monitorVisible ? 26 : 0)
                                }
                            }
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

    /// The conversation's own surface: nearly opaque, so replies stay readable.
    private var surfaceFill: Color { Theme.background.opacity(hasConversation ? 0.97 : 0) }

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
        ZStack {
            // Dragging anywhere the controls do not cover moves the window.
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .accessibilityHidden(true)

            // The model is the only thing in the middle of the bar. The chat and project
            // names live in the sidebar, where they can be chosen and deleted. It keeps clear
            // of the controls on the right (and the same width on the left, so it stays
            // centred): in a narrow window the name truncates instead of sliding under them.
            ModelSelector()
                .frame(maxWidth: .infinity)
                .padding(.horizontal, trailingControlsWidth + 8)

            HStack(spacing: 7) {
                if sidebarMode == .hidden {
                    // Room for the window controls, which sit over the bar when the sidebar is away.
                    Color.clear.frame(width: 62, height: 1)
                    IconButton(systemName: "sidebar.left", label: sidebarMode.toggleLabel, size: 26) {
                        setSidebarMode(.expanded)
                    }
                }
                Spacer(minLength: 8)
            }

            HStack(spacing: 7) {
                modeToggle.frame(width: 124)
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
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .help("Find, choose and shape models (⇧⌘M)")
                IconButton(systemName: "plus", label: newSessionLabel, size: 26) { startNewSession() }
                    .disabled(appState.workspaceMode == .agent && harness.projectDirectory != nil && !harness.isReady)
                IconButton(systemName: "terminal", label: "\(appState.terminal.isVisible ? "Hide" : "Show") Terminal (⌘J)",
                           isActive: appState.terminal.isVisible, size: 26) {
                    appState.showModels = false
                    appState.terminal.toggle(projectDirectory: harness.projectDirectory)
                }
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
            .fixedSize(horizontal: true, vertical: false)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trailingControlsWidth = $0 }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .foregroundStyle(Theme.text)
        .padding(.leading, 10)
        .padding(.trailing, 9)
        .frame(height: 40)
        .background {
            // The bar's own surface fades into the sidebar on the left and into the pane
            // below it, so the chrome reads as one continuous material.
            WorkspaceGlass(appearance: appearance, minimumOpacity: 0.70, textureStrength: 0.2)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: 0.045),
                ], startPoint: .leading, endPoint: .trailing))
                .mask(LinearGradient(stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black, location: 0.80),
                    .init(color: .clear, location: 1.0),
                ], startPoint: .top, endPoint: .bottom))
        }
        .background {
            // The sidebar shortcut lives here so it works whichever size the sidebar is.
            Button("Change sidebar size") { setSidebarMode(sidebarMode.next) }
                .keyboardShortcut("1", modifiers: [.command, .option])
                .opacity(0)
                .accessibilityHidden(true)
        }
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
                isBusy: false,
                isSendBlocked: harness.projectDirectory == nil || !harness.isReady || isCreatingAgent,
                sendLabel: "Start agent",
                attachments: $setupAttachments,
                modelSlot: AnyView(ModelSelector()),
                onSend: startAgentFromDraft,
                onStop: {}
            ) {
                ExecutionModePicker()
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }

    private func startAgentFromDraft() {
        let typed = setupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = setupAttachments
        let text = [typed, AttachmentPicker.contextBlock(attached)]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        guard !text.isEmpty, !isCreatingAgent, harness.projectDirectory != nil, harness.isReady else { return }
        isCreatingAgent = true
        Task {
            defer { isCreatingAgent = false }
            if let session = await harness.newSession() {
                setupDraft = ""
                setupAttachments = []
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
                placeholder: "Whats the move?",
                isBusy: session.isStreaming,
                isSendBlocked: isRoutingChat,
                stopLabel: "Stop generation",
                attachments: $attachments,
                modelSlot: AnyView(ModelSelector()),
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
        let typed = composerText
        let attached = attachments
        let text = [typed, AttachmentPicker.contextBlock(attached)]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isRoutingChat, !session.isStreaming else { return }
        isRoutingChat = true
        composerText = ""
        attachments = []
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
                // Hand the unsent message and its files back.
                if composerText.isEmpty { composerText = typed }
                attachments = attached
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
    @AppStorage("chatTimestamps") private var chatTimestamps = false

    var body: some View {
        MessageRow(
            speaker: message.role == .user ? .person : .assistant(name: "Mari"),
            text: message.text,
            isStreaming: message.isStreaming,
            timestamp: chatTimestamps ? message.createdAt : nil
        )
    }
}

/// Empty workspace copy sits over the wallpaper, aligned to the activity pane.
struct EmptyStateView<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShimmeringTitle(text: title, emphasis: "Zero", size: 34)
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
