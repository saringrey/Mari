import SwiftUI
import AppKit
import MariCore

/// Small capsule buttons shared by the model screens.
struct PillButton: View {
    enum Kind { case primary, quiet }
    let title: String
    var kind: Kind = .primary
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.mari(kind == .primary ? .primary : .secondary, size: .small))
    }
}

/// Format, quantization and size facts about a model, as quiet tags.
struct ModelTags: View {
    let model: LocalModel

    var body: some View {
        HStack(spacing: 5) {
            tag(model.formatLabel, emphasized: true)
            if let quantization = model.quantization { tag(quantization) }
            if let size = model.parameterSize { tag(size) }
        }
    }

    private func tag(_ text: String, emphasized: Bool = false) -> some View {
        Text(text)
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(emphasized ? Theme.ornament : Theme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(emphasized ? Theme.ornament.opacity(0.12) : Theme.glassFill,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Counts up while a model loads, so a long load does not look stuck.
struct LoadingLabel: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(since)))
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Loading… \(seconds)s")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
            }
        }
    }
}

/// One discovered model with the action that fits its state.
struct LocalModelRow: View {
    @Environment(AppState.self) private var appState
    let model: LocalModel

    private var store: LocalModelStore { appState.local }

    var body: some View {
        let state = store.state(for: model)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.name)
                        .font(Theme.bodySmall.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.path ?? model.name)
                    HStack(spacing: 8) {
                        ModelTags(model: model)
                        Text("\(model.sizeLabel), in \(model.location)")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                actions(for: state)
            }
            if !store.runtimeInstalled(model.runtime) {
                note(icon: "shippingbox",
                     text: "Needs \(model.runtime.displayName), which is not installed. Install it with: \(model.runtime.installHint)",
                     color: Theme.warning)
            } else if case .failed(let message) = state {
                note(icon: "exclamationmark.triangle", text: message, color: Theme.warning)
            } else if state == .idle, model.exceedsMemory() {
                note(icon: "memorychip",
                     text: "Larger than this Mac's \(memoryLabel) of memory. It may load slowly or not at all.",
                     color: Theme.textSecondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(isReady(state) ? Theme.success.opacity(0.05) : .clear)
    }

    @ViewBuilder
    private func actions(for state: LocalModelStore.LoadState) -> some View {
        switch state {
        case .idle:
            // Quiet on purpose: a column of filled buttons would outshout the list itself.
            PillButton(title: "Load", kind: .quiet) { appState.selectLocalModel(model) }
                .disabled(!store.runtimeInstalled(model.runtime))
        case .loading(let since):
            LoadingLabel(since: since)
            PillButton(title: "Cancel", kind: .quiet) { Task { await store.unload() } }
                .disabled(appState.harness.hasActiveWork)
        case .ready:
            HStack(spacing: 6) {
                StatusDot(color: Theme.success)
                Text(appState.selectedLocalModelID == model.id ? "Loaded and selected" : "Loaded")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.success)
            }
            if appState.selectedLocalModelID != model.id {
                PillButton(title: "Use model") { appState.selectLocalModel(model) }
            }
            PillButton(title: "Unload", kind: .quiet) { Task { await store.unload() } }
                .disabled(appState.harness.hasActiveWork)
        case .failed:
            PillButton(title: "Try again") { appState.selectLocalModel(model) }
        }
    }

    private func note(icon: String, text: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon).font(.caption2)
            Text(text)
                .font(Theme.caption)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(color)
    }

    private func isReady(_ state: LocalModelStore.LoadState) -> Bool {
        if case .ready = state { return true }
        return false
    }

    private var memoryLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory)
    }
}

/// Settings pane: every model found on this Mac, where Mari looks, and how models are loaded.
struct LocalModelsPane: View {
    @Environment(AppState.self) private var appState
    @State private var showPrepare = false

