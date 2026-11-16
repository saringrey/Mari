import XCTest
@testable import MariCore

/// Set MARI_LOCAL_LIVE=1 to exercise the real Hugging Face catalog and a tiny download.
final class ModelLibraryLiveTests: XCTestCase {
    private var live: Bool { ProcessInfo.processInfo.environment["MARI_LOCAL_LIVE"] == "1" }

    func testCatalogFetch() async throws {
        guard live else { throw XCTSkip("set MARI_LOCAL_LIVE=1 to reach the live catalog") }
        let models = try await ModelCatalog().fetch(limit: 10)
        XCTAssertFalse(models.isEmpty)
        for model in models { XCTAssertTrue(model.id.hasPrefix("mlx-community/"), model.id) }
        print("CATALOG \(models.prefix(3).map { "\($0.id) (\($0.downloads) downloads)" })")
        if let first = models.first {
            let size = try await ModelCatalog().fetchSize(repoID: first.id)
            print("SIZE \(first.id) = \(size ?? -1)")
        }
    }

    func testUncensoredCatalogFetch() async throws {
        guard live else { throw XCTSkip("set MARI_LOCAL_LIVE=1 to reach the live catalog") }
        let models = try await ModelCatalog().fetchUncensored(limit: 40)
        XCTAssertFalse(models.isEmpty, "curated uncensored catalog should return models")
        for model in models {
            XCTAssertTrue(model.isUncensored, "non-uncensored model leaked into catalog: \(model.id)")
            XCTAssertTrue(model.id.hasPrefix("mlx-community/"), model.id)
        }
        let speeds = models.prefix(8).map { "\($0.name) → \($0.runSpeed()?.label ?? "?")" }
        print("UNCENSORED \(models.count) models; sample speeds: \(speeds)")
    }

    func testDownloadThenDelete() async throws {
        guard live else { throw XCTSkip("set MARI_LOCAL_LIVE=1 to download a real model") }
        guard let hf = ModelDownloader.locateHF() else { throw XCTSkip("hf CLI not installed") }

        let repo = "hf-internal-testing/tiny-random-gpt2"
        let hub = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")
        let repoDir = hub.appendingPathComponent("models--hf-internal-testing--tiny-random-gpt2")
        try? FileManager.default.removeItem(at: repoDir)   // start clean

        let downloader = ModelDownloader()
        defer { downloader.emergencyStop() }
        try await downloader.download(repoID: repo, executable: hf)
        let state = await downloader.state
        XCTAssertEqual(state, .finished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repoDir.path), "download should land in the HF cache")

        try await downloader.delete(repoID: repo, executable: hf)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repoDir.path), "delete should remove the cached repo")
    }
}