import Foundation
import SQLite3

typealias JSON = [String: Any]

func object(_ data: Data) -> JSON? {
    (try? JSONSerialization.jsonObject(with: data)) as? JSON
}

func integer(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue >= 0, number.doubleValue < Double(Int64.max),
          number.doubleValue.rounded(.towardZero) == number.doubleValue else { return nil }
    return number.int64Value
}

import CoreFoundation

struct ContextReading: Equatable {
    let used: Int64
    let limit: Int64
    private var ratio: Double { min(1, max(0, Double(used) / Double(limit))) }
    var percent: Int { 100 - Int(((1 - ratio) * 100).rounded()) }
    var remaining: Int { 100 - percent }
    var remainingCells: Int { Int(((1 - ratio) * 10).rounded()) }
    var help: String { "\(used.formatted()) tokens used / \(limit.formatted()) maximum" }
}

struct Conversation: Identifiable, Equatable {
    let id: UUID
    let title: String
    let reading: ContextReading?
    var link: URL { URL(string: "codex://threads/\(id.uuidString.lowercased())")! }
}

enum StorageError: Error {
    case sqlite(String)
    case unavailable
}

final class Database {
    private let handle: OpaquePointer
    init(_ url: URL, readOnly: Bool = false) throws {
        var h: OpaquePointer?
        let mode = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &h, mode, nil) == SQLITE_OK, let h else {
            if let h { sqlite3_close(h) }
            throw StorageError.unavailable
        }
        handle = h
        sqlite3_busy_timeout(handle, 1000)
    }
    deinit { sqlite3_close(handle) }

    func run(_ sql: String, _ args: [Any?] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw StorageError.sqlite(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        for (index, arg) in args.enumerated() {
            let slot = Int32(index + 1)
            let result: Int32
            switch arg {
            case let value as String:
                result = sqlite3_bind_text(statement, slot, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case let value as Int64: result = sqlite3_bind_int64(statement, slot, value)
            case let value as Int: result = sqlite3_bind_int64(statement, slot, Int64(value))
            case let value as Double: result = sqlite3_bind_double(statement, slot, value)
            default: result = sqlite3_bind_null(statement, slot)
            }
            guard result == SQLITE_OK else { throw StorageError.unavailable }
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            try row(statement)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw StorageError.sqlite(String(cString: sqlite3_errmsg(handle))) }
    }

    func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try work()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    static func string(_ statement: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
    }
}

enum LocalCodex {
    static let home = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex")

    struct FileStamp: Equatable {
        let offset: UInt64
        let inode: Int64
        let modified: Date?
        init(_ path: URL) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber else { throw StorageError.unavailable }
            offset = size.uint64Value
            self.inode = inode.int64Value
            modified = attributes[.modificationDate] as? Date
        }
    }

    static func trustedRollout(_ url: URL, under root: URL = home) -> Bool {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        return resolved.pathExtension == "jsonl" && ["sessions", "archived_sessions"].contains {
            resolved.path.hasPrefix(root.appending(path: $0).resolvingSymlinksInPath().path + "/")
        }
    }

    static func latestContext(_ path: URL, length: UInt64) throws -> ContextReading? {
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        var boundary = length
        var carry = Data()
        var skipTrailingFragment = true
        while boundary > 0 {
            let size = min(boundary, 64 * 1024)
            boundary -= size
            try file.seek(toOffset: boundary)
            guard var block = try file.read(upToCount: Int(size)), block.count == Int(size) else {
                throw StorageError.unavailable
            }
            block.append(carry)
            let lines = block.split(separator: 10, omittingEmptySubsequences: false)
            carry = boundary == 0 ? Data() : Data(lines[0])
            for line in lines.dropFirst(boundary == 0 ? 0 : 1).reversed() {
                if skipTrailingFragment {
                    skipTrailingFragment = false
                    continue
                }
                guard line.range(of: Data("\"token_count\"".utf8)) != nil ||
                      line.range(of: Data("\"compacted\"".utf8)) != nil,
                      let record = object(Data(line)), let payload = record["payload"] as? JSON else { continue }
                if record["type"] as? String == "compacted" { return nil }
                guard record["type"] as? String == "event_msg", payload["type"] as? String == "token_count",
                      let info = payload["info"] as? JSON else { continue }
                guard let recent = info["last_token_usage"] as? JSON,
                      let used = integer(recent["total_tokens"]),
                      let limit = integer(info["model_context_window"]), limit > 0 else { return nil }
                return ContextReading(used: used, limit: limit)
            }
        }
        return nil
    }
}

