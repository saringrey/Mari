import XCTest
@testable import MariCore

final class FileTreeLoaderTests: XCTestCase {
    var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileTreeLoaderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    func testDirectoriesFirstThenCaseInsensitiveName() throws {
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("zeta"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("Alpha"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: scratch.appendingPathComponent("beta.txt"))
        try Data("x".utf8).write(to: scratch.appendingPathComponent("aardvark.txt"))

        let entries = FileTreeLoader.children(of: scratch)
        XCTAssertEqual(entries.map(\.name), ["Alpha", "zeta", "aardvark.txt", "beta.txt"])
        XCTAssertEqual(entries.map(\.isDirectory), [true, true, false, false])
    }

    func testHidesGitButShowsOtherDotfiles() throws {
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: scratch.appendingPathComponent(".env.example"))

        let names = FileTreeLoader.children(of: scratch).map(\.name)
        XCTAssertEqual(names, [".env.example"])
    }

    func testSkipsSymlinksToFilesAndDirectories() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileTreeLoaderOutside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.txt"))

        try Data("real".utf8).write(to: scratch.appendingPathComponent("real.txt"))
        try FileManager.default.createSymbolicLink(
            at: scratch.appendingPathComponent("link.txt"),
            withDestinationURL: outside.appendingPathComponent("secret.txt"))
        try FileManager.default.createSymbolicLink(
            at: scratch.appendingPathComponent("linkdir"),
            withDestinationURL: outside)

        let names = FileTreeLoader.children(of: scratch).map(\.name)
        XCTAssertEqual(names, ["real.txt"])
    }

    func testUnreadableDirectoryReturnsEmpty() {
        let missing = scratch.appendingPathComponent("does-not-exist")
        XCTAssertEqual(FileTreeLoader.children(of: missing), [])
    }
}

final class TextFileTests: XCTestCase {
    var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("TextFileTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    func testRoundtripPreservesUnicodeAndNewlines() throws {
        let url = scratch.appendingPathComponent("note.md")
        let text = "# Héllo 世界\nline two\r\nemoji 🎉\n"
        try TextFile.write(text, to: url)
        XCTAssertEqual(try TextFile.read(url), text)
    }

    func testWriteIsAtomicAndReplacesContent() throws {
        let url = scratch.appendingPathComponent("a.txt")
        try TextFile.write("first", to: url)
        try TextFile.write("second", to: url)
        XCTAssertEqual(try TextFile.read(url), "second")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: scratch.path)
        XCTAssertEqual(leftovers, ["a.txt"])
    }

    func testRefusesBinary() throws {
        let url = scratch.appendingPathComponent("blob.bin")
        try Data([0x00, 0x01, 0x02, 0xFF]).write(to: url)
        XCTAssertThrowsError(try TextFile.read(url)) { error in
            XCTAssertEqual(error as? TextFileError, .binary)
        }
    }

    func testRefusesInvalidUTF8() throws {
        let url = scratch.appendingPathComponent("latin1.txt")
        try Data([0x68, 0xE9, 0x6C, 0x6C, 0x6F]).write(to: url) // "héllo" in Latin-1
        XCTAssertThrowsError(try TextFile.read(url)) { error in
            XCTAssertEqual(error as? TextFileError, .notUTF8)
        }
    }

    func testRefusesOversizedFile() throws {
        let url = scratch.appendingPathComponent("huge.txt")
        let chunk = Data(repeating: 0x61, count: 1_000_000)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: chunk)
        try handle.write(contentsOf: chunk)
        try handle.write(contentsOf: chunk) // 3 MB > 2 MB cap
        XCTAssertThrowsError(try TextFile.read(url)) { error in
            XCTAssertEqual(error as? TextFileError, .tooLarge(bytes: 3_000_000, limit: 2_000_000))
        }
    }

    func testEmptyFileReadsAsEmptyString() throws {
        let url = scratch.appendingPathComponent("empty.txt")
        try Data().write(to: url)
        XCTAssertEqual(try TextFile.read(url), "")
    }
}