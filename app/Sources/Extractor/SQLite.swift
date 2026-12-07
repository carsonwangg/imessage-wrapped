// A minimal read-only wrapper over the system libsqlite3.
import Foundation
import SQLite3

enum SQLValue: Hashable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob([UInt8])

    /// Python truthiness of the value sqlite3 would return.
    var truthy: Bool {
        switch self {
        case .null: return false
        case .int(let v): return v != 0
        case .double(let v): return v != 0
        case .text(let s): return !s.isEmpty
        case .blob(let b): return !b.isEmpty
        }
    }

    var int: Int64? {
        switch self {
        case .int(let v): return v
        case .double(let v): return v == v.rounded() && abs(v) < 9.2e18 ? Int64(v) : nil
        default: return nil
        }
    }

    var text: String? {
        if case .text(let s) = self { return s }
        return nil
    }

    /// Python `value == 1`.
    var isOne: Bool {
        switch self {
        case .int(let v): return v == 1
        case .double(let v): return v == 1
        default: return false
        }
    }
}

struct SQLiteError: Error {
    let message: String
}

final class DB {
    private var handle: OpaquePointer?

    /// queries.open_ro: open strictly read-only (mode=ro URI + SQLITE_OPEN_READONLY), turn on
    /// query_only, and fail fast if the file isn't a readable database.
    static func openReadOnly(_ path: String) throws -> DB {
        let p = path.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "?", with: "%3F")
            .replacingOccurrences(of: "#", with: "%23")
        let uri = "file:" + p + "?mode=ro"
        var h: OpaquePointer?
        let rc = sqlite3_open_v2(uri, &h, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        let db = DB(h)
        if rc != SQLITE_OK {
            let msg = h.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            db.close()
            throw SQLiteError(message: msg)
        }
        do {
            _ = try db.query("PRAGMA query_only = ON")
            _ = try db.query("SELECT 1 FROM sqlite_master LIMIT 1")
        } catch {
            db.close()
            throw error
        }
        return db
    }

    private init(_ h: OpaquePointer?) { handle = h }

    deinit { close() }

    func close() {
        if let h = handle { sqlite3_close_v2(h) }
        handle = nil
    }

    /// Run a statement and return every row. Parameters are bound as 64-bit integers.
    func query(_ sql: String, _ params: [Int64] = []) throws -> [[SQLValue]] {
        var rows: [[SQLValue]] = []
        try each(sql, params) { rows.append($0) }
        return rows
    }

    func each(_ sql: String, _ params: [Int64] = [], _ body: ([SQLValue]) throws -> Void) throws {
        guard let h = handle else { throw SQLiteError(message: "database is closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt else {
            let msg = String(cString: sqlite3_errmsg(h))
            sqlite3_finalize(stmt)
            throw SQLiteError(message: msg)
        }
        defer { sqlite3_finalize(st) }
        for (i, p) in params.enumerated() {
            sqlite3_bind_int64(st, Int32(i + 1), p)
        }
        let n = sqlite3_column_count(st)
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw SQLiteError(message: String(cString: sqlite3_errmsg(h))) }
            var row: [SQLValue] = []
            row.reserveCapacity(Int(n))
            for c in 0..<n {
                switch sqlite3_column_type(st, c) {
                case SQLITE_INTEGER: row.append(.int(sqlite3_column_int64(st, c)))
                case SQLITE_FLOAT: row.append(.double(sqlite3_column_double(st, c)))
                case SQLITE_TEXT:
                    let len = Int(sqlite3_column_bytes(st, c))
                    if let ptr = sqlite3_column_text(st, c) {
                        row.append(.text(String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)))
                    } else {
                        row.append(.text(""))
                    }
                case SQLITE_BLOB:
                    let len = Int(sqlite3_column_bytes(st, c))
                    if len > 0, let ptr = sqlite3_column_blob(st, c) {
                        row.append(.blob(Array(UnsafeRawBufferPointer(start: ptr, count: len))))
                    } else {
                        row.append(.blob([]))
                    }
                default: row.append(.null)
                }
            }
            try body(row)
        }
    }

    /// queries.columns: the column names of a table (empty if it doesn't exist).
    func columns(_ table: String) throws -> Set<String> {
        Set(try query("PRAGMA table_info(\(table))").compactMap { $0[1].text })
    }
}
