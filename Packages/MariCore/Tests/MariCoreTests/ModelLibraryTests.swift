import XCTest
@testable import MariCore

final class ModelLibraryTests: XCTestCase {

    // MARK: CatalogModel

    func testCatalogModelIdentity() {
        let model = CatalogModel(id: "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit", downloads: 10, likes: 2)
        XCTAssertEqual(model.name, "Qwen2.5-Coder-7B-Instruct-4bit")
        XCTAssertEqual(model.publisher, "mlx-community")
        XCTAssertEqual(model.parameterSize, "7B")
        XCTAssertEqual(model.quantization, "4-bit")
        XCTAssertEqual(model.sizeLabel, "size unknown")
    }

    func testCatalogModelSizeAndMemory() {
        var model = CatalogModel(id: "mlx-community/Big-70B-4bit")
        XCTAssertFalse(model.exceedsMemory(physicalMemory: 16_000_000_000))
        model.sizeBytes = 40_000_000_000
        XCTAssertTrue(model.exceedsMemory(physicalMemory: 16_000_000_000))
        XCTAssertFalse(model.exceedsMemory(physicalMemory: 64_000_000_000))
    }

    // MARK: Request building

    func testRequestURL() {
        let url = ModelCatalog.requestURL(limit: 60)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        XCTAssertEqual(url.host, "huggingface.co")
        XCTAssertEqual(url.path, "/api/models")
        XCTAssertEqual(value("author"), "mlx-community")
        XCTAssertEqual(value("filter"), "text-generation")
        XCTAssertEqual(value("sort"), "downloads")
        XCTAssertEqual(value("limit"), "60")
        XCTAssertNil(value("search"))
    }

