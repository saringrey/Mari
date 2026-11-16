import XCTest
@testable import MariCore

final class LegacyMigrationTests: XCTestCase {
    private var support: URL!

    override func setUpWithError() throws {
        support = FileManager.default.temporaryDirectory.appendingPathComponent("mari-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: support)
    }

    func testMovesLegacyDirectoryAndRenamesDatabaseFiles() throws {
        let old = support.appendingPathComponent("VeniceNative", isDirectory: true)
        try FileManager.default.createDirectory(at: old.appendingPathComponent("terminal"), withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try Data("db\(suffix)".utf8).write(to: old.appendingPathComponent("venice.sqlite\(suffix)"))
        }

        let moved = try LegacyMigration.migrateDataDirectory(support: support, newDirectoryName: "MariNative", newDatabaseName: "mari.sqlite")

        XCTAssertTrue(moved)
        let new = support.appendingPathComponent("MariNative", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.appendingPathComponent("terminal").path))
        for suffix in ["", "-wal", "-shm"] {
            let data = try Data(contentsOf: new.appendingPathComponent("mari.sqlite\(suffix)"))
            XCTAssertEqual(String(decoding: data, as: UTF8.self), "db\(suffix)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: new.appendingPathComponent("venice.sqlite\(suffix)").path))
        }
    }

    func testNeverOverwritesExistingMariDirectory() throws {
        let old = support.appendingPathComponent("VeniceNative", isDirectory: true)
        let new = support.appendingPathComponent("MariNative", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appendingPathComponent("venice.sqlite"))
        try Data("new".utf8).write(to: new.appendingPathComponent("mari.sqlite"))

        let moved = try LegacyMigration.migrateDataDirectory(support: support, newDirectoryName: "MariNative", newDatabaseName: "mari.sqlite")

        XCTAssertFalse(moved)
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("mari.sqlite"), encoding: .utf8), "new")
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("venice.sqlite").path))
    }

    func testNoLegacyDirectoryIsANoOp() throws {
        XCTAssertFalse(try LegacyMigration.migrateDataDirectory(support: support, newDirectoryName: "MariNative", newDatabaseName: "mari.sqlite"))
    }

    func testKeychainMigrationCopiesMissingAndKeepsExisting() throws {
        let tag = UUID().uuidString
        let legacy = KeychainStore(service: "com.mari.tests.legacy.\(tag)")
        let target = KeychainStore(service: "com.mari.tests.target.\(tag)")
        defer {
            for account in ["a", "b"] { try? legacy.delete(account: account); try? target.delete(account: account) }
        }
        try legacy.set("legacy-a", account: "a")
        try legacy.set("legacy-b", account: "b")
        try target.set("current-b", account: "b")

        let migrated = LegacyMigration.migrateKeychain(from: legacy, to: target, accounts: ["a", "b"])

        XCTAssertEqual(migrated, ["a"])
        XCTAssertEqual(try target.get(account: "a"), "legacy-a")
        XCTAssertEqual(try target.get(account: "b"), "current-b")
        XCTAssertNil(try legacy.get(account: "a"))
        XCTAssertNil(try legacy.get(account: "b"))
    }
}
