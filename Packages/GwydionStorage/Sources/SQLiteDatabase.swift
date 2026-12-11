import Foundation
import GwydionCore
import SQLite3

public enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
}

public struct SQLiteRow: Sendable {
    private let values: [String: SQLiteValue]

    init(values: [String: SQLiteValue]) {
        self.values = values
    }

    public func string(_ column: String) -> String? {
        guard case let .text(v) = values[column] else { return nil }
        return v
    }

    public func int(_ column: String) -> Int? {
        guard case let .integer(v) = values[column] else { return nil }
        return Int(v)
    }

    public func int64(_ column: String) -> Int64? {
        guard case let .integer(v) = values[column] else { return nil }
        return v
    }

    public func double(_ column: String) -> Double? {
        switch values[column] {
        case let .double(v): return v
        case let .integer(v): return Double(v)
        default: return nil
        }
    }

    public func bool(_ column: String) -> Bool {
        (int(column) ?? 0) != 0
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public actor SQLiteDatabase {
    private var db: OpaquePointer?
    public let path: String

    public init(path: String) throws {
        self.path = path
        if path != ":memory:" {
            let url = URL(fileURLWithPath: path)
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(rc))"
            if let handle { sqlite3_close(handle) }
            throw GwydionError.storage(message)
        }
        self.db = opened

        #if os(iOS)
        if path != ":memory:" {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: path
            )
        }
        #endif

        do {
            try Self.configure(opened, sql: "PRAGMA foreign_keys = ON;")
            try Self.configure(opened, sql: "PRAGMA busy_timeout = 5000;")
            if path != ":memory:" {
                try Self.configure(opened, sql: "PRAGMA journal_mode = WAL;")
            }
        } catch {
            sqlite3_close(opened)
            self.db = nil
            throw error
        }
    }

    /// Runs a connection-configuration statement on a raw handle during `init`, before the actor's
    /// isolated API is available.
    private static func configure(_ handle: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        guard rc == SQLITE_OK else {
            let message = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errMsg)
            throw GwydionError.storage(message)
        }
    }

    isolated deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        try executeUnisolated(sql, bindings: bindings)
    }

    public func executeScript(_ sql: String) throws {
        guard let db else { throw GwydionError.storage("Database is closed.") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? currentErrorMessage()
            sqlite3_free(errMsg)
            throw GwydionError.storage(message)
        }
    }

    public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        guard let db else { throw GwydionError.storage("Database is closed.") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw GwydionError.storage(currentErrorMessage())
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement)

        let columnCount = sqlite3_column_count(statement)
        var rows: [SQLiteRow] = []

        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_ROW {
                var dict: [String: SQLiteValue] = [:]
                dict.reserveCapacity(Int(columnCount))
                for idx in 0..<columnCount {
                    guard let namePtr = sqlite3_column_name(statement, idx) else { continue }
                    let name = String(cString: namePtr)
                    let colType = sqlite3_column_type(statement, idx)
                    switch colType {
                    case SQLITE_NULL:
                        dict[name] = .null
                    case SQLITE_INTEGER:
                        dict[name] = .integer(sqlite3_column_int64(statement, idx))
                    case SQLITE_FLOAT:
                        dict[name] = .double(sqlite3_column_double(statement, idx))
                    case SQLITE_TEXT:
                        if let textPtr = sqlite3_column_text(statement, idx) {
                            dict[name] = .text(String(cString: textPtr))
                        } else {
                            dict[name] = .text("")
                        }
                    default:
                        dict[name] = .null
                    }
                }
                rows.append(SQLiteRow(values: dict))
            } else if stepResult == SQLITE_DONE {
                break
            } else {
                throw GwydionError.storage(currentErrorMessage())
            }
        }
        return rows
    }

    /// Runs `body` inside one `BEGIN IMMEDIATE … COMMIT` while holding actor isolation for the
    /// whole transaction. `body` is synchronous and receives the isolated database, so no other
    /// caller can interleave statements between BEGIN and COMMIT (actor reentrancy only happens at
    /// suspension points, and there are none inside `body`). Any thrown error rolls back.
    public func transaction<T: Sendable>(_ body: @Sendable (isolated SQLiteDatabase) throws -> T) throws -> T {
        try executeUnisolated("BEGIN IMMEDIATE;")
        do {
            let result = try body(self)
            try executeUnisolated("COMMIT;")
            return result
        } catch {
            try? executeUnisolated("ROLLBACK;")
            throw error
        }
    }

    public func lastInsertRowID() -> Int64 {
        guard let db else { return 0 }
        return sqlite3_last_insert_rowid(db)
    }

    public func changes() -> Int {
        guard let db else { return 0 }
        return Int(sqlite3_changes(db))
    }

    private func executeUnisolated(_ sql: String, bindings: [SQLiteValue] = []) throws {
        guard let db else { throw GwydionError.storage("Database is closed.") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw GwydionError.storage(currentErrorMessage())
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement)
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw GwydionError.storage(currentErrorMessage())
        }
    }

    private func bind(_ bindings: [SQLiteValue], to statement: OpaquePointer) throws {
        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(statement, index)
            case let .integer(v):
                rc = sqlite3_bind_int64(statement, index, v)
            case let .double(v):
                rc = sqlite3_bind_double(statement, index, v)
            case let .text(v):
                rc = sqlite3_bind_text(statement, index, v, -1, sqliteTransient)
            }
            guard rc == SQLITE_OK else {
                throw GwydionError.storage(currentErrorMessage())
            }
        }
    }

    private func currentErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }
}
