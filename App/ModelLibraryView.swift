import SwiftUI
import MariCore

/// Settings pane: a curated catalog of abliterated / uncensored / Heretic MLX models,
/// each badged with how fast it will run on this Mac. Finished downloads land in the cache
/// the scanner reads, so they appear under "On this Mac" and load through the local server.
struct ModelLibraryPane: View {
    @Environment(AppState.self) private var appState
    @FocusState private var searchFocused: Bool

    private var store: ModelLibraryStore { appState.library }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Model Catalog")
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                Text("Abliterated, uncensored, and Heretic models, ready to run entirely on this Mac with MLX. The colored badge shows how fast each one will run on your hardware. Nothing is sent to Venice.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 540, alignment: .leading)
            }

            hfStrip
            scopePicker
            searchBar
            speedLegend

            if let error = store.catalogError { NoticeRow(text: error) }
            if case .failed(let message) = store.phase { NoticeRow(text: message) }

            if store.isLoadingCatalog && store.catalog.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading the catalog…").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                .padding(Theme.panelInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelStyle()
            } else if store.catalog.isEmpty {
                emptyState
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(store.catalog.enumerated()), id: \.element.id) { index, model in
                        CatalogRow(model: model)
                        if index < store.catalog.count - 1 { Hairline().padding(.leading, 16) }
                    }
                }
                .panelStyle()
            }
        }
        .task {
            store.refreshInstalled()
            if store.catalog.isEmpty { await store.refreshCatalog() }
        }
    }

    private var hfStrip: some View {
        HStack(spacing: 6) {
            StatusDot(color: store.hfInstalled ? Theme.success : Theme.warning)
            Text(store.hfInstalled ? "Hugging Face CLI ready" : "Hugging Face CLI not installed")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
            if !store.hfInstalled {
                Text("· install with: brew install hf")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Theme.glassFill, in: Theme.pill)
        .overlay(Theme.pill.strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private var scopePicker: some View {
        Picker("Catalog", selection: Binding(get: { store.scope }, set: { store.setScope($0) })) {
            ForEach(ModelLibraryStore.CatalogScope.allCases) { scope in
                Text(scope.rawValue).tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 260)
        .accessibilityLabel("Catalog scope")
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            TextField("Search models…", text: Bindable(store).search)
                .textFieldStyle(.plain)
                .font(Theme.bodySmall)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .focused($searchFocused)
                .fieldStyle(focused: searchFocused)
                .onSubmit { Task { await store.refreshCatalog() } }
                .accessibilityLabel("Search the model catalog")
            PillButton(title: store.isLoadingCatalog ? "Loading…" : "Refresh", kind: .quiet) {
                Task { await store.refreshCatalog() }
            }
            .disabled(store.isLoadingCatalog)
        }
        .frame(maxWidth: 540)
    }

    private var speedLegend: some View {
        HStack(spacing: 14) {
            ForEach(RunSpeed.allCases, id: \.self) { speed in
                HStack(spacing: 5) {
                    Circle().fill(speedColor(speed)).frame(width: 7, height: 7)
                    Text(speed.label)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                }
                .help(speed.detail)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Run speed legend: realtime, fast, average, slow, won't fit")
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No models to show")
                .font(Theme.bodySmall.weight(.semibold))
                .foregroundStyle(Theme.text)
            Text("Refresh to load the catalog, or clear the search. Models download into the Hugging Face cache and then appear under On this Mac.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.panelInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelStyle()
    }
}

/// Maps a run-speed tier to its badge color, fastest brightest: bright accent realtime,
/// green fast, muted accent average, amber slow, red won't fit.
@MainActor func speedColor(_ speed: RunSpeed) -> Color {
    switch speed {
    case .realtime: return Theme.accentBright
    case .fast: return Theme.success
    case .average: return Theme.accent
    case .slow: return Theme.warning
    case .impossible: return Theme.danger
    }
}

/// One catalog entry with a speed badge and the action that fits its state.
private struct CatalogRow: View {
    @Environment(AppState.self) private var appState
    let model: CatalogModel

    private var store: ModelLibraryStore { appState.library }
    private var isActive: Bool { store.activeRepoID == model.id }
    private var speed: RunSpeed? { model.runSpeed() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.name)
                        .font(Theme.bodySmall.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.id)
                    HStack(spacing: 8) {
                        speedBadge
                        tags
                        Text(meta)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                action
            }
            if isActive, case .downloading(let progress) = store.phase {
                downloadProgress(progress)
            }
            if speed == .impossible {
                HStack(spacing: 7) {
                    Image(systemName: "memorychip").font(.caption2)
                    Text(RunSpeed.impossible.detail)
                        .font(Theme.caption)
                }
                .foregroundStyle(Theme.danger)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(store.isInstalled(model) ? Theme.success.opacity(0.05) : .clear)
        .task { await store.loadSize(for: model) }
    }

    @ViewBuilder
    private var speedBadge: some View {
        if let speed {
            HStack(spacing: 5) {
                Circle().fill(speedColor(speed)).frame(width: 7, height: 7)
                Text(speed.label)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(speedColor(speed))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(speedColor(speed).opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .help(speed.detail)
            .accessibilityLabel("Run speed: \(speed.label). \(speed.detail)")
        } else {
            Text("sizing…")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private var tags: some View {
        HStack(spacing: 5) {
            tag("MLX", emphasized: true)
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

    private var meta: String {
        var parts = ["\(model.downloads.formatted(.number.notation(.compactName))) downloads"]
        if model.sizeBytes != nil { parts.append(model.sizeLabel) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var action: some View {
        if isActive, store.isDownloading {
            PillButton(title: "Cancel", kind: .quiet) { store.cancelDownload() }
        } else if store.isInstalled(model) {
            HStack(spacing: 6) {
                StatusDot(color: Theme.success)
                Text("Installed").font(Theme.caption).foregroundStyle(Theme.success)
                if let local = store.localModel(for: model) {
                    PillButton(title: "Load", kind: .quiet) {
                        appState.workspaceMode = .chat
                        appState.selectLocalModel(local)
                    }
                }
                PillButton(title: "Remove", kind: .quiet) { Task { await store.delete(model) } }
                    .disabled(store.isDownloading)
            }
        } else {
            PillButton(title: "Download", kind: .quiet) { store.download(model) }
                .disabled(store.isDownloading || !store.hfInstalled)
        }
    }

    private func downloadProgress(_ progress: DownloadProgress?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fraction = progress?.fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(Theme.accentBright)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(Theme.accentBright)
            }
            Text(progressLabel(progress))
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .monospacedDigit()
        }
    }

    private func progressLabel(_ progress: DownloadProgress?) -> String {
        guard let progress else { return "Starting download…" }
        if let fraction = progress.fraction {
            return "Downloading… \(Int((fraction * 100).rounded()))% · \(progress.completedFiles)/\(progress.totalFiles) files"
        }
        return "Downloading… \(progress.completedFiles)/\(progress.totalFiles) files"
    }
}