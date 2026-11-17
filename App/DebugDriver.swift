#if DEBUG
import SwiftUI
import AppKit
import MariCore

extension Notification.Name {
    static let mariDebugSidebar = Notification.Name("MariDebugSidebar")
    static let mariDebugInspector = Notification.Name("MariDebugInspector")
    static let mariDebugEgg = Notification.Name("MariDebugEgg")
}

/// Development-only remote control, inert unless `MARI_DEBUG_DIR` is set at launch.
///
/// It lets a script check the real UI without screen-recording or accessibility
/// permissions: the app renders its own windows to PNG and presses its own controls.
/// Write commands (one per line) to `$MARI_DEBUG_DIR/cmd`; the file is consumed and
/// `$MARI_DEBUG_DIR/done` is written when they have run.
///
///     mode chat|agent            settings <pane name>|close
///     sidebar expanded|rail|hidden  inspector live|files|tune|closed
///     theme <name>               background <name>|default
///     models <tab name>|close    egg
///     resize <width> <height>      select-local <name fragment>
///     unload                      set <samplingKey> <number|nil>
///     press <label fragment>      type <label fragment>|<text>
///     wait <seconds>              snap <name>
///     hint <setting label>        send <chat message>
///     dump                        quit
@MainActor
final class DebugDriver {
    private let directory: URL
    private let appState: AppState
    private var timer: Timer?
    private var isRunning = false

    static func startIfRequested(appState: AppState) -> DebugDriver? {
        guard let path = ProcessInfo.processInfo.environment["MARI_DEBUG_DIR"], !path.isEmpty else { return nil }
        let driver = DebugDriver(directory: URL(fileURLWithPath: path), appState: appState)
        driver.start()
        return driver
    }

    private init(directory: URL, appState: AppState) {
        self.directory = directory
        self.appState = appState
    }

