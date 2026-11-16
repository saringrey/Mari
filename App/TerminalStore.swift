import AppKit
import Foundation
import Observation
import SwiftTerm
import MariCore

/// One PTY-backed terminal tab. Owns its LocalProcessTerminalView so switching
/// tabs or hiding the pane never disturbs the running process or scrollback.
@MainActor
@Observable
final class TerminalSession: Identifiable, LocalProcessTerminalViewDelegate {
    let id = UUID()
    let view: LocalProcessTerminalView
    let shellPath: String
    private(set) var title = "Terminal"
    private(set) var directory: String?
    private(set) var isRunning = false
    private(set) var exitCode: Int32?
    private(set) var launchError: String?

    init(shellPath: String, directory: String?) {
        self.shellPath = shellPath
        self.directory = directory

        var options = TerminalOptions.default
        options.scrollback = 5000
        options.cursorStyle = .steadyBar
        view = LocalProcessTerminalView(
            frame: .zero,
            font: .monospacedSystemFont(ofSize: 12, weight: .regular),
            options: options
        )
        Self.applyMariTheme(to: view)
        view.processDelegate = self
    }

    func start() {
        guard !isRunning, exitCode == nil else { return }
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        env["TERM_PROGRAM"] = "MariNative"
        if shellPath.hasSuffix("zsh"), let integration = ZshIntegration.ensureInstalled() {
            if let userZdotdir = env["ZDOTDIR"], !userZdotdir.isEmpty {
                env["MARI_USER_ZDOTDIR"] = userZdotdir
            }
            env["ZDOTDIR"] = integration.path
        }
        isRunning = true
        view.startProcess(
            executable: shellPath,
            args: ["-l"],
            environment: env.map { "\($0.key)=\($0.value)" }.sorted(),
            currentDirectory: directory
        )
    }

    /// Kills the shell's whole process group (shell + jobs), then releases the view.
    func terminate() {
        let pid = view.process?.shellPid ?? 0
        if pid > 1 { ProcessGroup.terminate(pgid: pid) }
        isRunning = false
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        self.title = title.isEmpty ? "Terminal" : title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        // OSC 7 payload is a file:// URI emitted by the shell; treat as untrusted text.
        guard let directory, !directory.isEmpty else { return }
        if let url = URL(string: directory), url.isFileURL {
            self.directory = url.path
        } else {
            self.directory = directory
        }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        isRunning = false
        self.exitCode = exitCode
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        isRunning = false
        launchError = "\(error)"
    }

    // MARK: Theme

    /// Colours the terminal from the selected theme. Called again when the theme changes.
    func applyTheme() { Self.applyMariTheme(to: view) }

    private static func applyMariTheme(to view: LocalProcessTerminalView) {
        view.nativeBackgroundColor = NSColor(Theme.backgroundDeep)
        view.nativeForegroundColor = NSColor(Theme.text)
        view.caretColor = NSColor(Theme.accentBright)
        view.selectedTextBackgroundColor = NSColor(Theme.accent.opacity(0.32))
        view.selectedTextForegroundColor = NSColor(Theme.text)
        func c(_ hex: UInt32) -> SwiftTerm.Color {
            SwiftTerm.Color(red8: UInt16((hex >> 16) & 0xFF), green8: UInt16((hex >> 8) & 0xFF), blue8: UInt16(hex & 0xFF))
        }
        // black, red, green, yellow, blue, magenta, cyan, white; then the bright row.
        view.installColors(Theme.ansi.map(c))
        view.needsDisplay = true
    }
}

@MainActor
@Observable
final class TerminalStore {
    private(set) var sessions: [TerminalSession] = []
    var activeSessionID: UUID?
    var isVisible = false
    var paneHeight: CGFloat = 260

    var activeSession: TerminalSession? { sessions.first { $0.id == activeSessionID } }

    func toggle(projectDirectory: String?) {
        isVisible.toggle()
        if isVisible && sessions.isEmpty { newSession(directory: projectDirectory) }
    }

    /// Opens the pane and types `text` at the prompt without running it, so the user reads it first.
    func type(_ text: String, projectDirectory: String?) {
        isVisible = true
        if sessions.isEmpty { newSession(directory: projectDirectory) }
        let session = activeSession
        // A new shell needs a moment before it reads input.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { session?.view.send(txt: text) }
    }

    func applyTheme() {
        for session in sessions { session.applyTheme() }
    }

    func newSession(directory: String?) {
        let session = TerminalSession(shellPath: Self.defaultShell(), directory: directory)
        sessions.append(session)
        activeSessionID = session.id
        session.start()
    }

    func close(_ session: TerminalSession) {
        session.terminate()
        sessions.removeAll { $0.id == session.id }
        if activeSessionID == session.id { activeSessionID = sessions.last?.id }
    }

    func restart(_ session: TerminalSession) {
        let directory = session.directory
        close(session)
        newSession(directory: directory)
    }

    /// App teardown: kill every session's process group.
    func shutdown() {
        for session in sessions { session.terminate() }
        sessions.removeAll()
        activeSessionID = nil
    }

    static func defaultShell() -> String {
        if let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        if let shell = ProcessInfo.processInfo.environment["SHELL"],
           FileManager.default.isExecutableFile(atPath: shell) { return shell }
        return "/bin/zsh"
    }
}
