import SwiftUI
import SwiftTerm

/// Hosts a session-owned terminal view. The view lives in TerminalSession, so
/// tab switches and pane hides preserve the process and scrollback.
struct TerminalHostView: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let view = session.view
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {}
}

struct TerminalPaneView: View {
    @Environment(AppState.self) private var appState
    private var terminal: TerminalStore { appState.terminal }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let session = terminal.activeSession {
                TerminalHostView(session: session)
                    .id(session.id)
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Text("No terminal sessions")
                        .font(Theme.bodySmall)
                        .foregroundStyle(Theme.textTertiary)
                    Button("New Terminal") { terminal.newSession(directory: appState.harness.projectDirectory) }
                        .buttonStyle(.plain)
                        .font(Theme.bodySmall.weight(.semibold))
                        .foregroundStyle(Theme.accentBright)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.backgroundDeep)
    }

    private var header: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(terminal.sessions) { session in
                        tab(session)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let session = terminal.activeSession {
                if let dir = session.directory {
                    Text(abbreviatePath(dir))
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(dir)
                        .frame(maxWidth: 220, alignment: .trailing)
                }
                if !session.isRunning {
                    Button {
                        terminal.restart(session)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Restart shell")
                }
            }

            Button {
                terminal.newSession(directory: appState.harness.projectDirectory)
            } label: {
                Image(systemName: "plus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("New terminal tab")

            Button {
                terminal.isVisible = false
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Hide terminal (⌘J)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.backgroundDeep)
    }

    private func tab(_ session: TerminalSession) -> some View {
        let isActive = session.id == terminal.activeSessionID
        return HStack(spacing: 6) {
            StatusDot(color: statusColor(session))
            Text(session.title)
                .font(Theme.caption)
                .foregroundStyle(isActive ? Theme.text : Theme.textSecondary)
                .lineLimit(1)
            if !session.isRunning, let code = session.exitCode {
                Text("(\(code))")
                    .font(Theme.monoSmall)
                    .foregroundStyle(code == 0 ? Theme.textTertiary : Theme.danger)
            }
            Button {
                terminal.close(session)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Close tab — terminates the shell and its jobs")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: 180)
        .rowHighlight(selected: isActive)
        .onTapGesture { terminal.activeSessionID = session.id }
    }

    private func statusColor(_ session: TerminalSession) -> SwiftUI.Color {
        if session.isRunning { return Theme.accentBright }
        if session.launchError != nil { return Theme.danger }
        return session.exitCode == 0 ? Theme.success : Theme.warning
    }

    private func abbreviatePath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

/// Drag handle that resizes the terminal pane.
struct TerminalResizeHandle: View {
    @Environment(AppState.self) private var appState
    @State private var dragStartHeight: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(height: 1)
            .overlay {
                Rectangle()
                    .fill(Color.clear)
                    .frame(height: 7)
                    .contentShape(Rectangle())
            }
            .onHover { hovering in
                if hovering { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = dragStartHeight ?? appState.terminal.paneHeight
                        if dragStartHeight == nil { dragStartHeight = start }
                        appState.terminal.paneHeight = min(560, max(140, start - value.translation.height))
                    }
                    .onEnded { _ in dragStartHeight = nil }
            )
    }
}