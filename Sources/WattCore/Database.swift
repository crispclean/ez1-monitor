import Foundation
import SQLite3

/// One stored reading (a row of the `readings` table).
public struct Row: Sendable {
    public let time: Date
    public let power: Double
    public let energyIn: Double?
    public let energyOut: Double?
    public let energyInAtDayStart: Double?
    public let stateOfCharge: Double?

    public init(time: Date, power: Double, energyIn: Double? = nil, energyOut: Double? = nil,
                energyInAtDayStart: Double? = nil, stateOfCharge: Double? = nil) {
        self.time = time
        self.power = power
        self.energyIn = energyIn
        self.energyOut = energyOut
        self.energyInAtDayStart = energyInAtDayStart
        self.stateOfCharge = stateOfCharge
    }
}

/// The history the logger writes: every device's readings in one table.
public final class Database {
    private var db: OpaquePointer?

    /// Opening for writing creates the database, converting ez1-monitor's history
    /// (~/.local/share/ez1/history.db) the first time.
    public init(path: URL = Paths.database, readOnly: Bool = true) throws {
        let fm = FileManager.default
        let isNew = !fm.fileExists(atPath: path.path)
        if readOnly && isNew {
            throw DeviceError("no history yet at \(path.path). Start recording with `wattbar service install`.")
        }
        if !readOnly {
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(path.path, &db, flags, nil) == SQLITE_OK else {
            defer { sqlite3_close(db) }
            throw DeviceError("cannot open \(path.path): \(String(cString: sqlite3_errmsg(db)))")
        }
        sqlite3_busy_timeout(db, 3000)
        if !readOnly {
            try exec("""
                CREATE TABLE IF NOT EXISTS readings (
                    ts          INTEGER NOT NULL,   -- unix time
                    device      TEXT    NOT NULL,   -- name from the config
                    role        TEXT    NOT NULL,   -- solar | grid | battery
                    power_w     REAL,
                    energy_in   REAL,               -- kWh counters, see Reading
                    energy_out  REAL,
                    in_at_start REAL,
                    soc         REAL,
                    PRIMARY KEY (device, ts)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS readings_ts ON readings (ts);
                """)
            if isNew && path == Paths.database && fm.fileExists(atPath: Paths.legacyDatabase.path) {
                try importLegacy(from: Paths.legacyDatabase, config: Config.load())
            }
        }
    }

    deinit { sqlite3_close(db) }

    // MARK: Writing

    public func insert(_ reading: Reading, device: String, role: Role) {
        let sql = "INSERT OR REPLACE INTO readings VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
        _ = run(sql, [.int(Int64(reading.time.timeIntervalSince1970)), .text(device), .text(role.rawValue),
                      .double(reading.power), .double(reading.energyIn), .double(reading.energyOut),
                      .double(reading.energyInAtDayStart), .double(reading.stateOfCharge)])
    }

    public func renameDevice(_ old: String, to new: String) throws {
        guard run("UPDATE OR REPLACE readings SET device = ? WHERE device = ?", [.text(new), .text(old)]) else {
            throw DeviceError("could not rename \(old)'s history: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    /// ez1-monitor stored the inverter in `samples` and the P1 Meter in `grid`.
    func importLegacy(from url: URL, config: Config) throws {
        let solar = config.devices.first { $0.kind == APsystemsEZ1.kind }?.name ?? "ez1"
        let grid = config.devices.first { $0.kind == HomeWizardP1.kind }?.name ?? "p1"
        try exec("ATTACH DATABASE '\(url.path.replacingOccurrences(of: "'", with: "''"))' AS legacy")
        defer { try? exec("DETACH DATABASE legacy") }
        let tables = Set(query("SELECT name FROM legacy.sqlite_master WHERE type = 'table'", []) { stmt in
            String(cString: sqlite3_column_text(stmt, 0))
        })
        try exec("BEGIN")
        if tables.contains("samples") {
            _ = run("""
                INSERT OR IGNORE INTO readings
                SELECT ts, ?, 'solar', p1 + p2, te1 + te2, NULL, (te1 + te2) - (e1 + e2), NULL FROM legacy.samples
                """, [.text(solar)])
        }
        if tables.contains("grid") {
            _ = run("""
                INSERT OR IGNORE INTO readings
                SELECT ts, ?, 'grid', power_w, import_kwh, export_kwh, NULL, NULL FROM legacy.grid
                """, [.text(grid)])
        }
        try exec("COMMIT")
    }

    // MARK: Reading

    /// Devices that have history, with the role they were recorded under.
    public func devices() -> [(name: String, role: Role)] {
        query("SELECT DISTINCT device, role FROM readings ORDER BY device", []) { stmt in
            (String(cString: sqlite3_column_text(stmt, 0)),
             Role(rawValue: String(cString: sqlite3_column_text(stmt, 1))) ?? .solar)
        }
    }

    public func rows(device: String, from start: Date, to end: Date) -> [Row] {
        query("""
            SELECT ts, power_w, energy_in, energy_out, in_at_start, soc FROM readings
            WHERE device = ? AND ts >= ? AND ts < ? ORDER BY ts
            """, [.text(device), .int(Int64(start.timeIntervalSince1970)), .int(Int64(end.timeIntervalSince1970))],
              Self.row)
    }

    public func last(device: String, before date: Date) -> Row? {
        query("""
            SELECT ts, power_w, energy_in, energy_out, in_at_start, soc FROM readings
            WHERE device = ? AND ts < ? ORDER BY ts DESC LIMIT 1
            """, [.text(device), .int(Int64(date.timeIntervalSince1970))], Self.row).first
    }

    public func firstReading() -> Date? {
        query("SELECT MIN(ts) FROM readings", []) { stmt in
            sqlite3_column_type(stmt, 0) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)))
        }.first ?? nil
    }

    public func stats() -> [(device: String, count: Int, last: Date)] {
        query("SELECT device, COUNT(*), MAX(ts) FROM readings GROUP BY device ORDER BY device", []) { stmt in
            (String(cString: sqlite3_column_text(stmt, 0)), Int(sqlite3_column_int64(stmt, 1)),
             Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 2))))
        }
    }

    /// Every reading, oldest first, for CSV export.
    public func forEach(_ body: (String, Role, Row) -> Void) {
        let rows = query("""
            SELECT ts, power_w, energy_in, energy_out, in_at_start, soc, device, role FROM readings ORDER BY ts, device
            """, []) { stmt in
            (String(cString: sqlite3_column_text(stmt, 6)),
             Role(rawValue: String(cString: sqlite3_column_text(stmt, 7))) ?? .solar, Self.row(stmt))
        }
        for (device, role, row) in rows { body(device, role, row) }
    }

    // MARK: SQLite plumbing

    private enum Value {
        case int(Int64), double(Double?), text(String)
    }

    private static func row(_ stmt: OpaquePointer) -> Row {
        func optional(_ i: Int32) -> Double? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i)
        }
        return Row(time: Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0))),
                   power: sqlite3_column_double(stmt, 1),
                   energyIn: optional(2), energyOut: optional(3),
                   energyInAtDayStart: optional(4), stateOfCharge: optional(5))
    }

    private func exec(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            defer { sqlite3_free(error) }
            throw DeviceError(error.map { String(cString: $0) } ?? "SQLite error")
        }
    }

    private func prepare(_ sql: String, _ values: [Value]) -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(stmt, index, v)
            case .double(let v?): sqlite3_bind_double(stmt, index, v)
            case .double(nil): sqlite3_bind_null(stmt, index)
            case .text(let v): sqlite3_bind_text(stmt, index, v, -1, transient)
            }
        }
        return stmt
    }

    private func run(_ sql: String, _ values: [Value]) -> Bool {
        guard let stmt = prepare(sql, values) else { return false }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func query<T>(_ sql: String, _ values: [Value], _ map: (OpaquePointer) -> T) -> [T] {
        guard let stmt = prepare(sql, values) else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(map(stmt)) }
        return out
    }
}
