import Foundation
import SQLite3
import CryptoKit

public struct SiteMetric: Sendable, Identifiable {
    public let id: String
    public var values: [Double]
    public var last: Double
    public var score = 0.0
    public var rank = 0

    public static func ranked(_ rows: [SiteMetric], by mode: Int, now: Double, browser: Set<String>) -> [SiteMetric] {
        guard (0...5).contains(mode) else { return [] }
        let peaks = (0..<4).map { i in max(1, rows.map { log1p($0.values[i]) }.max() ?? 0) }
        var output = rows.compactMap { row -> SiteMetric? in
            var result = row
            let recent = exp(-max(0, now - row.last) / 604800)
            let weights = browser.contains(row.id) ? [30.0,25,0,0,10] : [30.0,25,20,15,10]
            let metrics = (0..<4).map { log1p(row.values[$0]) / peaks[$0] } + [recent]
            let total = zip(weights, metrics).reduce(0.0) { $0 + $1.0 * $1.1 }
            result.score = mode == 0 ? total * 100 / weights.reduce(0,+) : (mode == 5 ? recent : row.values[mode-1])
            return result.score > 0 ? result : nil
        }
        output.sort { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
        var rank = 0
        for i in output.indices {
            if i == 0 || output[i].score != output[i-1].score { rank = i+1 }
            output[i].rank = rank
        }
        return output
    }
}

public actor PersonalSites {
    public static let shared = PersonalSites()
    private var db: OpaquePointer?
    private var allowed = false
    private var epoch = UUID()
    private var lease: UUID?
    private var started = 0.0
    private let root: URL?
    init(root: URL? = nil) { self.root = root }
    deinit { sqlite3_close(db) }
    private var windows = [UUID:(UInt64,Bool,Bool)]()
    public func window(_ id:UUID, revision:UInt64, active:Bool, restricted:Bool) {
        guard revision > (windows[id]?.0 ?? 0) else { return }
        windows[id] = (revision,active,restricted)
        configure(windows.values.contains { $0.1 } && !windows.values.contains { $0.2 })
    }
    func configure(_ active: Bool) {
        guard allowed != active else { return }
        if !active { lease = nil }
        allowed = active
        epoch = UUID()
    }
    public func ticket() -> UUID? { allowed ? epoch : nil }
    private func execute(_ sql: String, _ args: [String] = [], read: (OpaquePointer) -> Void = { _ in }) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK, let stmt else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_finalize(stmt) }
        for (i,v) in args.enumerated() {
            guard sqlite3_bind_text(stmt,Int32(i+1),v,-1,unsafeBitCast(-1,to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: read(stmt)
            case SQLITE_DONE: return
            default: throw CocoaError(.fileWriteUnknown)
            }
        }
    }
    private func open() throws {
        guard db == nil else { return }
        var dir = try (root ?? FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)).appendingPathComponent("PersonalSites")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try dir.setResourceValues(options)
        do {
            guard sqlite3_open(dir.appendingPathComponent("activity.sqlite").path,&db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            try execute("PRAGMA secure_delete=ON")
            try execute("CREATE TABLE IF NOT EXISTS usage(day INTEGER, site TEXT, visits INTEGER, seconds REAL, stars INTEGER, downloads INTEGER, last REAL, PRIMARY KEY(day,site))")
            try execute("CREATE TABLE IF NOT EXISTS events(token TEXT PRIMARY KEY)")
        } catch { sqlite3_close(db); db = nil; throw error }
    }
    public func clear() throws {
        epoch = UUID()
        lease = nil
        try open()
        try execute("BEGIN")
        do {
            try execute("DELETE FROM usage")
            try execute("DELETE FROM events")
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func begin(_ token: UUID) -> Bool {
        guard allowed, !Task.isCancelled else { return false }
        lease = token
        started = ProcessInfo.processInfo.systemUptime
        return true
    }
    public func flush(_ token: UUID, site: String, end: Bool) {
        guard lease == token, allowed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - started
        if end { lease = nil }
        guard elapsed >= 2 else { return }
        started = now
        try? record(site, seconds:min(31,elapsed), ticket:epoch)
    }
    func record(_ site: String, seconds: Double = 0, work: String? = nil, download: Bool = false, ticket: UUID?, date: Date = Date()) throws {
        guard allowed, ticket == epoch, !site.isEmpty, site.count <= 256,
              !site.contains("/"), !site.contains("?"), work != nil || seconds >= 2 else { return }
        try open()
        let day = Int(Calendar.current.startOfDay(for:date).timeIntervalSince1970)
        let now = date.timeIntervalSince1970
        try execute("BEGIN")
        do {
            if let work {
                let data = try JSONEncoder().encode([site,work,download ? "download":"favorite"])
                try execute("INSERT OR IGNORE INTO events VALUES(?)",[Data(SHA256.hash(data:data)).base64EncodedString()])
                if sqlite3_changes(db) == 0 { try execute("ROLLBACK"); return }
            }
            try execute("""
            INSERT INTO usage VALUES(?,?,?,?,?,?,?)
            ON CONFLICT(day,site) DO UPDATE SET
              visits=visits+CASE WHEN excluded.visits=1 AND (visits=0 OR excluded.last-last>=60) THEN 1 ELSE 0 END,
              seconds=seconds+excluded.seconds, stars=stars+excluded.stars,
              downloads=downloads+excluded.downloads, last=max(last,excluded.last)
            """,[String(day),site,seconds>0 ? "1":"0",String(seconds),work != nil && !download ? "1":"0",download ? "1":"0",String(now)])
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func rows(days: Int, previous: Bool = false, date: Date = Date()) throws -> [SiteMetric] {
        guard allowed, days >= 0, days <= 90, !(days == 0 && previous) else { return [] }
        try open()
        let cal = Calendar.current
        let offset = previous ? days : 0
        func boundary(_ n: Int) -> String { String(Int((cal.date(byAdding:.day,value:n,to:cal.startOfDay(for:date)) ?? date).timeIntervalSince1970)) }
        var rows = [SiteMetric]()
        try execute("SELECT site,sum(visits),sum(seconds),sum(stars),sum(downloads),max(last),count(*) FROM usage WHERE day>=? AND day<? GROUP BY site",[days == 0 ? "0":boundary(1-days-offset),boundary(1-offset)]) { stmt in
            rows.append(SiteMetric(id:String(cString:sqlite3_column_text(stmt,0)),values:[1,2,3,4,6].map { sqlite3_column_double(stmt,Int32($0)) },last:sqlite3_column_double(stmt,5)))
        }
        return rows
    }
}
