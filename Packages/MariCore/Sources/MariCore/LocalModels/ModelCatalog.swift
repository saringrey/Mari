import Foundation

/// A model offered by the Hugging Face catalog that Mari can download and run locally.
///
/// Identity and popularity come from the Hub list API; `sizeBytes` is filled in lazily
/// from the per-model detail API (`usedStorage`) so the user can judge memory fit before
/// committing to a multi-gigabyte download.
public struct CatalogModel: Sendable, Equatable, Identifiable, Codable {
    /// Full Hub repo id, e.g. `mlx-community/Qwen2.5-Coder-7B-Instruct-4bit`.
    public var id: String
    public var downloads: Int
    public var likes: Int
    public var tags: [String]
    public var pipelineTag: String?
    /// Total bytes on the Hub, once fetched. `nil` until the detail call returns.
    public var sizeBytes: Int64?

    public init(id: String, downloads: Int = 0, likes: Int = 0, tags: [String] = [],
                pipelineTag: String? = nil, sizeBytes: Int64? = nil) {
        self.id = id
        self.downloads = downloads
        self.likes = likes
        self.tags = tags
        self.pipelineTag = pipelineTag
        self.sizeBytes = sizeBytes
    }

    /// The repo name without its publisher, e.g. `Qwen2.5-Coder-7B-Instruct-4bit`.
    public var name: String {
        id.split(separator: "/").last.map(String.init) ?? id
    }

    public var publisher: String? {
        let parts = id.split(separator: "/")
        return parts.count > 1 ? String(parts[0]) : nil
    }

    public var parameterSize: String? { ModelNameParser.parameterSize(in: name) }
    public var quantization: String? { ModelNameParser.quantization(in: name) }

