import SwiftUI
import AppKit
import MariCore

/// How much of the left sidebar is showing. Dragging its edge moves through all three.
enum SidebarMode: String {
    case expanded, rail, hidden

    var next: SidebarMode {
        switch self {
        case .expanded: return .rail
        case .rail: return .hidden
        case .hidden: return .expanded
        }
    }

    var toggleLabel: String {
        switch self {
        case .expanded: return "Shrink sidebar to icons"
        case .rail: return "Hide sidebar"
        case .hidden: return "Show sidebar"
        }
    }
}

struct LeftSidebar: View {
    static let railWidth: CGFloat = 64
    static let widthRange: ClosedRange<CGFloat> = 196...400
    /// Room left clear at the top for the window controls.
    static let controlsHeight: CGFloat = 36

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sidebarProjectsExpanded") private var projectsExpanded = true
    @AppStorage("sidebarSessionsExpanded") private var sessionsExpanded = true
    let mode: SidebarMode
    let width: CGFloat
    let appearance: WorkspaceAppearance
    let setMode: (SidebarMode) -> Void
    let newProject: () -> Void
    let newSession: () -> Void
    let onSecret: () -> Void

    private var harness: HarnessStore { appState.harness }
    private var isAgent: Bool { appState.workspaceMode == .agent }
    private var isWorking: Bool {
        harness.hasActiveWork || appState.sessions.contains(where: \.isStreaming)
    }

    var body: some View {
        Group {
            if mode == .rail { rail } else { expanded }
        }
        .foregroundStyle(Theme.text)
        .background {
            ZStack {
                WorkspaceGlass(appearance: appearance)
                ThemeParticles(gimmick: Theme.gimmick)
            }
        }
    }

