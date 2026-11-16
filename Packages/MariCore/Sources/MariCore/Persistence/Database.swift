import Foundation
import SQLite3

/// Minimal SQLite wrapper. Confined to `PersistenceStore` (actor); not
/// thread-safe on its own. Uses the system libsqlite3 — no external deps.
final class Database {
    private var handle: OpaquePointer?

    init(url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            throw PersistenceError.openFailed(message)
        }
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA foreign_keys = ON")
        try migrate()
    }

    deinit {
        sqlite3_close(handle)
    }

    var message: String {
        handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no database"
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw PersistenceError.execFailed(sql: sql, message: message)
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PersistenceError.prepareFailed(sql: sql, message: message)
        }
        return Statement(stmt: stmt)
    }

    func transaction(_ block: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try block()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    // MARK: Migrations

    private static let migrations: [(version: Int, sql: String)] = [
        (1, """
        CREATE TABLE chat_sessions(
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            model_id TEXT,
            prompt_tokens INTEGER NOT NULL DEFAULT 0,
            completion_tokens INTEGER NOT NULL DEFAULT 0,
            cost_usd REAL NOT NULL DEFAULT 0
        );
        CREATE TABLE chat_messages(
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL REFERENCES chat_sessions(id) ON DELETE CASCADE,
            role TEXT NOT NULL,
            text TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX chat_messages_session ON chat_messages(session_id, created_at);
        CREATE TABLE agent_sessions(
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            directory TEXT,
            parent_id TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            model_id TEXT,
            cost_usd REAL NOT NULL DEFAULT 0
        );
        CREATE TABLE agent_messages(
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL REFERENCES agent_sessions(id) ON DELETE CASCADE,
            seq INTEGER NOT NULL,
            kind TEXT NOT NULL,
            payload TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX agent_messages_session ON agent_messages(session_id, seq);
        CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """),
        (2, """
        CREATE TABLE agent_tasks(
            id TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        """),
        (3, """
        CREATE TABLE conversation_knowledge(
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            transcript TEXT NOT NULL,
            saved_at REAL NOT NULL
        );
        """),
        (4, """
        CREATE TABLE agent_skills(
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            summary TEXT NOT NULL,
            body TEXT NOT NULL,
            category TEXT NOT NULL,
            enabled INTEGER NOT NULL DEFAULT 1,
            updated_at REAL NOT NULL
        );
        """),
    ]

    private func migrate() throws {
        let stmt = try prepare("PRAGMA user_version")
        let current = stmt.step() ? stmt.int(0) : 0
        stmt.finalize()
        for migration in Self.migrations where migration.version > current {
            try transaction {
                try execute(migration.sql)
                try execute("PRAGMA user_version = \(migration.version)")
            }
        }
    }

    // MARK: Statement

    final class Statement {
        private let stmt: OpaquePointer
        private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        init(stmt: OpaquePointer) {
            self.stmt = stmt
        }

        func finalize() {
            sqlite3_finalize(stmt)
        }

        func bind(_ index: Int, _ value: String) {
            sqlite3_bind_text(stmt, Int32(index), value, -1, Self.transient)
        }

        func bind(_ index: Int, _ value: Int) {
            sqlite3_bind_int64(stmt, Int32(index), Int64(value))
        }

        func bind(_ index: Int, _ value: Double) {
            sqlite3_bind_double(stmt, Int32(index), value)
        }

        func bindNull(_ index: Int) {
            sqlite3_bind_null(stmt, Int32(index))
        }

        /// Returns true when a row is available.
        func step() -> Bool {
            sqlite3_step(stmt) == SQLITE_ROW
        }

        /// Runs a non-query statement; throws on failure.
        func run() throws {
            let code = sqlite3_step(stmt)
            guard code == SQLITE_DONE || code == SQLITE_ROW else {
                throw PersistenceError.stepFailed(code: Int(code))
            }
        }

        func text(_ column: Int) -> String {
            guard let cString = sqlite3_column_text(stmt, Int32(column)) else { return "" }
            return String(cString: cString)
        }

        func optionalText(_ column: Int) -> String? {
            sqlite3_column_type(stmt, Int32(column)) == SQLITE_NULL ? nil : text(column)
        }

        func int(_ column: Int) -> Int {
            Int(sqlite3_column_int64(stmt, Int32(column)))
        }

        func double(_ column: Int) -> Double {
            sqlite3_column_double(stmt, Int32(column))
        }
    }
}

public enum PersistenceError: Error, Equatable {
    case openFailed(String)
    case execFailed(sql: String, message: String)
    case prepareFailed(sql: String, message: String)
    case stepFailed(code: Int)
    case corruptExport(String)
}