    public var sizeLabel: String {
        guard let sizeBytes, sizeBytes > 0 else { return "size unknown" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    /// True when the weights alone are larger than ~85% of physical memory.
    public func exceedsMemory(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        guard let sizeBytes, sizeBytes > 0 else { return false }
        return Double(sizeBytes) > Double(physicalMemory) * 0.85
    }

    /// Keywords that mark a model as abliterated / uncensored / Heretic. Matched against
    /// the repo name and its Hub tags, case-insensitively. "ablit" covers abliterated/abliteration.
    public static let uncensoredKeywords = ["ablit", "uncensored", "unfiltered", "heretic",
                                            "dolphin", "nsfw", "lewd", "erotic"]

    public var isUncensored: Bool {
        let haystack = (name + " " + tags.joined(separator: " ")).lowercased()
        return Self.uncensoredKeywords.contains { haystack.contains($0) }
    }

    /// Weight size guessed from the name (parameter count × quantization) until the Hub
    /// detail call reports the exact `usedStorage`. `nil` when the name carries no size.
    public var estimatedSizeBytes: Int64? {
        guard let params = ModelNameParser.parameterCount(in: name), params > 0 else { return nil }
        let perParam = ModelNameParser.bytesPerParameter(quantization: quantization)
        return Int64(params * perParam * 1_000_000_000)
    }

    /// How fast this model will run on the current Mac, or `nil` when its size is unknown.
    ///
    /// Takes the slower of two signals so a large model is never called "fast" just because
    /// the machine has plenty of memory: memory pressure (weights vs unified memory) and
    /// absolute weight size (a proxy for compute / bandwidth per token).
    public func runSpeed(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> RunSpeed? {
        // Some Hub repos report usedStorage = 0; treat a non-positive measurement as unknown
        // and fall back to the name-based estimate rather than reporting no speed at all.
        let measured = sizeBytes ?? 0
        let bytes = measured > 0 ? measured : (estimatedSizeBytes ?? 0)
        guard bytes > 0, physicalMemory > 0 else { return nil }
        let fraction = Double(bytes) / Double(physicalMemory)
        let memoryTier: RunSpeed
        if fraction > 0.85 { memoryTier = .impossible }
        else if fraction > 0.60 { memoryTier = .slow }
        else if fraction > 0.35 { memoryTier = .average }
        else if fraction > 0.12 { memoryTier = .fast }
        else { memoryTier = .realtime }
        let gigabytes = Double(bytes) / 1_000_000_000
        let sizeTier: RunSpeed
        if gigabytes > 24 { sizeTier = .slow }
        else if gigabytes > 10 { sizeTier = .average }
        else if gigabytes > 2.5 { sizeTier = .fast }
        else { sizeTier = .realtime }
        return max(memoryTier, sizeTier)
    }
}

/// A machine-aware estimate of how a local model will perform, ordered slowest-last.
public enum RunSpeed: String, Sendable, CaseIterable, Comparable, Codable {
    case realtime, fast, average, slow, impossible

    public var label: String {
        switch self {
        case .realtime: return "Realtime"
        case .fast: return "Fast"
        case .average: return "Average"
        case .slow: return "Slow"
        case .impossible: return "Won't fit"
        }
    }

    public var detail: String {
        switch self {
        case .realtime: return "Laser-fast on this Mac — replies arrive at near-realtime speed."
        case .fast: return "Runs quickly on this Mac."
        case .average: return "Runs at a moderate speed on this Mac."
        case .slow: return "Will run slowly on this Mac."
        case .impossible: return "Larger than this Mac's memory — it likely won't load."
        }
    }

    private var severity: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (lhs: RunSpeed, rhs: RunSpeed) -> Bool { lhs.severity < rhs.severity }
}

public enum CatalogError: Error, Sendable, Equatable {
    case network(String)
    case badResponse(Int)
    case decoding

    public var userMessage: String {
        switch self {
        case .network(let detail): return "Could not reach the model catalog. \(detail)"
        case .badResponse(let code): return "The model catalog returned an unexpected response (HTTP \(code))."
        case .decoding: return "The model catalog sent data Mari could not read."
        }
    }
}

/// Browses the `mlx-community` text-generation catalog on Hugging Face.
///
/// Read-only: it lists models and their sizes. Downloading is `ModelDownloader`'s job.
public struct ModelCatalog: Sendable {
    public static let host = "https://huggingface.co"

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: Request building (pure, unit-tested)

    /// The list endpoint. `filter=text-generation` keeps audio/image models out; the
    /// default sort is downloads so the most-used coding models lead.
    public static func requestURL(query: String = "", limit: Int = 60) -> URL {
        var components = URLComponents(string: "\(host)/api/models")!
        var items = [
            URLQueryItem(name: "author", value: "mlx-community"),
            URLQueryItem(name: "filter", value: "text-generation"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "limit", value: String(max(1, min(limit, 200)))),
        ]
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { items.append(URLQueryItem(name: "search", value: trimmed)) }
        components.queryItems = items
        return components.url!
    }

    public static func detailURL(repoID: String) -> URL {
        URL(string: "\(host)/api/models/\(repoID)")!
    }

    // MARK: Parsing (pure, unit-tested)

    private struct HubItem: Decodable {
        var id: String
        var downloads: Int?
        var likes: Int?
        var tags: [String]?
        var pipeline_tag: String?
    }

    public static func parse(_ data: Data) throws -> [CatalogModel] {
        let items: [HubItem]
        do { items = try JSONDecoder().decode([HubItem].self, from: data) }
        catch { throw CatalogError.decoding }
        return items.map {
            CatalogModel(id: $0.id, downloads: $0.downloads ?? 0, likes: $0.likes ?? 0,
                         tags: $0.tags ?? [], pipelineTag: $0.pipeline_tag)
        }
    }

    private struct HubDetail: Decodable { var usedStorage: Int64? }

    public static func parseSize(_ data: Data) -> Int64? {
        (try? JSONDecoder().decode(HubDetail.self, from: data))?.usedStorage
    }

    // MARK: Fetching

    public func fetch(query: String = "", limit: Int = 60) async throws -> [CatalogModel] {
        let (data, response) = try await get(Self.requestURL(query: query, limit: limit))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CatalogError.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try Self.parse(data)
    }

    /// Total bytes of a repo, from the detail endpoint. `nil` when unavailable.
    public func fetchSize(repoID: String) async throws -> Int64? {
        let (data, response) = try await get(Self.detailURL(repoID: repoID))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Self.parseSize(data)
    }

    // MARK: Uncensored catalog

    /// Search terms that surface abliterated / uncensored / Heretic models. Each is queried
    /// separately (the Hub `search` matches one substring) and the results are merged.
    public static let uncensoredSearchTerms = ["abliterated", "uncensored", "heretic", "dolphin"]

    /// Dedupes by repo id, keeps only uncensored models, sorts by downloads, and clamps to `limit`.
    public static func mergedUncensored(_ lists: [[CatalogModel]], limit: Int) -> [CatalogModel] {
        var seen = Set<String>()
        var merged: [CatalogModel] = []
        for model in lists.flatMap({ $0 }) where model.isUncensored {
            if seen.insert(model.id).inserted { merged.append(model) }
        }
        merged.sort { $0.downloads > $1.downloads }
        return Array(merged.prefix(max(1, limit)))
    }

    /// The curated catalog: only abliterated / uncensored / Heretic MLX models. With a search
    /// query it filters that query's results; otherwise it merges the keyword searches. Tolerates
    /// individual keyword failures, but throws when every request fails (e.g. offline).
    public func fetchUncensored(query: String = "", limit: Int = 80) async throws -> [CatalogModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let results = try await fetch(query: trimmed, limit: limit)
            return Array(results.filter(\.isUncensored).prefix(max(1, limit)))
        }
        let lists = await withTaskGroup(of: [CatalogModel]?.self) { group -> [[CatalogModel]] in
            for term in Self.uncensoredSearchTerms {
                group.addTask { try? await self.fetch(query: term, limit: limit) }
            }
            var succeeded: [[CatalogModel]] = []
            for await list in group { if let list { succeeded.append(list) } }
            return succeeded
        }
        guard !lists.isEmpty else { throw CatalogError.network("No catalog response received.") }
        return Self.mergedUncensored(lists, limit: limit)
    }

    private func get(_ url: URL) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do { return try await session.data(for: request) }
        catch { throw CatalogError.network(error.localizedDescription) }
    }
}