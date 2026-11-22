import Foundation
import GRDB
import SiliconScopeShared

/// One bucketed point for the history charts.
public struct SeriesPoint: Sendable, Identifiable {
    public var id: Date { time }
    public var time: Date
    public var cpu: Double
    public var cpuP: Double
    public var cpuE: Double
    public var gpu: Double?
    public var memUsed: Double       // bytes
    public var memTotal: Double
    public var memCompressed: Double
    public var swapUsed: Double
    public var pressure: Int         // worst level in the bucket
    public var cpuW: Double?
    public var gpuW: Double?
    public var aneW: Double?
    public var dramW: Double?
    public var sysW: Double?

    /// System power if recorded, else the sum of recorded rails.
    public var totalW: Double? {
        if let sysW { return sysW }
        let rails = [cpuW, gpuW, aneW, dramW].compactMap { $0 }
        return rails.isEmpty ? nil : rails.reduce(0, +)
    }
}

/// Aggregated per-process usage over a time range.
public struct ProcessSummary: Sendable, Identifiable {
    public var id: Int64
    public var name: String
    public var bundleID: String?
    public var averageCPU: Double      // % of one core, averaged over the whole range
    public var peakMemory: UInt64
    public var energyWh: Double
    public var averageGPU: Double?     // 0…1
    public var averageWakeups: Double
}

/// SQLite-backed 30-day performance history (GRDB, WAL mode).
public final class HistoryStore: @unchecked Sendable {
    public static let retention: TimeInterval = 30 * 24 * 3600
    /// Seconds represented by one persisted process sample (used to integrate energy).
    public static let processPersistInterval: Double = 10

    private let pool: DatabasePool
    private var processIDs: [String: Int64] = [:]   // "name\u{1}bundle" → id; touched on writer queue only
    private let cacheLock = NSLock()

    public let url: URL

    public init(url: URL = SharedPaths.database) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        pool = try DatabasePool(path: url.path)
        // Incremental auto-vacuum lets hourly pruning return space to disk. It is a database-level
        // setting, applied once on the writer connection (reader connections are read-only).
        try pool.writeWithoutTransaction { db in
            if try Int.fetchOne(db, sql: "PRAGMA auto_vacuum") != 2 {
                try db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
                try db.execute(sql: "VACUUM")
            }
        }
        try Self.migrator.migrate(pool)
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE system_sample (
                  ts INTEGER PRIMARY KEY,
                  cpu REAL, cpu_p REAL, cpu_e REAL, gpu REAL,
                  mem_used INTEGER, mem_total INTEGER, mem_compressed INTEGER, swap_used INTEGER,
                  pressure INTEGER,
                  cpu_w REAL, gpu_w REAL, ane_w REAL, dram_w REAL,
                  thermal INTEGER
                ) WITHOUT ROWID;

                CREATE TABLE process (
                  id INTEGER PRIMARY KEY,
                  name TEXT NOT NULL,
                  bundle_id TEXT NOT NULL DEFAULT '',
                  UNIQUE(name, bundle_id)
                );

