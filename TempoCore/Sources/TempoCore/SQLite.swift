import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

public struct SQLiteError: Error, LocalizedError {
    public let message: String

    public var errorDescription: String? { message }
}

enum Bind {
    case int(Int64)
    case text(String)

    static func int(_ value: Int) -> Bind { .int(Int64(value)) }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One prepared statement. Used through the connection that made it, under that connection's lock.
final class Statement {
    fileprivate var handle: OpaquePointer?
    private let db: OpaquePointer?

    fileprivate init(_ db: OpaquePointer?, _ sql: String) throws {
        self.db = db
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK else {
            throw SQLiteError(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    deinit {
        sqlite3_finalize(handle)
    }

    func bind(_ args: [Bind]) {
        for (n, arg) in args.enumerated() {
            switch arg {
            case .int(let v): sqlite3_bind_int64(handle, Int32(n + 1), v)
            case .text(let v): sqlite3_bind_text(handle, Int32(n + 1), v, -1, transient)
            }
        }
    }

    /// Runs a statement that returns no rows and makes it ready to run again.
    func run(_ args: [Bind]) throws {
        bind(args)
        let code = sqlite3_step(handle)
        sqlite3_reset(handle)
        guard code == SQLITE_DONE || code == SQLITE_ROW else {
            throw SQLiteError(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    func step() -> Bool {
        sqlite3_step(handle) == SQLITE_ROW
    }

    func int(_ column: Int) -> Int {
        Int(sqlite3_column_int64(handle, Int32(column)))
    }

    func int64(_ column: Int) -> Int64 {
        sqlite3_column_int64(handle, Int32(column))
    }

    func text(_ column: Int) -> String {
        sqlite3_column_text(handle, Int32(column)).map { String(cString: $0) } ?? ""
    }
}

/// One connection to a database file. Everything on it happens under its lock, one caller at
/// a time.
final class Connection {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()

    init(path: String, readOnly: Bool = false) throws {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open the library file"
            sqlite3_close(handle)
            throw SQLiteError(message: message)
        }
        sqlite3_busy_timeout(handle, 10_000)
    }

    deinit {
        sqlite3_close(handle)
    }

    /// Runs `work` with the connection to itself.
    func locked<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }

    func prepare(_ sql: String) throws -> Statement {
        try locked { try Statement(handle, sql) }
    }

    func run(_ sql: String, _ args: [Bind] = []) throws {
        try locked { try Statement(handle, sql).run(args) }
    }

    /// For writes whose failure changes nothing the viewer can act on (a favourite, a resume
    /// position): the next one simply tries again.
    func attempt(_ sql: String, _ args: [Bind] = []) {
        try? run(sql, args)
    }

    /// Rows changed by the last statement.
    var changes: Int {
        locked { Int(sqlite3_changes(handle)) }
    }

    func rows<T>(_ sql: String, _ args: [Bind] = [], _ read: (Statement) -> T) -> [T] {
        locked {
            guard let statement = try? Statement(handle, sql) else {
                assertionFailure("bad SQL: \(sql)")
                return []
            }
            statement.bind(args)
            var out: [T] = []
            while statement.step() { out.append(read(statement)) }
            return out
        }
    }

    func scalar(_ sql: String, _ args: [Bind] = []) -> Int {
        rows(sql, args) { $0.int(0) }.first ?? 0
    }

    func transaction(_ work: () throws -> Void) throws {
        try locked {
            try run("BEGIN IMMEDIATE")
            do {
                try work()
                try run("COMMIT")
            } catch {
                try? run("ROLLBACK")
                throw error
            }
        }
    }
}