actor ThreadReader {
    private var cache: [URL: (LocalCodex.FileStamp, ContextReading?)] = [:]

    func recent() throws -> [Conversation] {
        var result: [Conversation] = []
        var currentCache: [URL: (LocalCodex.FileStamp, ContextReading?)] = [:]
        let db = try Database(LocalCodex.home.appending(path: "state_5.sqlite"), readOnly: true)
        try db.run("""
            SELECT id, COALESCE(NULLIF(name,''),NULLIF(title,''),'Untitled conversation'), rollout_path
            FROM threads
            WHERE source = 'vscode' AND originator = 'Codex Desktop'
              AND archived = 0 AND attached_thread_parent_id IS NULL AND preview <> ''
            ORDER BY recency_at_ms DESC, id DESC LIMIT 3
            """) { row in
            guard let id = UUID(uuidString: Database.string(row, 0)) else { return }
            let url = URL(fileURLWithPath: Database.string(row, 2))
            var reading: ContextReading?
            if LocalCodex.trustedRollout(url), let stamp = try? LocalCodex.FileStamp(url) {
                if let cached = cache[url], cached.0 == stamp {
                    reading = cached.1
                    currentCache[url] = cached
                } else {
                    do {
                        reading = try LocalCodex.latestContext(url, length: stamp.offset)
                        currentCache[url] = (stamp, reading)
                    } catch {
                        reading = nil
                    }
                }
            }
            result.append(Conversation(id: id, title: Database.string(row, 1), reading: reading))
        }
        cache = currentCache
        return result
    }
}

struct TokenTotals {
    let total: Int64
    let cached: Int64?
    let input: Int64?
    let output: Int64?

    init(_ data: JSON) throws {
        guard let total = integer(data["total_tokens"]) else { throw StorageError.unavailable }
        self.total = total
        cached = integer(data["cached_input_tokens"])
        input = integer(data["input_tokens"])
        output = integer(data["output_tokens"])
    }

    init(_ row: OpaquePointer) {
        func column(_ index: Int32) -> Int64? {
            sqlite3_column_type(row, index) == SQLITE_NULL ? nil : sqlite3_column_int64(row, index)
        }
        total = sqlite3_column_int64(row, 2)
        cached = column(3)
        input = column(4)
        output = column(5)
    }

    static let zero = try! TokenTotals(["total_tokens": 0, "cached_input_tokens": 0, "input_tokens": 0, "output_tokens": 0])

    func bars(since before: TokenTotals) -> [Int64] {
        let delta = total - before.total
        guard let cached, let input, let output, let oldCached = before.cached,
              let oldInput = before.input, let oldOutput = before.output else { return [0, 0, 0, delta] }
        let cacheDelta = cached - oldCached
        let inputDelta = input - oldInput
        let outputDelta = output - oldOutput
        guard cacheDelta >= 0, inputDelta >= cacheDelta, outputDelta >= 0,
              inputDelta <= delta, outputDelta <= delta - inputDelta else { return [0, 0, 0, delta] }
        return [cacheDelta, inputDelta - cacheDelta, outputDelta, delta - inputDelta - outputDelta]
    }
}

struct TokenDay: Identifiable {
    var id: Date { date }
    let date: Date
    var counts: [Int64]
}