    private var store: LocalModelStore { appState.local }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Models on this Mac")
                        .font(Theme.display)
                        .foregroundStyle(Theme.text)
                    Text(summary)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                PillButton(title: "Prepare for model", kind: .quiet) { showPrepare = true }
                    .help("Clear memory and the CPU before a large model loads")
                PillButton(title: store.isScanning ? "Looking…" : "Look again", kind: .quiet) {
                    Task { await store.scan() }
                }
                .disabled(store.isScanning)
            }

            runtimeStrip

            if store.models.isEmpty {
                emptyState
            } else {
                let models = orderedModels
                VStack(spacing: 0) {
                    ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                        LocalModelRow(model: model)
                        if index < models.count - 1 {
                            Hairline().padding(.leading, 16)
                        }
                    }
                }
                .panelStyle()
            }

            Hairline().padding(.vertical, 6)
            foldersSection
            Hairline().padding(.vertical, 6)

            SectionHeader(title: "When a model loads")
            Text("These apply the next time you load a model. Unload and load again to change a running one.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
            LoadOptionsEditor()
                .frame(maxWidth: 460, alignment: .leading)
        }
        .task {
            if !store.hasScanned { await store.scan() }
            await store.refreshState()
        }
        .sheet(isPresented: $showPrepare) {
            PrepareForModelSheet().environment(appState)
        }
    }

    /// The loading or loaded model first, so its state is visible without scrolling.
    private var orderedModels: [LocalModel] {
        guard let active = store.activeModel else { return store.models }
        return [active] + store.models.filter { $0.id != active.id }
    }

    private var summary: String {
        if store.isScanning && !store.hasScanned { return "Looking for models…" }
        switch store.models.count {
        case 0: return "None found yet."
        case 1: return "1 model found. It runs entirely on this Mac, with nothing sent to Venice."
        default: return "\(store.models.count) models found. They run entirely on this Mac, with nothing sent to Venice."
        }
    }

    private var runtimeStrip: some View {
        HStack(spacing: 8) {
            ForEach(LocalModel.Runtime.allCases, id: \.self) { runtime in
                let path = store.runtimes[runtime]
                HStack(spacing: 6) {
                    StatusDot(color: path == nil ? Theme.textTertiary : Theme.success)
                    Text(runtime.displayName)
                        .font(Theme.caption)
                        .foregroundStyle(path == nil ? Theme.textTertiary : Theme.textSecondary)
                    Text(path == nil ? "not installed" : "ready")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.glassFill, in: Theme.pill)
                .overlay(Theme.pill.strokeBorder(Theme.hairline, lineWidth: 1))
                .help(path ?? "Install with: \(runtime.installHint)")
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No models on this Mac yet")
                .font(Theme.bodySmall.weight(.semibold))
                .foregroundStyle(Theme.text)
            Text("Add the folder where you keep GGUF or MLX models, or pull one with Ollama (ollama pull llama3.2) and look again.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            PillButton(title: "Add folder…") { store.addFolder() }
        }
        .padding(Theme.panelInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelStyle()
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Where Mari looks")
            Text("Ollama, the Hugging Face cache, LM Studio and ~/Models are checked every time Mari opens. Add any other folder that holds your models.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(store.folders, id: \.self) { folder in
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.caption)
                        .foregroundStyle(Theme.accentBright)
                    Text((folder as NSString).abbreviatingWithTildeInPath)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        store.removeFolder(folder)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Stop looking in this folder. The files stay where they are.")
                    .accessibilityLabel("Remove \((folder as NSString).lastPathComponent)")
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
                .background(Theme.glassFill, in: Theme.rowShape)
            }
            PillButton(title: "Add folder…", kind: store.models.isEmpty ? .primary : .quiet) { store.addFolder() }
        }
    }
}

/// Shown once after launch when models are found that the user has not been told about.
struct LocalModelsNotice: View {
    @Environment(AppState.self) private var appState

    private var store: LocalModelStore { appState.local }

    var body: some View {
        let fresh = store.unannounced
        HStack(spacing: 14) {
            Image(systemName: "internaldrive")
                .font(.system(size: 15))
                .foregroundStyle(Theme.ornament)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title(fresh.count))
                    .font(Theme.bodySmall.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Text(names(fresh))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            MenuButton(minWidth: 240) {
                fresh.map { model in
                    .item(model.name, detail: "\(model.formatLabel), \(model.sizeLabel)",
                          disabled: !store.runtimeInstalled(model.runtime)) {
                        appState.workspaceMode = .chat
                        appState.selectLocalModel(model)
                    }
                } + [.separator, .item("See all models…") {
                    store.acknowledgeAll()
                    appState.openModels(.local)
                }]
            } label: {
                Text("Load one")
                    .font(Theme.caption.weight(.semibold))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.accent, in: Theme.pill)
            }
            .fixedSize()
            PillButton(title: "Not now", kind: .quiet) { store.acknowledgeAll() }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .panelStyle(raised: true)
        .readingColumn()
        .padding(.horizontal, Theme.contentInset)
        .padding(.top, 8)
    }

    private func title(_ count: Int) -> String {
        let isFirstTime = store.acknowledgedIDs.isEmpty
        let noun = count == 1 ? "model" : "models"
        return isFirstTime ? "Found \(count) \(noun) on this Mac" : "Found \(count) new \(noun) on this Mac"
    }

    /// "1 GGUF and 7 MLX, ready to run offline" — long file names would not fit here.
    private func names(_ models: [LocalModel]) -> String {
        let counts = LocalModel.Runtime.allCases.compactMap { runtime -> String? in
            let matching = models.filter { $0.runtime == runtime }
            guard let label = matching.first?.formatLabel else { return nil }
            return "\(matching.count) \(label)"
        }
        return "\(counts.formatted(.list(type: .and))), ready to run offline"
    }
}