    func testRequestURLWithSearch() {
        let url = ModelCatalog.requestURL(query: "  qwen  ", limit: 500)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "search" }?.value, "qwen")
        XCTAssertEqual(query.first { $0.name == "limit" }?.value, "200")   // clamped
    }

    // MARK: Parsing

    func testParseCatalog() throws {
        let json = """
        [{"id":"mlx-community/Qwen2.5-Coder-7B-Instruct-4bit","downloads":263511,"likes":33,
          "pipeline_tag":"text-generation","tags":["mlx","safetensors","4bit"]},
         {"id":"mlx-community/Mistral-7B-Instruct-v0.3-4bit","downloads":100,"likes":5}]
        """
        let models = try ModelCatalog.parse(Data(json.utf8))
        XCTAssertEqual(models.count, 2)
        XCTAssertEqual(models[0].id, "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit")
        XCTAssertEqual(models[0].downloads, 263511)
        XCTAssertEqual(models[0].likes, 33)
        XCTAssertEqual(models[0].pipelineTag, "text-generation")
        XCTAssertEqual(models[1].likes, 5)
        XCTAssertEqual(models[1].tags, [])
    }

    func testParseCatalogRejectsGarbage() {
        XCTAssertThrowsError(try ModelCatalog.parse(Data("not json".utf8)))
    }

    func testParseSize() {
        XCTAssertEqual(ModelCatalog.parseSize(Data(#"{"usedStorage":4284346255}"#.utf8)), 4_284_346_255)
        XCTAssertNil(ModelCatalog.parseSize(Data(#"{"id":"x"}"#.utf8)))
    }

    // MARK: Download progress (real hf output)

    func testParseProgressTakesNewestUpdate() {
        // Carriage-return-separated tqdm updates captured from `hf download`.
        let sample = "Fetching 10 files:   0%|          | 0/10 [00:00<?, ?it/s]\r"
            + "Fetching 10 files:  50%|█████     | 5/10 [00:01<00:01,  4.00it/s]\r"
            + "Fetching 10 files: 100%|██████████| 10/10 [00:02<00:00,  3.88it/s]"
        let progress = DownloadProgress.parse(sample)
        XCTAssertEqual(progress?.fraction, 1.0)
        XCTAssertEqual(progress?.completedFiles, 10)
        XCTAssertEqual(progress?.totalFiles, 10)
    }

    func testParseProgressPartial() {
        let progress = DownloadProgress.parse("Fetching 4 files:  25%|██▌       | 1/4 [00:03<00:09,  1.20it/s]")
        XCTAssertEqual(progress?.fraction, 0.25)
        XCTAssertEqual(progress?.completedFiles, 1)
        XCTAssertEqual(progress?.totalFiles, 4)
    }

    func testParseProgressIgnoresNonProgress() {
        XCTAssertNil(DownloadProgress.parse("✓ Downloaded\n  path: /tmp/models--x/snapshots/abc"))
        XCTAssertNil(DownloadProgress.parse("model.safetensors:  45%|████▌     | 1.2G/2.7G [00:12<00:15]"))
        XCTAssertNil(DownloadProgress.parse(""))
    }

    // MARK: Arguments

    func testDownloadArguments() {
        XCTAssertEqual(ModelDownloader.downloadArguments(repoID: "mlx-community/X-4bit"),
                       ["download", "mlx-community/X-4bit", "--max-workers", "4"])
    }

    func testDeleteArguments() {
        XCTAssertEqual(ModelDownloader.deleteArguments(repoID: "mlx-community/X-4bit"),
                       ["cache", "rm", "model/mlx-community/X-4bit", "--yes"])
    }

    // MARK: hf locator

    func testHFPathFindsExecutable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hf = dir.appendingPathComponent("hf")
        try Data("#!/bin/sh\n".utf8).write(to: hf)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hf.path)
        XCTAssertEqual(ModelDownloader.hfPath(in: [dir.path]), hf.path)
        XCTAssertNil(ModelDownloader.hfPath(in: [dir.appendingPathComponent("missing").path]))
    }

    // MARK: Download → scanner integration (no network)

    /// A repo downloaded into the Hugging Face cache must be discovered by the existing
    /// scanner, so it appears under "On this Mac" and can be loaded with no extra step.
    func testScannerFindsDownloadedMLXRepo() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hub = home.appendingPathComponent("hub")
        let snapshot = hub.appendingPathComponent("models--mlx-community--Test-Model-4bit/snapshots/abc123")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        try Data(#"{"quantization":{"bits":4}}"#.utf8).write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        try Data("{}".utf8).write(to: snapshot.appendingPathComponent("tokenizer_config.json"))

        let models = LocalModelScanner(home: home, environment: ["HF_HUB_CACHE": hub.path]).scan()
        let found = try XCTUnwrap(models.first { $0.runtime == .mlx })
        XCTAssertEqual(found.name, "Test-Model-4bit")
        XCTAssertEqual(found.publisher, "mlx-community")
        XCTAssertEqual(found.quantization, "4-bit")
        XCTAssertEqual(found.source, .huggingFace)
    }

    // MARK: Uncensored filter

    func testIsUncensored() {
        XCTAssertTrue(CatalogModel(id: "mlx-community/Qwen2.5-7B-Instruct-Uncensored-4bit").isUncensored)
        XCTAssertTrue(CatalogModel(id: "mlx-community/Meta-Llama-3.1-8B-Instruct-abliterated").isUncensored)
        XCTAssertTrue(CatalogModel(id: "mlx-community/Dolphin3.0-Llama3.1-8B-MLX-4bit").isUncensored)
        XCTAssertTrue(CatalogModel(id: "mlx-community/Qwen3-4B-Thinking-2507-heretic-4bit").isUncensored)
        XCTAssertTrue(CatalogModel(id: "mlx-community/Some-Model-4bit", tags: ["uncensored"]).isUncensored)
        XCTAssertFalse(CatalogModel(id: "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit").isUncensored)
    }

    func testMergedUncensoredDedupesFiltersSorts() {
        let lists = [
            [CatalogModel(id: "a/uncensored-1", downloads: 5), CatalogModel(id: "a/plain-1", downloads: 100)],
            [CatalogModel(id: "a/uncensored-1", downloads: 5), CatalogModel(id: "a/heretic-2", downloads: 50)],
        ]
        let merged = ModelCatalog.mergedUncensored(lists, limit: 10)
        XCTAssertEqual(merged.map(\.id), ["a/heretic-2", "a/uncensored-1"])
        XCTAssertEqual(ModelCatalog.mergedUncensored(lists, limit: 1).map(\.id), ["a/heretic-2"])
    }

    // MARK: Parameter count + size estimate

    func testParameterCount() {
        XCTAssertEqual(ModelNameParser.parameterCount(in: "Qwen2.5-7B-Instruct-4bit"), 7)
        XCTAssertEqual(ModelNameParser.parameterCount(in: "Qwen3-0.5B"), 0.5)
        XCTAssertEqual(ModelNameParser.parameterCount(in: "Tiny-135M"), 0.135)
        XCTAssertEqual(ModelNameParser.parameterCount(in: "Mixtral-8x7B-Instruct"), 56)   // MoE fallback
        XCTAssertEqual(ModelNameParser.parameterCount(in: "Llama-3.2-8X4B-MOE-21B"), 21) // explicit total wins
        XCTAssertNil(ModelNameParser.parameterCount(in: "NoSizeHere"))
    }

    func testBytesPerParameter() {
        XCTAssertEqual(ModelNameParser.bytesPerParameter(quantization: "4-bit"), 0.6)
        XCTAssertEqual(ModelNameParser.bytesPerParameter(quantization: "8-bit"), 1.1)
        XCTAssertEqual(ModelNameParser.bytesPerParameter(quantization: "BF16"), 2.1)
        XCTAssertEqual(ModelNameParser.bytesPerParameter(quantization: "Q6_K"), 0.85)
        XCTAssertEqual(ModelNameParser.bytesPerParameter(quantization: "IQ3_XS"), 0.5)
        XCTAssertEqual(ModelNameParser.bytesPerParameter(quantization: nil), 0.6)
    }

    func testEstimatedSizeFromName() throws {
        let model = CatalogModel(id: "mlx-community/Test-7B-4bit")
        XCTAssertEqual(model.estimatedSizeBytes, 4_200_000_000)   // 7B × 0.6
        XCTAssertNil(CatalogModel(id: "mlx-community/NoSize").estimatedSizeBytes)
    }

    // MARK: Run speed

    func testRunSpeedComparable() {
        XCTAssertTrue(RunSpeed.fast < .average)
        XCTAssertTrue(RunSpeed.average < .slow)
        XCTAssertTrue(RunSpeed.slow < .impossible)
        XCTAssertEqual(max(RunSpeed.fast, .slow), .slow)
        XCTAssertEqual(RunSpeed.impossible.label, "Won't fit")
    }

    func testRunSpeedTiersByMemory() {
        let ram: UInt64 = 64_000_000_000
        func speed(_ gb: Double) -> RunSpeed? {
            var m = CatalogModel(id: "x/M"); m.sizeBytes = Int64(gb * 1_000_000_000)
            return m.runSpeed(physicalMemory: ram)
        }
        XCTAssertEqual(speed(4), .fast)        // 6% of RAM, small
        XCTAssertEqual(speed(24), .average)    // 37% of RAM
        XCTAssertEqual(speed(40), .slow)       // 62% of RAM
        XCTAssertEqual(speed(60), .impossible) // 94% of RAM
    }

    func testRunSpeedTakesSlowerOfMemoryAndAbsoluteSize() {
        // 40 GB of weights on a 128 GB Mac: plenty of memory, but a big model is still slow.
        var big = CatalogModel(id: "x/Big-70B-4bit"); big.sizeBytes = 40_000_000_000
        XCTAssertEqual(big.runSpeed(physicalMemory: 128_000_000_000), .slow)
        // 12 GB on a 16 GB Mac: mid-size weights, but memory pressure makes it slow.
        var mid = CatalogModel(id: "x/Mid-13B-4bit"); mid.sizeBytes = 12_000_000_000
        XCTAssertEqual(mid.runSpeed(physicalMemory: 16_000_000_000), .slow)
        // 14 GB on a 16 GB Mac: won't fit.
        var tight = CatalogModel(id: "x/Tight"); tight.sizeBytes = 14_000_000_000
        XCTAssertEqual(tight.runSpeed(physicalMemory: 16_000_000_000), .impossible)
    }

    func testRunSpeedFallsBackToEstimateAndNilWhenUnknown() {
        let named = CatalogModel(id: "mlx-community/Test-7B-4bit")   // no sizeBytes yet
        XCTAssertEqual(named.runSpeed(physicalMemory: 64_000_000_000), .fast)
        XCTAssertNil(CatalogModel(id: "mlx-community/NoSize").runSpeed(physicalMemory: 64_000_000_000))
    }

    func testRunSpeedEstimateForLargeHereticModel() {
        // Real catalog name; before the Hub size loads, the estimate must already flag it.
        let model = CatalogModel(id: "mlx-community/Qwen3.6-40B-Claude-4.6-Opus-Deckard-Heretic-Uncensored-Thinking-8bit")
        XCTAssertEqual(model.parameterSize, "40B")
        XCTAssertEqual(model.quantization, "8-bit")
        XCTAssertEqual(model.runSpeed(physicalMemory: 25_769_803_776), .impossible)
    }

    func testRunSpeedTreatsZeroReportedSizeAsUnknown() {
        // Some Hub repos report usedStorage = 0; the estimate must still produce a badge.
        var model = CatalogModel(id: "mlx-community/Qwen3.6-40B-Heretic-8bit")
        model.sizeBytes = 0
        XCTAssertEqual(model.runSpeed(physicalMemory: 25_769_803_776), .impossible)
    }
}