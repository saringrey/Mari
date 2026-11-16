import Foundation

/// Finds models already downloaded on this Mac. Read-only: it lists files and reads
/// small JSON manifests, never moves, downloads or deletes anything.
///
/// Places searched:
/// - Ollama's store (`~/.ollama/models`, or `OLLAMA_MODELS`)
/// - the Hugging Face cache (`~/.cache/huggingface/hub`, or `HF_HUB_CACHE` / `HF_HOME`)
/// - LM Studio's model folders
/// - `~/Models`, llama.cpp's download cache, and any folders the user added
public struct LocalModelScanner: Sendable {
    public var home: URL
    public var environment: [String: String]
    public var extraFolders: [URL]
    /// How deep a plain folder is searched for model files.
    public var maxDepth: Int

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                extraFolders: [URL] = [],
                maxDepth: Int = 4) {
        self.home = home
        self.environment = environment
        self.extraFolders = extraFolders
        self.maxDepth = maxDepth
    }

    public func scan() -> [LocalModel] {
        var found: [LocalModel] = []
        found += scanOllama()
        found += scanHuggingFace()
        for folder in lmStudioFolders { found += scanFolder(folder, source: .lmStudio, location: "LM Studio") }
        for folder in defaultFolders + extraFolders {
            found += scanFolder(folder, source: .folder, location: abbreviate(folder))
        }

        var seen = Set<String>()
        let unique = found.filter { seen.insert($0.id).inserted }
        return unique.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Locations

    var ollamaModelsDirectory: URL {
        if let custom = environment["OLLAMA_MODELS"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        return home.appendingPathComponent(".ollama/models")
    }

    var huggingFaceHub: URL {
        if let hub = environment["HF_HUB_CACHE"], !hub.isEmpty { return URL(fileURLWithPath: hub) }
        if let hfHome = environment["HF_HOME"], !hfHome.isEmpty {
            return URL(fileURLWithPath: hfHome).appendingPathComponent("hub")
        }
        return home.appendingPathComponent(".cache/huggingface/hub")
    }

    var lmStudioFolders: [URL] {
        [home.appendingPathComponent(".lmstudio/models"),
         home.appendingPathComponent(".cache/lm-studio/models")]
    }

    var defaultFolders: [URL] {
        [home.appendingPathComponent("Models"),
         home.appendingPathComponent("models"),   // same folder on case-insensitive disks; deduplicated by id
         home.appendingPathComponent(".cache/llama.cpp"),
         home.appendingPathComponent("Library/Caches/llama.cpp")]
    }

    // MARK: Ollama

    /// Ollama keeps one small JSON manifest per `name:tag` under
    /// `manifests/<registry>/<namespace>/<model>/<tag>`; the weights are shared blobs.
    func scanOllama() -> [LocalModel] {
        let manifests = ollamaModelsDirectory.appendingPathComponent("manifests")
        var models: [LocalModel] = []
        for registry in children(of: manifests) where isDirectory(registry) {
            for namespace in children(of: registry) where isDirectory(namespace) {
                for model in children(of: namespace) where isDirectory(model) {
                    for tag in children(of: model) where !isDirectory(tag) {
                        guard let size = ollamaManifestSize(tag) else { continue }
                        var name = "\(model.lastPathComponent):\(tag.lastPathComponent)"
                        if namespace.lastPathComponent != "library" { name = "\(namespace.lastPathComponent)/\(name)" }
                        if registry.lastPathComponent != "registry.ollama.ai" { name = "\(registry.lastPathComponent)/\(name)" }
                        models.append(LocalModel(
                            id: "ollama:\(name)", name: name,
                            publisher: namespace.lastPathComponent == "library" ? nil : namespace.lastPathComponent,
                            runtime: .ollama, source: .ollama, ollamaName: name, sizeBytes: size,
                            quantization: ModelNameParser.quantization(in: name),
                            parameterSize: ModelNameParser.parameterSize(in: name),
                            location: "Ollama"))
                    }
                }
            }
        }
        return models
    }

    /// Sum of layer sizes; `nil` when the file is not a manifest with a model layer.
    private func ollamaManifestSize(_ url: URL) -> Int64? {
        struct Manifest: Decodable {
            struct Layer: Decodable { var mediaType: String?; var size: Int64? }
            var layers: [Layer]?
        }
        guard let data = try? Data(contentsOf: url), data.count < 1_000_000,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              let layers = manifest.layers,
              layers.contains(where: { ($0.mediaType ?? "").contains("model") }) else { return nil }
        return layers.reduce(0) { $0 + ($1.size ?? 0) }
    }

    // MARK: Hugging Face cache

    /// The cache stores each repo as `models--<org>--<name>/snapshots/<revision>/…`,
    /// where the files are symlinks into a shared `blobs` folder.
    func scanHuggingFace() -> [LocalModel] {
        var models: [LocalModel] = []
        for repo in children(of: huggingFaceHub) where repo.lastPathComponent.hasPrefix("models--") {
            let parts = repo.lastPathComponent.dropFirst("models--".count).components(separatedBy: "--")
            let publisher = parts.count > 1 ? parts[0] : nil
            let repoName = parts.count > 1 ? parts.dropFirst().joined(separator: "--") : (parts.first ?? "")
            let snapshots = children(of: repo.appendingPathComponent("snapshots"))
                .filter(isDirectory)
                .sorted { modified($0) > modified($1) }
            for snapshot in snapshots {
                let hits = modelsInDirectory(snapshot, fallbackName: repoName, publisher: publisher,
                                             source: .huggingFace, location: "Hugging Face cache")
                if !hits.isEmpty {
                    models += hits
                    break   // newest snapshot that actually holds weights
                }
            }
        }
        return models
    }

    // MARK: Plain folders

    func scanFolder(_ root: URL, source: LocalModel.Source, location: String) -> [LocalModel] {
        guard isDirectory(root) else { return [] }
        var models: [LocalModel] = []
        var queue: [(URL, Int)] = [(root, 0)]
        while !queue.isEmpty {
            let (directory, depth) = queue.removeFirst()
            let hits = modelsInDirectory(directory, fallbackName: directory.lastPathComponent,
                                         publisher: nil, source: source, location: location)
            models += hits
            // An MLX model is the folder itself; its contents are not more models.
            if hits.contains(where: { $0.runtime == .mlx }) { continue }
            guard depth < maxDepth else { continue }
            for child in children(of: directory) where isDirectory(child) && !child.lastPathComponent.hasPrefix(".") {
                queue.append((child, depth + 1))
            }
        }
        return models
    }

    /// Models stored directly in `directory`: every GGUF file, or the directory itself when it is MLX-shaped.
    func modelsInDirectory(_ directory: URL, fallbackName: String, publisher: String?,
                           source: LocalModel.Source, location: String) -> [LocalModel] {
        let files = children(of: directory).filter { !isDirectory($0) }
        let names = Set(files.map(\.lastPathComponent))
        var models: [LocalModel] = []

        let ggufs = files.filter { $0.pathExtension.lowercased() == "gguf" }
        let projector = ggufs.first { $0.lastPathComponent.lowercased().hasPrefix("mmproj") }
        for file in ggufs where !file.lastPathComponent.lowercased().hasPrefix("mmproj") {
            let stem = file.deletingPathExtension().lastPathComponent
            var size = fileSize(file)
            var displayName = stem
            if let split = splitPart(stem) {
                guard split.index == 1 else { continue }   // llama.cpp loads the rest from part 1
                displayName = split.base
                size = ggufs.filter { splitPart($0.deletingPathExtension().lastPathComponent)?.base == split.base }
                    .reduce(0) { $0 + fileSize($1) }
            }
            let path = canonicalPath(file)
            models.append(LocalModel(
                id: "llamaCpp:\(path)", name: displayName, publisher: publisher,
                runtime: .llamaCpp, source: source, path: file.path, sizeBytes: size,
                quantization: ModelNameParser.quantization(in: stem),
                parameterSize: ModelNameParser.parameterSize(in: stem),
                projectorPath: projector?.path, location: location))
        }

        let hasWeights = files.contains { $0.pathExtension.lowercased() == "safetensors" }
        let hasTokenizer = !names.isDisjoint(with: ["tokenizer.json", "tokenizer.model", "tokenizer_config.json"])
        if names.contains("config.json"), hasWeights, hasTokenizer {
            let size = files.filter { $0.pathExtension.lowercased() == "safetensors" }.reduce(0) { $0 + fileSize($1) }
            let path = canonicalPath(directory)
            models.append(LocalModel(
                id: "mlx:\(path)", name: fallbackName, publisher: publisher,
                runtime: .mlx, source: source, path: directory.path, sizeBytes: size,
                quantization: mlxQuantization(directory.appendingPathComponent("config.json"))
                    ?? ModelNameParser.quantization(in: fallbackName),
                parameterSize: ModelNameParser.parameterSize(in: fallbackName),
                location: location))
        }
        return models
    }

    /// `name-00001-of-00003` → (base: "name", index: 1).
    private func splitPart(_ stem: String) -> (base: String, index: Int)? {
        guard let regex = try? NSRegularExpression(pattern: #"^(.*)-(\d{5})-of-(\d{5})$"#) else { return nil }
        let range = NSRange(stem.startIndex..., in: stem)
        guard let match = regex.firstMatch(in: stem, range: range),
              let base = Range(match.range(at: 1), in: stem),
              let index = Range(match.range(at: 2), in: stem),
              let number = Int(stem[index]) else { return nil }
        return (String(stem[base]), number)
    }

    /// MLX conversions record their bit width in config.json: `"quantization": {"bits": 4}`.
    private func mlxQuantization(_ config: URL) -> String? {
        struct Config: Decodable {
            struct Quantization: Decodable { var bits: Double? }
            var quantization: Quantization?
        }
        guard let data = try? Data(contentsOf: config), data.count < 5_000_000,
              let bits = (try? JSONDecoder().decode(Config.self, from: data))?.quantization?.bits else { return nil }
        return bits == bits.rounded() ? "\(Int(bits))-bit" : "\(bits)-bit"
    }

    // MARK: File helpers

    private func children(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    /// Follows symlinks, so a Hugging Face snapshot entry counts as the file it points to.
    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private func fileSize(_ url: URL) -> Int64 {
        let resolved = url.resolvingSymlinksInPath()
        let size = (try? FileManager.default.attributesOfItem(atPath: resolved.path)[.size] as? NSNumber)?.int64Value
        return size ?? 0
    }

    private func modified(_ url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
    }

    /// One spelling per file, so the same model reached through two folders is listed once.
    private func canonicalPath(_ url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath()
        return (try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? resolved.path
    }

    private func abbreviate(_ url: URL) -> String {
        let path = url.path
        let homePath = home.path
        return path.hasPrefix(homePath) ? "~" + path.dropFirst(homePath.count) : path
    }
}

/// Finds the programs that run local models.
public struct LocalRuntimeLocator: Sendable {
    public var searchDirectories: [String]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        var directories = ["/opt/homebrew/bin", "/usr/local/bin",
                           home.appendingPathComponent(".local/bin").path,
                           home.appendingPathComponent("bin").path,
                           "/Applications/Ollama.app/Contents/Resources",
                           "/usr/bin"]
        for entry in (environment["PATH"] ?? "").split(separator: ":").map(String.init) where !directories.contains(entry) {
            directories.append(entry)
        }
        searchDirectories = directories
    }

    public init(searchDirectories: [String]) {
        self.searchDirectories = searchDirectories
    }

    public func path(for runtime: LocalModel.Runtime) -> String? {
        for directory in searchDirectories {
            let candidate = (directory as NSString).appendingPathComponent(runtime.executableName)
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    public func locateAll() -> [LocalModel.Runtime: String] {
        var result: [LocalModel.Runtime: String] = [:]
        for runtime in LocalModel.Runtime.allCases {
            if let path = path(for: runtime) { result[runtime] = path }
        }
        return result
    }
}