    // MARK: Expanded

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 0) {
            dragStrip
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if isAgent { projects }
                    sessions
                }
                .padding(.horizontal, 8)
                .padding(.top, 10)
            }
            footer
        }
    }

    private var dragStrip: some View {
        Color.clear
            .frame(height: Self.controlsHeight)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .accessibilityHidden(true)
    }

    /// The mark and the name fill the header: both scale with the sidebar's width.
    private var header: some View {
        let inset: CGFloat = 14
        let toggle: CGFloat = 26
        let markSize = min(66, max(30, (width - inset * 2 - toggle - 14) / 3.05))
        return HStack(alignment: .center, spacing: 8) {
            MarkButton(size: markSize, isWorking: isWorking, onSecret: onSecret)
            Wordmark(size: markSize * 0.98)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            IconButton(systemName: "sidebar.left", label: mode.toggleLabel, size: toggle) { setMode(mode.next) }
        }
        .padding(.horizontal, inset)
        .padding(.bottom, 6)
        .frame(height: markSize + 10)
        .background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
    }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionRow(title: "Projects", count: nil, isExpanded: $projectsExpanded,
                       addLabel: "New project", onAdd: newProject) {
                Image(systemName: "folder").font(.system(size: 12)).frame(width: 16)
            }
            if projectsExpanded {
                if appState.recentProjects.isEmpty {
                    emptyNote("No projects yet. Add one with +.")
                }
                ForEach(appState.recentProjects, id: \.self) { path in
                    projectRow(path)
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func projectRow(_ path: String) -> some View {
        let isActive = harness.projectDirectory == path
        return Button {
            harness.projectDirectory = path
        } label: {
            HStack(spacing: 8) {
                Circle().fill(isActive ? Theme.accentBright : .clear).frame(width: 4, height: 4)
                Text((path as NSString).lastPathComponent)
                    .font(.system(size: 12.5))
                    .foregroundStyle(isActive ? Theme.text : Theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, 13).padding(.trailing, 8)
            .frame(height: 26)
            .rowHighlight(selected: isActive)
        }
        .buttonStyle(.plain)
        .help((path as NSString).abbreviatingWithTildeInPath)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .themedContextMenu {
            [.item("Show in Finder", icon: "folder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
             },
             .item("Open terminal here", icon: "terminal") {
                appState.terminal.isVisible = true
                appState.terminal.newSession(directory: path)
             },
             .separator,
             .item("Remove from Mari", icon: "minus.circle", destructive: true) { appState.forgetProject(path) }]
        }
    }

    private var sessions: some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionRow(title: isAgent ? "Agent Sessions" : "Chats",
                       count: isAgent ? harness.sessions.count : appState.sessions.count,
                       isExpanded: $sessionsExpanded,
                       addLabel: isAgent ? "New agent session" : "New chat", onAdd: newSession) {
                if isAgent {
                    RobotGlyph(size: 15).frame(width: 16)
                } else {
                    Image(systemName: "bubble.left").font(.system(size: 12)).frame(width: 16)
                }
            }
            if sessionsExpanded {
                if isAgent {
                    if harness.sessions.isEmpty { emptyNote("No sessions yet.") }
                    ForEach(harness.sessions) { agentSessionRow($0) }
                } else {
                    ForEach(appState.sessions) { chatSessionRow($0) }
                }
            }
        }
    }

    private func sectionRow<Icon: View>(title: String, count: Int?, isExpanded: Binding<Bool>,
                                        addLabel: String, onAdd: @escaping () -> Void,
                                        @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 2) {
            Button {
                withAnimation(reduceMotion ? nil : Theme.settle) { isExpanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 8) {
                    icon().foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    if let count, count > 0 {
                        Text(count.formatted()).font(Theme.numeric).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.leading, 7).padding(.trailing, 4)
                .frame(height: 28)
                .rowHighlight()
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded.wrappedValue ? "Expanded" : "Collapsed")
            IconButton(systemName: "plus", label: addLabel, size: 24, action: onAdd)
        }
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(Theme.caption).foregroundStyle(Theme.textTertiary)
            .padding(.leading, 31).padding(.vertical, 4)
    }

    private func sessionLabel(title: String, isActive: Bool, isBusy: Bool) -> some View {
        HStack(spacing: 8) {
            if isBusy {
                StatusDot(color: Theme.accentBright, pulsing: true).accessibilityLabel("Working")
            } else {
                Circle().fill(isActive ? Theme.accentBright : .clear).frame(width: 4, height: 4)
            }
            Text(title)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .foregroundStyle(isActive ? Theme.text : Theme.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.leading, isBusy ? 12 : 13).padding(.trailing, 8)
        .frame(height: 26)
        .rowHighlight(selected: isActive)
    }

    private func agentSessionRow(_ session: AgentSession) -> some View {
        Button {
            harness.activeSessionID = session.id
            appState.showModels = false
        } label: {
            sessionLabel(title: session.title, isActive: session.id == harness.activeSessionID, isBusy: session.isRunning)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(session.id == harness.activeSessionID ? .isSelected : [])
        .themedContextMenu {
            [.item("Save to Knowledge", icon: "books.vertical",
                   disabled: session.messages.isEmpty || session.isRunning) {
                Task { await appState.saveKnowledge(from: session) }
            }]
        }
    }

    private func chatSessionRow(_ session: ChatSession) -> some View {
        Button {
            appState.activeSessionID = session.id
            appState.showModels = false
        } label: {
            sessionLabel(title: session.title, isActive: session.id == appState.activeSessionID, isBusy: session.isStreaming)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(session.id == appState.activeSessionID ? .isSelected : [])
        .themedContextMenu {
            [.item("Save to Knowledge", icon: "books.vertical",
                   disabled: session.messages.isEmpty || session.isStreaming) {
                Task { await appState.saveKnowledge(from: session) }
             },
             .item("Export chat…", icon: "square.and.arrow.up") {
                appState.activeSessionID = session.id
                appState.exportActiveSession()
             },
             .separator,
             .item("Import a chat…", icon: "square.and.arrow.down") { appState.importSession() }]
        }
    }

    /// Who is signed in to this Mac, and the way into Settings. Nothing else lives here.
    private var footer: some View {
        HStack(spacing: 8) {
            avatar
            Text(NSUserName())
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            IconButton(systemName: "gearshape", label: "Settings", size: 26) { appState.openSettings(appState.settingsPane) }
        }
        .padding(.leading, 12).padding(.trailing, 8)
        .padding(.vertical, 9)
    }

    private var avatar: some View {
        Text(NSUserName().prefix(1).uppercased())
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.onAccent)
            .frame(width: 22, height: 22)
            .background(Theme.accent, in: Circle())
            .accessibilityHidden(true)
    }

    // MARK: Icons only

    private var rail: some View {
        VStack(spacing: 6) {
            dragStrip
            MarkButton(size: 32, isWorking: isWorking, onSecret: onSecret)
                .padding(.bottom, 2)
            IconButton(systemName: "sidebar.left", label: mode.toggleLabel, size: 28) { setMode(mode.next) }
            Color.clear.frame(height: 6)
            if isAgent {
                railButton(label: "Projects") {
                    projectsExpanded = true
                    setMode(.expanded)
                } icon: {
                    Image(systemName: "folder").font(.system(size: 14))
                }
            }
            railButton(label: isAgent ? "Agent Sessions" : "Chats") {
                sessionsExpanded = true
                setMode(.expanded)
            } icon: {
                if isAgent { RobotGlyph(size: 17) } else { Image(systemName: "bubble.left").font(.system(size: 14)) }
            }
            IconButton(systemName: "plus", label: isAgent ? "New agent session" : "New chat", size: 28, action: newSession)
            Spacer(minLength: 0)
            IconButton(systemName: "gearshape", label: "Settings", size: 28) { appState.openSettings(appState.settingsPane) }
            avatar.help(NSUserName()).padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity)
    }

    private func railButton<Icon: View>(label: String, action: @escaping () -> Void,
                                        @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            icon()
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28)
                .rowHighlight()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}