actor HistoryStore {
    private let url: URL
    private let root: URL
    private var connection: Database?
    private let timestamp = ISO8601DateFormatter()
    private let seconds = ISO8601DateFormatter()
    private var fileStamps: [URL: LocalCodex.FileStamp] = [:]

    init(url: URL, root: URL = LocalCodex.home) {
        self.url = url
        self.root = root
        timestamp.formatOptions.insert(.withFractionalSeconds)
    }

    private func db() throws -> Database {
        if let connection { return connection }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let db = try Database(url)
        try db.run("PRAGMA journal_mode = WAL")
        try db.run("""
            CREATE TABLE IF NOT EXISTS progress (
              session TEXT PRIMARY KEY, inode INTEGER NOT NULL, offset INTEGER NOT NULL,
              total INTEGER, cached INTEGER, input INTEGER, output INTEGER, anchor TEXT
            )
            """)
        try db.run("""
            CREATE TABLE IF NOT EXISTS token_events (
              session TEXT NOT NULL, time REAL NOT NULL, cumulative INTEGER NOT NULL,
              cached INTEGER NOT NULL, uncached INTEGER NOT NULL, output INTEGER NOT NULL, unclassified INTEGER NOT NULL,
              PRIMARY KEY(session, time, cumulative)
            )
            """)
        try db.run("CREATE INDEX IF NOT EXISTS token_time ON token_events(time)")
        try db.run("CREATE TABLE IF NOT EXISTS snapshots(time REAL PRIMARY KEY, metrics TEXT NOT NULL)")
        connection = db
        return db
    }

    func importSessions() async throws -> Bool {
        let db = try db()
        let fm = FileManager.default
        var incomplete = false
        for directory in ["sessions", "archived_sessions"] {
            let base = root.appending(path: directory)
            guard fm.fileExists(atPath: base.path) else { continue }
            guard let files = fm.enumerator(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles],
                                            errorHandler: { _, _ in false }) else {
                incomplete = true
                continue
            }
            for path in rolloutPaths(files) where path.pathExtension == "jsonl" {
                guard LocalCodex.trustedRollout(path, under: root),
                      let id = UUID(uuidString: String(path.deletingPathExtension().lastPathComponent.suffix(36))) else { continue }
                do {
                    let stamp = try LocalCodex.FileStamp(path)
                    if fileStamps[path] == stamp { continue }
                    try importFile(path, id.uuidString, stamp, db)
                    fileStamps[path] = stamp
                } catch {
                    incomplete = true
                }
                await Task.yield()
            }
        }
        return !incomplete
    }

    private func rolloutPaths(_ files: FileManager.DirectoryEnumerator) -> [URL] {
        files.compactMap { $0 as? URL }
    }

    private func importFile(_ url: URL, _ key: String, _ stamp: LocalCodex.FileStamp, _ db: Database) throws {
        var offset: UInt64 = 0
        var previous = TokenTotals.zero
        var expectedAnchor = ""
        try db.run("SELECT inode,offset,total,cached,input,output,anchor FROM progress WHERE session=?", [key]) { row in
            let position = sqlite3_column_int64(row, 1)
            if sqlite3_column_int64(row, 0) == stamp.inode, position >= 0, UInt64(position) <= stamp.offset {
                offset = UInt64(position)
                previous = TokenTotals(row)
                expectedAnchor = Database.string(row, 6)
            }
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // A fingerprint of the bytes immediately before the cursor also detects many in-place rewrites.
        if offset > 0, try anchor(file, offset) != expectedAnchor {
            offset = 0
            previous = .zero
        }
        try file.seek(toOffset: offset)
        var readOffset = offset
        var buffer = Data()
        let tokenMarker = Data("\"token_count\"".utf8)
        while readOffset < stamp.offset {
            let size = Int(min(256 * 1024, stamp.offset - readOffset))
            guard let chunk = try file.read(upToCount: size), chunk.count == size else { throw StorageError.unavailable }
            readOffset += UInt64(size)
            buffer.append(chunk)
            guard let last = buffer.lastIndex(of: 10) else { continue }
            let complete = buffer.prefix(through: last)
            offset += UInt64(complete.count)
            let cursorAnchor = try anchor(file, offset)
            try file.seek(toOffset: readOffset)
            try db.transaction {
                for line in complete.split(separator: 10) where line.range(of: tokenMarker) != nil {
                    guard let entry = object(Data(line)), entry["type"] as? String == "event_msg",
                          let payload = entry["payload"] as? JSON, payload["type"] as? String == "token_count",
                          let info = payload["info"] as? JSON, let data = info["total_token_usage"] as? JSON,
                          let total = try? TokenTotals(data), let rawDate = entry["timestamp"] as? String,
                          let date = timestamp.date(from: rawDate) ?? seconds.date(from: rawDate) else { continue }
                    if total.total == previous.total { continue }
                    let before = total.total >= previous.total ? previous : .zero
                    let bars = total.bars(since: before)
                    try db.run("INSERT OR IGNORE INTO token_events VALUES(?,?,?,?,?,?,?)",
                               [key, date.timeIntervalSince1970, total.total, bars[0], bars[1], bars[2], bars[3]])
                    previous = total
                }
                try db.run("INSERT OR REPLACE INTO progress VALUES(?,?,?,?,?,?,?,?)",
                           [key, stamp.inode, Int64(offset), previous.total, previous.cached,
                            previous.input, previous.output, cursorAnchor])
            }
            buffer = Data(buffer.suffix(from: buffer.index(after: last)))
        }
    }

    private func anchor(_ file: FileHandle, _ offset: UInt64) throws -> String {
        let size = min(offset, 256)
        try file.seek(toOffset: offset - size)
        let bytes = try file.read(upToCount: Int(size)) ?? Data()
        let fingerprint = bytes.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return String(fingerprint, radix: 16)
    }

    func days(now: Date = .now, calendar: Calendar = .current) throws -> [TokenDay] {
        let day = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -89, to: day),
              let end = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
        var counts: [Date: [Int64]] = [:]
        try db().run("SELECT time,cached,uncached,output,unclassified FROM token_events WHERE time>=? AND time<?",
                     [start.timeIntervalSince1970, end.timeIntervalSince1970]) { row in
            let date = calendar.startOfDay(for: Date(timeIntervalSince1970: sqlite3_column_double(row, 0)))
            var daily = counts[date] ?? [0, 0, 0, 0]
            for i in 0..<daily.count { daily[i] += sqlite3_column_int64(row, Int32(i + 1)) }
            counts[date] = daily
        }
        return (0..<90).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
            .map { TokenDay(date: $0, counts: counts[$0] ?? [0, 0, 0, 0]) }
    }

    func save(_ metrics: AccountMetrics, at time: Date) throws {
        let json = try JSONEncoder().encode(metrics)
        try db().run("INSERT OR REPLACE INTO snapshots VALUES(?,?)",
                     [time.timeIntervalSince1970, String(decoding: json, as: UTF8.self)])
    }

    func snapshots(now: Date = .now) throws -> [AccountSample] {
        var samples: [AccountSample] = []
        try db().run("""
            SELECT time,metrics FROM snapshots
            WHERE time>=? OR time=(SELECT MAX(time) FROM snapshots) ORDER BY time
            """, [now.addingTimeInterval(-40 * 86400).timeIntervalSince1970]) { row in
            let data = Data(Database.string(row, 1).utf8)
            guard let metrics = try? JSONDecoder().decode(AccountMetrics.self, from: data) else { return }
            samples.append(AccountSample(date: Date(timeIntervalSince1970: sqlite3_column_double(row, 0)), metrics: metrics))
        }
        return samples
    }
}