    private func start() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A directly launched debug build is not always front-most, which leaves its
        // accessibility tree incomplete and its window unable to take synthetic clicks.
        NSApp.activate(ignoringOtherApps: true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.poll() }
        }
    }

    private func poll() async {
        guard !isRunning else { return }
        let commandFile = directory.appendingPathComponent("cmd")
        guard let text = try? String(contentsOf: commandFile, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: commandFile)
        isRunning = true
        var log: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            log.append(await run(String(line)))
        }
        try? log.joined(separator: "\n").write(to: directory.appendingPathComponent("done"), atomically: true, encoding: .utf8)
        isRunning = false
    }

    private func run(_ line: String) async -> String {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        guard let command = parts.first else { return "" }
        let argument = parts.count > 1 ? parts[1] : ""
        switch command {
        case "mode":
            if let mode = AppState.WorkspaceMode.allCases.first(where: { $0.rawValue.lowercased() == argument.lowercased() }) {
                appState.workspaceMode = mode
            }
        case "settings":
            if argument == "close" {
                appState.showSettings = false
            } else if let pane = AppState.SettingsPane.allCases.first(where: { $0.rawValue.lowercased().contains(argument.lowercased()) }) {
                appState.openSettings(pane)
            }
        case "sidebar":
            let mode = argument == "open" ? "expanded" : (argument == "closed" ? "hidden" : argument)
            NotificationCenter.default.post(name: .mariDebugSidebar, object: mode)
        case "theme":
            guard let theme = AppTheme.allCases.first(where: { $0.rawValue == argument.lowercased() }) else {
                return "theme: no theme named \(argument)"
            }
            ThemeStore.shared.select(theme)
        case "background":
            if argument == "default" {
                UserDefaults.standard.set("", forKey: "workspaceBackground")
            } else if let background = WorkspaceBackground.allCases.first(where: { $0.rawValue.lowercased() == argument.lowercased() }) {
                UserDefaults.standard.set(background.rawValue, forKey: "workspaceBackground")
            } else {
                return "background: no background named \(argument)"
            }
        case "models":
            if argument == "close" {
                appState.showModels = false
            } else {
                appState.openModels(AppState.ModelsTab.allCases.first { $0.rawValue.lowercased().contains(argument.lowercased()) })
            }
        case "egg":
            NotificationCenter.default.post(name: .mariDebugEgg, object: nil)
        case "inspector":
            NotificationCenter.default.post(name: .mariDebugInspector, object: argument)
        case "params":
            NotificationCenter.default.post(name: .mariDebugInspector,
                                            object: argument == "open" ? "parameters" : "closed")
        case "select-local":
            guard let model = appState.local.models.first(where: { $0.name.localizedCaseInsensitiveContains(argument) }) else {
                return "select-local: no model matching \(argument)"
            }
            appState.selectLocalModel(model)
        case "unload":
            await appState.local.unload()
        case "set":
            let pieces = argument.split(separator: " ").map(String.init)
            if pieces.count == 2, let key = SamplingKey(rawValue: pieces[0]) {
                appState.generation[key] = Double(pieces[1])
            }
        case "press":
            guard let element = find(argument) else { return "press: nothing labelled \(argument)" }
            return "press \(argument): \(element.accessibilityPerformPress())"
        case "type":
            let pieces = argument.split(separator: "|", maxSplits: 1).map(String.init)
            guard pieces.count == 2, let element = find(pieces[0]) else { return "type: nothing labelled \(argument)" }
            element.setAccessibilityFocused(true)
            element.setAccessibilityValue(pieces[1])
        case "hint":
            NotificationCenter.default.post(name: .mariDebugShowHint, object: argument)
        case "send":
            if appState.workspaceMode == .agent, let session = appState.harness.activeSession {
                let accepted = await appState.harness.send(argument, in: session, app: appState)
                return accepted ? "ok send" : "send failed: \(session.errorMessage ?? "busy")"
            }
            NotificationCenter.default.post(name: .mariDebugSend, object: argument)
        case "agent-project":
            guard FileManager.default.fileExists(atPath: argument) else { return "project not found" }
            appState.harness.projectDirectory = argument
            guard await appState.harness.newSession() != nil else {
                return "session failed: \(appState.harness.serverError ?? "restoring")"
            }
        case "project":
            appState.harness.projectDirectory = argument
        case "forget-project":
            appState.forgetProject(argument)
        case "private-profile":
            appState.harness.usesPrivateProfile = argument == "on"
        case "discard-session":
            guard let session = appState.harness.activeSession, session.title.hasPrefix(argument), !argument.isEmpty else {
                return "discard-session: active session title does not start with \(argument)"
            }
            await appState.harness.deleteSession(session)
        case "monitor-dump":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            return session.monitor.events.map { "[\($0.kind)] \($0.title): \($0.body.prefix(120))" }.joined(separator: " || ")
        case "exec-mode":
            guard let mode = ExecutionMode.allCases.first(where: { $0.displayName.lowercased() == argument.lowercased() }) else {
                return "exec-mode: unknown mode \(argument)"
            }
            appState.harness.policy.mode = mode
        case "permissions":
            let pending = appState.harness.pendingPermissions
            return "pending=\(pending.count) " + pending.map { "\($0.action):\($0.resources.joined(separator: ","))" }.joined(separator: " | ")
        case "permit":
            guard let request = appState.harness.pendingPermissions.first else { return "permit: nothing pending" }
            let decision: PermissionDecision = argument == "always" ? .always : (argument == "reject" ? .reject : .once)
            await appState.harness.reply(to: request, decision: decision)
            return "permit \(argument): \(request.action)"
        case "interrupt":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            await appState.harness.interrupt(session)
        case "compact":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            await appState.harness.compact(session, app: appState)
            return "compact error=\(session.errorMessage ?? "-")"
        case "tools-dump":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            return "tools=\(session.tools.count) " + session.tools.map { "[\($0.state)] \($0.input.prefix(80)) => \(($0.output ?? "").prefix(80))" }.joined(separator: " || ")
        case "transcript":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            return session.messages.map { "<\($0.role)> \($0.text.prefix(220))\($0.reasoning.isEmpty ? "" : " {reasoning \($0.reasoning.count) chars}")" }.joined(separator: " || ")
        case "diffs":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            await appState.harness.refreshDiff(session)
            return "diffs=\(session.diffs.count) " + session.diffs.map { "\($0.file) +\($0.additions) -\($0.deletions)" }.joined(separator: ", ")
        case "sessions":
            return appState.harness.sessions.map { "\($0.id == appState.harness.activeSessionID ? "*" : " ")\($0.title) [\($0.directory ?? "-")] msgs=\($0.messages.count) running=\($0.isRunning)" }.joined(separator: " || ")
        case "select-session":
            guard let session = appState.harness.sessions.first(where: { $0.title.hasPrefix(argument) }) else { return "select-session: none" }
            appState.harness.activeSessionID = session.id
        case "new-agent-session":
            guard await appState.harness.newSession() != nil else {
                return "session failed: \(appState.harness.serverError ?? "restoring")"
            }
        case "engine":
            guard let engine = AgentEngine.allCases.first(where: { $0.rawValue.lowercased() == argument.lowercased() }) else {
                return "engine: \(appState.harness.engine.rawValue)"
            }
            appState.harness.engine = engine
        case "server":
            return "engine=\(appState.harness.engine.rawValue) state=\(appState.harness.serverState) error=\(appState.harness.serverError ?? "-") private=\(appState.harness.usesPrivateProfile) blocked=\(appState.harness.providerBlocked)"
        case "reply-limit":
            if let limit = Int(argument) { appState.harness.localReplyLimit = limit }
        case "local-state":
            return "local=\(appState.local.loadState) selected=\(appState.selectedLocalModel?.name ?? "-") model=\(appState.currentModelName)"
        case "skills":
            return appState.skills.skills.map { "\($0.isEnabled ? "+" : "-")\($0.title)" }.joined(separator: ", ")
        case "toggle-skill":
            guard let skill = appState.skills.skills.first(where: { $0.title.localizedCaseInsensitiveContains(argument) }) else { return "toggle-skill: none" }
            appState.skills.toggle(skill)
        case "detach-knowledge":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            appState.attachKnowledge(nil, to: session)
        case "drop-knowledge":
            guard let entry = appState.knowledge.first(where: { $0.title.hasPrefix(argument) }), !argument.isEmpty else { return "drop-knowledge: none" }
            await appState.deleteKnowledge(entry)
        case "open-file":
            appState.editor.open(URL(fileURLWithPath: argument))
            return "open files=\(appState.editor.openFiles.count)"
        case "agent-status":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            return "model=\(session.modelID ?? "-") running=\(session.isRunning) messages=\(session.messages.count) tools=\(session.tools.count) error=\(session.errorMessage ?? "-")"
        case "save-knowledge":
            guard let session = appState.harness.activeSession else { return "no agent session" }
            await appState.saveKnowledge(from: session)
            return "saved conversations=\(appState.knowledge.count)"
        case "attach-knowledge":
            guard let session = appState.harness.activeSession, let entry = appState.knowledge.first else { return "nothing to attach" }
            appState.attachKnowledge(entry, to: session)
        case "notice-reset":
            appState.local.acknowledgedIDs = []
            appState.local.acknowledgeNone()
        case "quit":
            NSApp.terminate(nil)
        case "wait":
            try? await Task.sleep(nanoseconds: UInt64((Double(argument) ?? 0.5) * 1_000_000_000))
        case "resize":
            let dimensions = argument.split(separator: " ").compactMap { Double($0) }
            guard dimensions.count == 2, dimensions.allSatisfy({ $0.isFinite && $0 > 0 }),
                   let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Mari Native" }) else {
                return "resize: expected width and height for the workspace window"
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.setContentSize(NSSize(width: dimensions[0], height: dimensions[1]))
        case "snap":
            return snap(argument)
        case "shot":
            return shot(argument)
        case "click":
            // click <x> <y>, in points from the workspace window's top-left corner.
            let point = argument.split(separator: " ").compactMap { Double($0) }
            guard point.count == 2,
                  let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Mari Native" }),
                  let height = window.contentView?.bounds.height else {
                return "click: expected x and y inside the workspace window"
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: point[0], y: height - point[1]), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        case "drag":
            // drag <x1> <y1> <x2> <y2>, in points from the workspace window's top-left corner.
            let v = argument.split(separator: " ").compactMap { Double($0) }
            guard v.count == 4,
                  let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Mari Native" }),
                  let height = window.contentView?.bounds.height else {
                return "drag: expected x1 y1 x2 y2 inside the workspace window"
            }
            func post(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
                if let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            post(.leftMouseDown, v[0], v[1])
            for step in 1...8 {
                let t = Double(step) / 8
                post(.leftMouseDragged, v[0] + (v[2] - v[0]) * t, v[1] + (v[3] - v[1]) * t)
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            post(.leftMouseUp, v[2], v[3])
            try? await Task.sleep(nanoseconds: 150_000_000)
        case "rightclick":
            // rightclick <x> <y>, in points from the workspace window's top-left corner.
            let point = argument.split(separator: " ").compactMap { Double($0) }
            guard point.count == 2,
                  let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Mari Native" }),
                  let height = window.contentView?.bounds.height,
                  let event = NSEvent.mouseEvent(
                      with: .rightMouseDown, location: NSPoint(x: point[0], y: height - point[1]), modifierFlags: [],
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
                return "rightclick: expected x and y inside the workspace window"
            }
            NSApp.postEvent(event, atStart: false)
        case "dump":
            let labels = allElements().compactMap(describe).joined(separator: "\n")
            try? labels.write(to: directory.appendingPathComponent("dump.txt"), atomically: true, encoding: .utf8)
        default:
            return "unknown command: \(command)"
        }
        return "ok \(line)"
    }

    // MARK: Rendering

    /// Draws every visible window, title bar included, into `<name>-<n>.png`.
    private func snap(_ name: String) -> String {
        var written: [String] = []
        let windows = NSApp.windows.filter { $0.isVisible && $0.frame.width > 40 }
        for (index, window) in windows.enumerated() {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { continue }
            let file = directory.appendingPathComponent("\(name)-\(index).png")
            try? data.write(to: file)
            written.append("\(file.lastPathComponent) \(Int(view.bounds.width))x\(Int(view.bounds.height)) \(type(of: window))")
        }
        return "snap: " + written.joined(separator: ", ")
    }

    /// Captures the workspace window as the window server composites it, so Metal layers
    /// (shader backgrounds) are included. An app may capture its own windows without
    /// screen-recording permission. The call is looked up at run time because the SDK hides it.
    private func shot(_ name: String) -> String {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Mari Native" }) else {
            return "shot: no workspace window"
        }
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            return "shot: capture call unavailable"
        }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        // .null bounds, "including this window" only, best resolution without the shadow.
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue() else {
            return "shot: capture failed"
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return "shot: encode failed" }
        try? data.write(to: directory.appendingPathComponent("\(name).png"))
        return "shot: \(name).png \(image.width)x\(image.height)"
    }

    // MARK: Accessibility tree (in-process)

    private func allElements() -> [NSAccessibilityProtocol] {
        var result: [NSAccessibilityProtocol] = []
        var queue: [Any] = NSApp.windows.filter(\.isVisible)
        var visited = 0
        while !queue.isEmpty, visited < 6000 {
            let next = queue.removeFirst()
            visited += 1
            guard let element = next as? NSAccessibilityProtocol else { continue }
            result.append(element)
            queue.append(contentsOf: element.accessibilityChildren() ?? [])
        }
        return result
    }

    private func describe(_ element: NSAccessibilityProtocol) -> String? {
        let role = element.accessibilityRole()?.rawValue ?? "?"
        let texts = [element.accessibilityLabel(), element.accessibilityTitle(),
                     element.accessibilityValue() as? String, element.accessibilityPlaceholderValue()]
            .compactMap { $0 }.filter { !$0.isEmpty }
        guard !texts.isEmpty else { return nil }
        return "\(role): \(texts.joined(separator: " | "))"
    }

    /// Front-most windows are searched first so a sheet's controls win over the window behind it.
    private func find(_ fragment: String) -> NSAccessibilityProtocol? {
        let candidates = allElements().reversed().filter { element in
            let texts = [element.accessibilityLabel(), element.accessibilityTitle(), element.accessibilityPlaceholderValue()]
            return texts.compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(fragment) }
        }
        let exact = candidates.first { element in
            [element.accessibilityLabel(), element.accessibilityTitle()].compactMap { $0 }
                .contains { $0.caseInsensitiveCompare(fragment) == .orderedSame }
        }
        return exact ?? candidates.first
    }
}
#endif
