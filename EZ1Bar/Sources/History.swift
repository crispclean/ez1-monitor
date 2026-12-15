import Foundation
import SQLite3

struct PowerPoint: Sendable, Identifiable {
    let time: Date
    let watts: Int
    let series: String          // "Solar" or "House"
    let segment: Int            // new segment after a gap (Mac asleep), so lines don't bridge it
    var id: String { "\(series)\(time.timeIntervalSince1970)" }
    var line: String { "\(series)-\(segment)" }
}

struct DayTotal: Sendable, Identifiable {
    let day: Date
    let solar: Double           // kWh produced
    let peak: Int               // W, solar
    var grid: GridTotal?        // nil before the P1 Meter was logged
    var id: Date { day }

    /// What the house used, split by source (only with grid data).
    var fromSolar: Double { max(0, solar - (grid?.exported ?? 0)) }
    var used: Double? { grid.map { solar + $0.imported - $0.exported } }
}

struct GridTotal: Sendable {
    let imported: Double
    let exported: Double
    let partial: Bool           // logging started during the day: totals incomplete
}

struct HistorySnapshot: Sendable {
    var today: [PowerPoint] = []          // solar and house consumption, per minute
    var days: [DayTotal] = []
    var lifetime: Double?
    /// Meter totals at the start of today, to compute today's import/export live.
    var gridBaseline: (imported: Double, exported: Double)?
    var isEmpty: Bool { days.isEmpty }
    var hasGrid: Bool { days.contains { $0.grid != nil } }
}

/// Reads the database the `ez1 log` background logger writes
/// (~/.local/share/ez1/history.db). Same day logic as `ez1 history`.
enum History {
    static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/ez1/history.db").path

    static func load(days: Int = 7) async -> HistorySnapshot {
        await Task.detached { read(days: days) }.value
    }

    private static func read(days: Int) -> HistorySnapshot {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return HistorySnapshot()
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        var snapshot = HistorySnapshot()
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)

        for back in stride(from: days - 1, through: 0, by: -1) {
            let start = cal.date(byAdding: .day, value: -back, to: today)!
            let end = cal.date(byAdding: .day, value: 1, to: start)!

            // Solar: (time, watts, lifetime kWh, since-start-up kWh)
            let solar = query(db, """
                SELECT ts, p1 + p2, te1 + te2, e1 + e2 FROM samples
                WHERE ts >= ? AND ts < ? ORDER BY ts
                """, [start, end])
            // Grid: (time, net watts, import kWh, export kWh)
            let grid = query(db, """
                SELECT ts, power_w, import_kwh, export_kwh FROM grid
                WHERE ts >= ? AND ts < ? ORDER BY ts
                """, [start, end])
            guard !solar.isEmpty || !grid.isEmpty else { continue }

            var day = DayTotal(day: start, solar: 0, peak: 0)
            if let last = solar.last {
                // Lifetime total at this morning's inverter start-up (it restarts daily and
                // e1/e2 count from then), unless a reading just before the day is higher.
                let startup = solar.map { $0.2 - $0.3 }.min()!
                let before = query(db, "SELECT ts, 0, te1 + te2, 0 FROM samples WHERE ts < ? ORDER BY ts DESC LIMIT 1",
                                   [start]).first?.2
                day = DayTotal(day: start, solar: max(0, last.2 - max(startup, before ?? startup)),
                               peak: solar.map(\.1).max()!)
            }
            if let last = grid.last {
                let before = query(db, "SELECT ts, 0, import_kwh, export_kwh FROM grid WHERE ts < ? ORDER BY ts DESC LIMIT 1",
                                   [start]).first
                let base = before ?? grid[0]
                day.grid = GridTotal(imported: max(0, last.2 - base.2), exported: max(0, last.3 - base.3),
                                     partial: before == nil && grid[0].0.timeIntervalSince(start) > 900)
                if back == 0 { snapshot.gridBaseline = (base.2, base.3) }
            }
            snapshot.days.append(day)

            if back == 0 {
                snapshot.today = curve(solar: solar, grid: grid)
            }
        }
        snapshot.lifetime = query(db, "SELECT ts, 0, te1 + te2, 0 FROM samples ORDER BY ts DESC LIMIT 1", [])
            .first?.2
        return snapshot
    }

    /// Solar production, and house consumption (solar + net grid) where the meter was logged.
    private static func curve(solar: [Row], grid: [Row]) -> [PowerPoint] {
        var points = segmented(solar.map { ($0.0, $0.1) }, series: "Solar")
        // Both are sampled in the same logger loop; match them by minute.
        var solarByMinute: [Int: Int] = [:]
        for s in solar { solarByMinute[Int(s.0.timeIntervalSince1970) / 60] = s.1 }
        let house = grid.map { g -> (Date, Int) in
            let minute = Int(g.0.timeIntervalSince1970) / 60
            let sun = solarByMinute[minute] ?? solarByMinute[minute - 1] ?? 0  // inverter off at night
            return (g.0, max(0, g.1 + sun))
        }
        points += segmented(house, series: "House")
        return points
    }

    /// Start a new line segment wherever readings are more than 5 minutes apart.
    private static func segmented(_ samples: [(Date, Int)], series: String) -> [PowerPoint] {
        var segment = 0
        var previous: Date?
        return samples.map { time, watts in
            if let previous, time.timeIntervalSince(previous) > 300 { segment += 1 }
            previous = time
            return PowerPoint(time: time, watts: watts, series: series, segment: segment)
        }
    }

    typealias Row = (Date, Int, Double, Double)

    private static func query(_ db: OpaquePointer?, _ sql: String, _ dates: [Date]) -> [Row] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }  // e.g. no grid table yet
        defer { sqlite3_finalize(stmt) }
        for (i, date) in dates.enumerated() {
            sqlite3_bind_int64(stmt, Int32(i + 1), Int64(date.timeIntervalSince1970))
        }
        var rows: [Row] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 0))),
                         Int(sqlite3_column_int64(stmt, 1)),
                         sqlite3_column_double(stmt, 2),
                         sqlite3_column_double(stmt, 3)))
        }
        return rows
    }
}
