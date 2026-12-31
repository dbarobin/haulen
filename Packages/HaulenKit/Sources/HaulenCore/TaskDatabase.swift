import Foundation
import SQLite3

/// The list of downloads, in SQLite. Each row holds a task as JSON, since nothing queries its fields.
public actor TaskDatabase {
    public struct Failure: Error { public let message: String }
    // Only touched by the actor; the exception is closing it when nobody can use the actor any more.
    private nonisolated(unsafe) var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL?) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(url?.path(percentEncoded: false) ?? ":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        self.handle = handle
        guard status == SQLITE_OK else { throw Failure(message: "open \(status)") }
        for sql in ["PRAGMA journal_mode=WAL", "PRAGMA synchronous=NORMAL",
                    "CREATE TABLE IF NOT EXISTS task (id TEXT PRIMARY KEY, added REAL NOT NULL, body BLOB NOT NULL)", "PRAGMA user_version=1"] {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Failure(message: String(cString: sqlite3_errmsg(handle))) }
        }
        if let url { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false)) }
    }

    deinit { sqlite3_close_v2(handle) }

    private func run(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }, row: (OpaquePointer) -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Failure(message: String(cString: sqlite3_errmsg(handle))) }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return
            default: throw Failure(message: String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    public func load() throws -> [DownloadTask] {
        var tasks: [DownloadTask] = []
        try run("SELECT body FROM task ORDER BY added", row: { statement in
            guard let bytes = sqlite3_column_blob(statement, 0) else { return }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            if let task = try? JSONDecoder().decode(DownloadTask.self, from: data) { tasks.append(task) }
        })
        return tasks
    }

    public func save(_ tasks: [DownloadTask]) throws {
        try run("BEGIN IMMEDIATE")
        do {
            for task in tasks {
                let body = try JSONEncoder().encode(task)
                try run("INSERT INTO task (id, added, body) VALUES (?1, ?2, ?3) ON CONFLICT (id) DO UPDATE SET body = ?3", bind: { statement in
                    sqlite3_bind_text(statement, 1, task.id.uuidString, -1, Self.transient)
                    sqlite3_bind_double(statement, 2, task.addedAt.timeIntervalSince1970)
                    _ = body.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32($0.count), Self.transient) }
                })
            }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    public func delete(_ ids: [UUID]) throws {
        for id in ids { try run("DELETE FROM task WHERE id = ?1", bind: { sqlite3_bind_text($0, 1, id.uuidString, -1, Self.transient) }) }
    }
}
