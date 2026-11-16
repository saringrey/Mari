import Foundation

/// One-time carry-over from the app's previous identity (VeniceNative) to Mari.
/// Runs before the database opens. Never overwrites existing Mari data.
public enum LegacyMigration {
    public static let legacyDirectoryName = "VeniceNative"
    public static let legacyDatabaseName = "venice.sqlite"
    public static let legacyKeychainService = "com.venice.native"
    public static let keychainAccounts = ["venice-api-key", "mcp-servers"]

    public struct Report: Equatable, Sendable {
        public var movedDataDirectory = false
        public var migratedKeychainAccounts: [String] = []
    }

    /// Moves `<support>/VeniceNative` → `<support>/<newDirectoryName>` and renames
    /// `venice.sqlite` (with its -wal/-shm companions) to `newDatabaseName`.
    /// Skipped when the new directory already exists.
    @discardableResult
    public static func migrateDataDirectory(support: URL, newDirectoryName: String, newDatabaseName: String,
                                            fileManager: FileManager = .default) throws -> Bool {
        let old = support.appendingPathComponent(legacyDirectoryName, isDirectory: true)
        let new = support.appendingPathComponent(newDirectoryName, isDirectory: true)
        guard fileManager.fileExists(atPath: old.path), !fileManager.fileExists(atPath: new.path) else { return false }
        try fileManager.moveItem(at: old, to: new)
        for suffix in ["", "-wal", "-shm"] {
            let from = new.appendingPathComponent(legacyDatabaseName + suffix)
            let to = new.appendingPathComponent(newDatabaseName + suffix)
            if fileManager.fileExists(atPath: from.path), !fileManager.fileExists(atPath: to.path) {
                try fileManager.moveItem(at: from, to: to)
            }
        }
        return true
    }

    /// Copies each legacy Keychain item into `target` when the target has none,
    /// then removes the legacy copy. Items already present in `target` win.
    @discardableResult
    public static func migrateKeychain(from legacy: KeychainStore, to target: KeychainStore,
                                       accounts: [String] = keychainAccounts) -> [String] {
        var migrated: [String] = []
        for account in accounts {
            guard let value = try? legacy.get(account: account) else { continue }
            if (try? target.get(account: account)) == nil {
                guard (try? target.set(value, account: account)) != nil else { continue }
                migrated.append(account)
            }
            try? legacy.delete(account: account)
        }
        return migrated
    }

    /// Runs both steps for the app. Failures leave legacy data in place.
    @discardableResult
    public static func run(newDirectoryName: String, newDatabaseName: String, keychain: KeychainStore) -> Report {
        var report = Report()
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            report.movedDataDirectory = (try? migrateDataDirectory(
                support: support, newDirectoryName: newDirectoryName, newDatabaseName: newDatabaseName)) ?? false
        }
        report.migratedKeychainAccounts = migrateKeychain(
            from: KeychainStore(service: legacyKeychainService), to: keychain)
        return report
    }
}
