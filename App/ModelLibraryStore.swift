import SwiftUI
import MariCore

/// The model download library: browse the Hugging Face catalog, download into the cache
/// the scanner already reads, and hand finished models to the existing local loader.
@MainActor
@Observable
final class ModelLibraryStore {
    enum Phase: Equatable {
        case idle
        case downloading(DownloadProgress?)
        case finished
        case failed(String)
    }

    /// What the catalog lists: the curated uncensored feed (default) or every MLX model.
    enum CatalogScope: String, CaseIterable, Identifiable {
        case uncensored = "Uncensored"
        case all = "All MLX"
        var id: String { rawValue }
    }

    var catalog: [CatalogModel] = []
    var isLoadingCatalog = false
    var catalogError: String?
    var search = ""
    var scope: CatalogScope = .uncensored
    var phase: Phase = .idle
    var activeRepoID: String?
    var hfPath: String?
    /// Repo ids already on this Mac, so the catalog can mark them installed.
    var installedRepoIDs: Set<String> = []

    weak var local: LocalModelStore?

    private let downloader = ModelDownloader()
    private let catalogClient = ModelCatalog()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var sizeCache: [String: Int64] = [:]

    var isDownloading: Bool {
        if case .downloading = phase { return true }
        return false
    }

    var hfInstalled: Bool { hfPath != nil }

    init() {
        hfPath = ModelDownloader.locateHF()
    }

    // MARK: Catalog

    func refreshCatalog() async {
        guard !isLoadingCatalog else { return }
        isLoadingCatalog = true
        catalogError = nil
        defer { isLoadingCatalog = false }
        do {
            var fetched: [CatalogModel]
            switch scope {
            case .uncensored: fetched = try await catalogClient.fetchUncensored(query: search, limit: 80)
            case .all: fetched = try await catalogClient.fetch(query: search, limit: 80)
            }
            for index in fetched.indices { fetched[index].sizeBytes = sizeCache[fetched[index].id] }
            catalog = fetched
        } catch {
            catalogError = (error as? CatalogError)?.userMessage ?? error.localizedDescription
        }
    }

    /// Switches the catalog feed and reloads it.
    func setScope(_ newScope: CatalogScope) {
        guard newScope != scope else { return }
        scope = newScope
        catalog = []
        Task { await refreshCatalog() }
    }

    /// Sizes come from a per-model detail call, fetched once and cached. A reported size of 0
    /// means "unknown", so it is not cached and the name-based estimate stays in effect.
    func loadSize(for model: CatalogModel) async {
        guard sizeCache[model.id] == nil else { return }
        guard let size = try? await catalogClient.fetchSize(repoID: model.id), size > 0 else { return }
        sizeCache[model.id] = size
        if let index = catalog.firstIndex(where: { $0.id == model.id }) { catalog[index].sizeBytes = size }
    }

    // MARK: Installed matching

    func refreshInstalled() {
        guard let local else { return }
        installedRepoIDs = Set(local.models.filter { $0.source == .huggingFace }.compactMap { model in
            model.publisher.map { "\($0)/\(model.name)" }
        })
    }

    func isInstalled(_ model: CatalogModel) -> Bool { installedRepoIDs.contains(model.id) }

    /// The discovered local model behind a catalog entry, for loading it.
    func localModel(for model: CatalogModel) -> LocalModel? {
        local?.models.first { $0.source == .huggingFace && "\($0.publisher ?? "")/\($0.name)" == model.id }
    }

    // MARK: Download

    func download(_ model: CatalogModel) {
        guard !isDownloading else { return }
        guard let hfPath else {
            phase = .failed(ModelDownloadError.runtimeMissing.userMessage)
            return
        }
        activeRepoID = model.id
        phase = .downloading(nil)
        startPolling()
        Task { [weak self] in
            guard let self else { return }
            let result: Result<Void, Error>
            do {
                try await self.downloader.download(repoID: model.id, executable: hfPath)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            self.stopPolling()
            guard self.activeRepoID == model.id else { return }
            self.activeRepoID = nil
            switch result {
            case .success:
                self.phase = .finished
                await self.local?.scan()
                self.refreshInstalled()
            case .failure(let error):
                if let failure = error as? ModelDownloadError, failure == .cancelled {
                    self.phase = .idle
                } else {
                    self.phase = .failed((error as? ModelDownloadError)?.userMessage ?? error.localizedDescription)
                }
            }
        }
    }

    func cancelDownload() {
        Task { await downloader.cancel() }
    }

    func delete(_ model: CatalogModel) async {
        guard let hfPath else {
            phase = .failed(ModelDownloadError.runtimeMissing.userMessage)
            return
        }
        do {
            try await downloader.delete(repoID: model.id, executable: hfPath)
            await local?.scan()
            refreshInstalled()
        } catch {
            phase = .failed((error as? ModelDownloadError)?.userMessage ?? error.localizedDescription)
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeRepoID != nil else { return }
                let progress = await self.downloader.progress
                if case .downloading = self.phase { self.phase = .downloading(progress) }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    nonisolated func emergencyStop() {
        downloader.emergencyStop()
    }
}