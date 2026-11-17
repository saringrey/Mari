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
    @AppStorage("accountDisplayName") private var displayName = AccountProfile.defaultName
    @AppStorage("confirmDeletes") private var confirmDeletes = true
    @State private var pointer: CGPoint?
    @State private var pendingDelete: DeleteTarget?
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
                SidebarDither(appearance: appearance, pointer: pointer)
                ThemeParticles(gimmick: Theme.gimmick)
            }
            // Only the surface feathers: rows, labels and controls sit above the mask,
            // so the panel dissolves into the window without softening any text.
            .mask(Self.edgeFeather)
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                // A few points of movement is enough; every pixel would redraw the rows.
                if let pointer, hypot(point.x - pointer.x, point.y - pointer.y) < 3 { break }
                pointer = point
            case .ended:
                pointer = nil
            }
        }
        .confirmationDialog(
            pendingDelete?.title ?? "",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { target in
            Button(target.confirm, role: .destructive) { performDelete(target) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text(target.message)
        }
    }

    /// Opaque across the body, dissolving across the trailing edge.
    /// The dissolve is long on purpose: a short ramp still reads as a line where the
    /// panel's own colour stops, while a wide one lets the background come through.
    private static var edgeFeather: LinearGradient {
        LinearGradient(stops: [
            .init(color: .black, location: 0.0),
            .init(color: .black, location: 0.80),
            .init(color: .black.opacity(0.80), location: 0.88),
            .init(color: .black.opacity(0.46), location: 0.94),
            .init(color: .black.opacity(0.16), location: 0.98),
            .init(color: .clear, location: 1.0),
        ], startPoint: .leading, endPoint: .trailing)
    }

    /// What can be deleted from the sidebar, and what the confirmation says.
    private enum DeleteTarget: Identifiable {
        case chat(ChatSession)
        case agent(AgentSession)
        case project(String)

        var id: String {
            switch self {
            case .chat(let session): return "chat-\(session.id)"
            case .agent(let session): return "agent-\(session.id)"
            case .project(let path): return "project-\(path)"
            }
        }

        var title: String {
            switch self {
            case .chat: return "Delete this chat?"
            case .agent: return "Delete this agent session?"
            case .project: return "Delete this project?"
            }
        }

        var message: String {
            switch self {
            case .chat: return "The chat is removed from Mari and its local database. This cannot be undone."
            case .agent: return "The session and its transcript are removed. Files it changed stay as they are."
            case .project: return "The project is removed from the sidebar. Its files on disk are not touched."
            }
        }

        var confirm: String {
            switch self {
            case .chat: return "Delete chat"
            case .agent: return "Delete session"
            case .project: return "Delete project"
            }
        }
    }

    private func requestDelete(_ target: DeleteTarget) {
        guard confirmDeletes else { performDelete(target); return }
        pendingDelete = target
    }

    private func performDelete(_ target: DeleteTarget) {
        switch target {
        case .chat(let session): appState.deleteSession(session)
        case .agent(let session): Task { await harness.deleteSession(session) }
        case .project(let path): appState.forgetProject(path)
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
        let name = (path as NSString).lastPathComponent
        return HStack(spacing: 0) {
            Button {
                harness.projectDirectory = path
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(isActive ? Theme.accentBright : .clear).frame(width: 4, height: 4)
                    Text(name)
                        .font(.system(size: 12.5))
                        .foregroundStyle(isActive ? Theme.text : Theme.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 13).padding(.trailing, 4)
                .frame(height: 26)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            RowDeleteButton(label: "Delete project \(name)") { requestDelete(.project(path)) }
                .padding(.trailing, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .rowHighlight(selected: isActive)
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
             .item("Delete project…", icon: "trash", destructive: true) { requestDelete(.project(path)) }]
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
        .padding(.leading, isBusy ? 12 : 13).padding(.trailing, 4)
        .frame(height: 26)
    }

    private func agentSessionRow(_ session: AgentSession) -> some View {
        HStack(spacing: 0) {
            Button {
                harness.activeSessionID = session.id
                appState.showModels = false
            } label: {
                sessionLabel(title: session.title, isActive: session.id == harness.activeSessionID, isBusy: session.isRunning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(session.id == harness.activeSessionID ? .isSelected : [])
            RowDeleteButton(label: "Delete session \(session.title)") { requestDelete(.agent(session)) }
                .padding(.trailing, 2)
                .disabled(session.isRunning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .rowHighlight(selected: session.id == harness.activeSessionID)
        .themedContextMenu {
            [.item("Save to Knowledge", icon: "books.vertical",
                   disabled: session.messages.isEmpty || session.isRunning) {
                Task { await appState.saveKnowledge(from: session) }
             },
             .separator,
             .item("Delete session…", icon: "trash", disabled: session.isRunning,
                   destructive: true) { requestDelete(.agent(session)) }]
        }
    }

    private func chatSessionRow(_ session: ChatSession) -> some View {
        HStack(spacing: 0) {
            Button {
                appState.activeSessionID = session.id
                appState.showModels = false
            } label: {
                sessionLabel(title: session.title, isActive: session.id == appState.activeSessionID, isBusy: session.isStreaming)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(session.id == appState.activeSessionID ? .isSelected : [])
            RowDeleteButton(label: "Delete chat \(session.title)") { requestDelete(.chat(session)) }
                .padding(.trailing, 2)
                .disabled(session.isStreaming)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .rowHighlight(selected: session.id == appState.activeSessionID)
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
             .item("Import a chat…", icon: "square.and.arrow.down") { appState.importSession() },
             .separator,
             .item("Delete chat…", icon: "trash", disabled: session.isStreaming,
                   destructive: true) { requestDelete(.chat(session)) }]
        }
    }

    /// Who is signed in to this Mac, and the way into Settings. Nothing else lives here.
    private var footer: some View {
        HStack(spacing: 8) {
            AccountAvatar(size: 22)
            Text(displayName)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            IconButton(systemName: "gearshape", label: "Settings", size: 26) { appState.openSettings(appState.settingsPane) }
        }
        .padding(.leading, 12).padding(.trailing, 8)
        .padding(.vertical, 9)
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
            AccountAvatar(size: 22).help(displayName).padding(.bottom, 10)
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

/// A quiet trash button at the end of a sidebar row. It stays visible so deleting
/// does not depend on discovering a context menu, and turns red under the pointer.
private struct RowDeleteButton: View {
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.danger : Theme.textTertiary)
                .frame(width: 24, height: 24)
                .background(hovering ? Theme.danger.opacity(0.12) : .clear, in: Theme.rowShape)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityLabel(label)
        .help(label)
    }
}