                CREATE TABLE process_sample (
                  ts INTEGER NOT NULL,
                  process_id INTEGER NOT NULL REFERENCES process(id),
                  pid INTEGER NOT NULL,
                  cpu REAL, mem INTEGER, power_w REAL, gpu REAL, wakeups REAL,
                  PRIMARY KEY (ts, process_id, pid)
                ) WITHOUT ROWID;
                CREATE INDEX process_sample_proc ON process_sample(process_id, ts);
                """)
        }
        migrator.registerMigration("v2-system-power") { db in
            try db.execute(sql: "ALTER TABLE system_sample ADD COLUMN sys_w REAL")
        }
        return migrator
    }

    // MARK: Writes

    public func insert(_ s: SystemSample) throws {
        try pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO system_sample
                (ts, cpu, cpu_p, cpu_e, gpu, mem_used, mem_total, mem_compressed, swap_used, pressure,
                 cpu_w, gpu_w, ane_w, dram_w, thermal, sys_w)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, arguments: [
                    Int64(s.timestamp.timeIntervalSince1970), s.cpu.total, s.cpu.performance, s.cpu.efficiency, s.gpu,
                    Int64(s.memory.used), Int64(s.memory.total), Int64(s.memory.compressed), Int64(s.memory.swapUsed),
                    s.memory.pressure.rawValue,
                    s.power?.cpu, s.power?.gpu, s.power?.ane, s.power?.dram,
                    s.thermal.rawValue, s.power?.system,
                ])
        }
    }

    public func insert(_ processes: [ProcessSample], at date: Date) throws {
        let ts = Int64(date.timeIntervalSince1970)
        try pool.write { db in
            for p in processes {
                let pid = try processID(db, name: p.name, bundleID: p.bundleID)
                try db.execute(sql: """
                    INSERT OR REPLACE INTO process_sample (ts, process_id, pid, cpu, mem, power_w, gpu, wakeups)
                    VALUES (?,?,?,?,?,?,?,?)
                    """, arguments: [ts, pid, p.pid, p.cpu, Int64(p.memory), p.powerWatts, p.gpu, p.wakeupsPerSecond])
            }
        }
    }

    private func processID(_ db: Database, name: String, bundleID: String?) throws -> Int64 {
        let key = name + "\u{1}" + (bundleID ?? "")
        cacheLock.lock(); let cached = processIDs[key]; cacheLock.unlock()
        if let cached { return cached }
        try db.execute(sql: "INSERT OR IGNORE INTO process (name, bundle_id) VALUES (?, ?)",
                       arguments: [name, bundleID ?? ""])
        let id = try Int64.fetchOne(db, sql: "SELECT id FROM process WHERE name = ? AND bundle_id = ?",
                                    arguments: [name, bundleID ?? ""]) ?? 0
        cacheLock.lock(); processIDs[key] = id; cacheLock.unlock()
        return id
    }

    /// Deletes rows older than the retention window and reclaims space.
    public func prune(now: Date = Date()) throws {
        let cutoff = Int64(now.timeIntervalSince1970 - Self.retention)
        try pool.write { db in
            try db.execute(sql: "DELETE FROM system_sample WHERE ts < ?", arguments: [cutoff])
            try db.execute(sql: "DELETE FROM process_sample WHERE ts < ?", arguments: [cutoff])
        }
        try pool.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA incremental_vacuum")
        }
    }

    public func deleteAll() throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM process_sample; DELETE FROM system_sample; DELETE FROM process;")
        }
        cacheLock.lock(); processIDs.removeAll(); cacheLock.unlock()
        try pool.writeWithoutTransaction { db in try db.execute(sql: "VACUUM") }
    }

    // MARK: Reads

    /// System metrics between `from` and `to`, bucketed to at most `maxPoints` points.
    public func series(from: Date, to: Date, maxPoints: Int = 720) throws -> [SeriesPoint] {
        let start = Int64(from.timeIntervalSince1970), end = Int64(to.timeIntervalSince1970)
        let bucket = max(2, (end - start) / Int64(max(1, maxPoints)))
        return try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT (ts / ?) * ? AS t,
                       AVG(cpu) cpu, AVG(cpu_p) cpu_p, AVG(cpu_e) cpu_e, AVG(gpu) gpu,
                       AVG(mem_used) mem_used, MAX(mem_total) mem_total, AVG(mem_compressed) mem_compressed,
                       AVG(swap_used) swap_used, MAX(pressure) pressure,
                       AVG(cpu_w) cpu_w, AVG(gpu_w) gpu_w, AVG(ane_w) ane_w, AVG(dram_w) dram_w, AVG(sys_w) sys_w
                FROM system_sample WHERE ts BETWEEN ? AND ?
                GROUP BY t ORDER BY t
                """, arguments: [bucket, bucket, start, end]).map { row in
                SeriesPoint(
                    time: Date(timeIntervalSince1970: TimeInterval(row["t"] as Int64)),
                    cpu: row["cpu"] ?? 0, cpuP: row["cpu_p"] ?? 0, cpuE: row["cpu_e"] ?? 0, gpu: row["gpu"],
                    memUsed: row["mem_used"] ?? 0, memTotal: row["mem_total"] ?? 0,
                    memCompressed: row["mem_compressed"] ?? 0, swapUsed: row["swap_used"] ?? 0,
                    pressure: row["pressure"] ?? 1,
                    cpuW: row["cpu_w"], gpuW: row["gpu_w"], aneW: row["ane_w"], dramW: row["dram_w"], sysW: row["sys_w"])
            }
        }
    }

    /// Per-process usage aggregated over a range, sorted by average CPU.
    public func processSummaries(from: Date, to: Date, limit: Int = 50) throws -> [ProcessSummary] {
        let start = Int64(from.timeIntervalSince1970), end = Int64(to.timeIntervalSince1970)
        return try pool.read { db in
            let ticks = try Double.fetchOne(db, sql: "SELECT COUNT(DISTINCT ts) FROM process_sample WHERE ts BETWEEN ? AND ?",
                                            arguments: [start, end]) ?? 0
            guard ticks > 0 else { return [] }
            return try Row.fetchAll(db, sql: """
                SELECT p.id, p.name, p.bundle_id,
                       SUM(s.cpu) / ? AS avg_cpu,
                       MAX(s.mem) AS peak_mem,
                       SUM(s.power_w) * ? / 3600.0 AS energy_wh,
                       SUM(s.gpu) / ? AS avg_gpu,
                       SUM(s.wakeups) / ? AS avg_wakeups
                FROM process_sample s JOIN process p ON p.id = s.process_id
                WHERE s.ts BETWEEN ? AND ?
                GROUP BY p.id ORDER BY avg_cpu DESC LIMIT ?
                """, arguments: [ticks, Self.processPersistInterval, ticks, ticks, start, end, limit]).map { row in
                let bundle: String = row["bundle_id"] ?? ""
                return ProcessSummary(
                    id: row["id"], name: row["name"], bundleID: bundle.isEmpty ? nil : bundle,
                    averageCPU: row["avg_cpu"] ?? 0, peakMemory: UInt64(max(0, row["peak_mem"] as Int64? ?? 0)),
                    energyWh: row["energy_wh"] ?? 0, averageGPU: row["avg_gpu"],
                    averageWakeups: row["avg_wakeups"] ?? 0)
            }
        }
    }

    /// Writes raw system samples in a range as CSV.
    public func exportCSV(from: Date, to: Date, to file: URL) throws {
        let start = Int64(from.timeIntervalSince1970), end = Int64(to.timeIntervalSince1970)
        var csv = "timestamp,cpu,cpu_p,cpu_e,gpu,mem_used,mem_total,mem_compressed,swap_used,pressure,cpu_w,gpu_w,ane_w,dram_w,thermal,sys_w\n"
        let iso = ISO8601DateFormatter()
        try pool.read { db in
            let rows = try Row.fetchCursor(db, sql: "SELECT * FROM system_sample WHERE ts BETWEEN ? AND ? ORDER BY ts",
                                           arguments: [start, end])
            while let row = try rows.next() {
                func v(_ key: String) -> String { (row[key] as DatabaseValue).isNull ? "" : "\(row[key] as DatabaseValue)" }
                let ts = iso.string(from: Date(timeIntervalSince1970: TimeInterval(row["ts"] as Int64)))
                csv += [ts, v("cpu"), v("cpu_p"), v("cpu_e"), v("gpu"), v("mem_used"), v("mem_total"),
                        v("mem_compressed"), v("swap_used"), v("pressure"), v("cpu_w"), v("gpu_w"),
                        v("ane_w"), v("dram_w"), v("thermal"), v("sys_w")].joined(separator: ",") + "\n"
            }
        }
        try csv.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Database file size including WAL.
    public func fileSize() -> UInt64 {
        [url.path, url.path + "-wal", url.path + "-shm"].reduce(0) { total, path in
            total + ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0)
        }
    }
}
