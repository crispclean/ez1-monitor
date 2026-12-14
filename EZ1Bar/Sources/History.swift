import Foundation
import SQLite3

struct Sample: Sendable, Identifiable {
    let time: Date
    let watts: Int
    var id: Date { time }
}

struct DayTotal: Sendable, Identifiable {
    let day: Date
    let kWh: Double
    let peak: Int
    var id: Date { day }
}

struct HistorySnapshot: Sendable {
    var today: [Sample] = []
    var days: [DayTotal] = []
    var lifetime: Double?
    var isEmpty: Bool { days.isEmpty }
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
            let rows = query(db, """
                SELECT ts, p1 + p2, te1 + te2, e1 + e2 FROM samples
                WHERE ts >= ? AND ts < ? ORDER BY ts
                """, [start, end])
            guard let last = rows.last else { continue }

            // Lifetime total at this morning's inverter start-up (it restarts daily and
            // e1/e2 count from then), unless a reading just before the day is higher.
            let startup = rows.map { $0.2 - $0.3 }.min()!
            let before = query(db, "SELECT ts, 0, te1 + te2, 0 FROM samples WHERE ts < ? ORDER BY ts DESC LIMIT 1",
                               [start]).first?.2
            let baseline = max(startup, before ?? startup)

            snapshot.days.append(DayTotal(day: start, kWh: max(0, last.2 - baseline),
                                          peak: rows.map(\.1).max()!))
            if back == 0 {
                snapshot.today = rows.map { Sample(time: $0.0, watts: $0.1) }
            }
        }
        snapshot.lifetime = query(db, "SELECT ts, 0, te1 + te2, 0 FROM samples ORDER BY ts DESC LIMIT 1", [])
            .first?.2
        return snapshot
    }

    /// Rows of (time, watts, lifetime kWh, since-start-up kWh).
    private static func query(_ db: OpaquePointer?, _ sql: String, _ dates: [Date]) -> [(Date, Int, Double, Double)] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        for (i, date) in dates.enumerated() {
            sqlite3_bind_int64(stmt, Int32(i + 1), Int64(date.timeIntervalSince1970))
        }
        var rows: [(Date, Int, Double, Double)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 0))),
                         Int(sqlite3_column_int64(stmt, 1)),
                         sqlite3_column_double(stmt, 2),
                         sqlite3_column_double(stmt, 3)))
        }
        return rows
    }
}
