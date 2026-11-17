import SwiftUI
import AppKit

/// What to clear before a large model is loaded. Only Mari's own work and, optionally,
/// other apps the user has open — never macOS itself.
struct ModelPrepOptions {
    var unloadModel = true
    var stopAgent = true
    var closeTerminals = true
    var quitOtherApps = false
}

struct ModelPrepResult: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

/// Frees memory and CPU before a model loads: stops Mari's servers, shells and loaded
/// model, then asks other apps to quit. Finder, the Dock and macOS services stay running.
@MainActor
@Observable
final class ModelPrepRunner {
    private(set) var isRunning = false
    private(set) var results: [ModelPrepResult] = []
    private(set) var hasRun = false

    func run(app: AppState, options: ModelPrepOptions) async {
        guard !isRunning else { return }
        isRunning = true
        results = []
        hasRun = true
        defer { isRunning = false }

        if options.unloadModel {
            if let name = app.local.activeModel?.name {
                await app.local.unload()
                results.append(ModelPrepResult(text: "Unloaded \(name)."))
            } else {
                results.append(ModelPrepResult(text: "No local model was loaded."))
            }
        }

        if options.stopAgent {
            let wasRunning = app.harness.isServerRunning
            let connectedMCP = app.mcp.servers.filter { app.mcp.states[$0.id] == .connected }.count
            if wasRunning { await app.harness.stopServer() }
            if connectedMCP > 0 { app.mcp.emergencyStop() }
            results.append(ModelPrepResult(
                text: wasRunning ? "Agent server stopped." : "Agent server was already stopped."))
            if connectedMCP > 0 {
                results.append(ModelPrepResult(text: "Disconnected \(connectedMCP) MCP server(s)."))
            }
        }

        if options.closeTerminals {
            let count = app.terminal.sessions.count
            if count > 0 {
                app.terminal.shutdown()
                app.terminal.isVisible = false
                results.append(ModelPrepResult(text: "Closed \(count) terminal session(s)."))
            } else {
                results.append(ModelPrepResult(text: "No terminal sessions were open."))
            }
        }

        if options.quitOtherApps {
            let asked = await Self.quitOtherApps()
            results.append(ModelPrepResult(
                text: asked.isEmpty
                    ? "No other apps were open."
                    : "Asked \(asked.count.formatted()) app(s) to quit: \(asked.joined(separator: ", "))."))
        }
    }

    /// Apps the system — and Mari — need to keep running. Everything else in the Dock is asked to quit.
    private static let essentialBundleIDs: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.controlcenter",
        "com.apple.SystemUIServer", "com.apple.notificationcenterui",
        "com.apple.loginwindow", "com.apple.SecurityAgent",
        "com.apple.CoreServicesUIAgent", "com.apple.WindowManager",
        "com.apple.Spotlight", "com.apple.spotlight",
    ]

    private static func quitOtherApps() async -> [String] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let others = NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, !app.isTerminated else { return false }
            guard app.processIdentifier != ownPID else { return false }
            let bundleID = app.bundleIdentifier ?? ""
            return !essentialBundleIDs.contains(bundleID) && !bundleID.hasPrefix("com.apple.WindowManager")
        }
        var asked: [String] = []
        for app in others {
            let name = app.localizedName ?? app.bundleIdentifier ?? "an app"
            // terminate() is a polite quit request: an app with unsaved work still asks first.
            if app.terminate() { asked.append(name) }
        }
        // Give them a moment to actually exit before the model claims the memory.
        if !asked.isEmpty { try? await Task.sleep(nanoseconds: 900_000_000) }
        return asked
    }
}

/// Settings-style sheet: choose what to clear, run it, read what actually happened.
struct PrepareForModelSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @AppStorage("prepUnloadModel") private var unloadModel = true
    @AppStorage("prepStopAgent") private var stopAgent = true
    @AppStorage("prepCloseTerminals") private var closeTerminals = true
    @AppStorage("prepQuitOtherApps") private var quitOtherApps = false
    @State private var runner = ModelPrepRunner()

    private var options: ModelPrepOptions {
        ModelPrepOptions(unloadModel: unloadModel, stopAgent: stopAgent,
                         closeTerminals: closeTerminals, quitOtherApps: quitOtherApps)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Prepare for model")
                    .font(Theme.displayFont(size: 26))
                    .foregroundStyle(Theme.text)
                Text("Clears everything that competes with a model for memory and CPU. macOS itself — Finder, the Dock, system services — is left running, and Mari restarts what it needs the next time you use it.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 0) {
                option("Unload the local model",
                       "Releases the model currently in memory, including its GPU buffers.",
                       isOn: $unloadModel)
                Hairline().padding(.leading, 14)
                option("Stop the agent and MCP servers",
                       "Ends the supervised OpenCode server and disconnects MCP tool servers.",
                       isOn: $stopAgent)
                Hairline().padding(.leading, 14)
                option("Close terminal sessions",
                       "Ends every shell Mari opened and hides the terminal pane.",
                       isOn: $closeTerminals)
                Hairline().padding(.leading, 14)
                option("Ask other apps to quit",
                       "Quits apps you have open. Apps with unsaved work still ask before closing.",
                       isOn: $quitOtherApps)
            }
            .panelStyle()

            if runner.hasRun {
                VStack(alignment: .leading, spacing: 7) {
                    SectionHeader(title: "Done")
                    ForEach(runner.results) { result in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Theme.success)
                            Text(result.text)
                                .font(Theme.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelStyle()
            }

            HStack(spacing: 8) {
                Text("A loaded model frees the most memory, so unload it first if you are about to try a larger one.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if runner.isRunning {
                    ProgressView().controlSize(.small)
                }
                Button(runner.hasRun ? "Done" : "Cancel") { dismiss() }
                    .buttonStyle(.mari(.quiet, size: .small))
                    .keyboardShortcut(.cancelAction)
                Button(runner.isRunning ? "Preparing…" : "Prepare") {
                    Task { await runner.run(app: appState, options: options) }
                }
                .buttonStyle(.mari(size: .small))
                .disabled(runner.isRunning)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Theme.background)
        .foregroundStyle(Theme.text)
    }

    private func option(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.bodySmall.weight(.medium))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .tint(Theme.accentBright)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
