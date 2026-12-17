import Foundation
import Testing
@testable import WattCore

@Suite struct PeriodsTests {
    let calendar = Calendar.current

    func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    /// A meter read every hour from 1 November: 0.05 kWh an hour in November, 0.1 in December.
    func meter(until end: Date) throws -> (History, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try Database(path: dir.appendingPathComponent("h.db"), readOnly: false)
        var t = date(11, 1), counter = 0.0
        while t <= end {
            counter += calendar.component(.month, from: t) == 12 ? 0.1 : 0.05
            db.insert(Reading(time: t, power: 100, energyIn: counter, energyOut: 0), device: "p1", role: .grid)
            t = t.addingTimeInterval(3600)
        }
        return (History(db), dir)
    }

    @Test func monthComparesWithTheSameDaysLastMonth() throws {
        let now = date(12, 17, 12, 30)
        let (history, dir) = try meter(until: date(12, 17, 12))
        defer { try? FileManager.default.removeItem(at: dir) }
        var cache = DayCache()
        let r = cache.report(.month, history: history, prices: nil, market: nil, now: now, calendar: calendar)
        #expect(r.start == date(12, 1) && r.end == calendar.date(byAdding: .month, value: 1, to: date(12, 1))!)
        #expect(r.bars.count == 17)
        // 16 full days at 2.4 kWh, and today until 12:00 (13 readings after last night's).
        #expect(abs(r.total!.imported! - (16 * 2.4 + 1.3)) < 1e-6)
        // 1–17 November: the first day misses its first hour (nothing before it).
        #expect(r.previousStart == date(11, 1) && r.previousEnd == date(11, 18))
        #expect(abs(r.previous!.imported! - (23 + 16 * 24) * 0.05) < 1e-6)
        #expect(abs(r.change(\.imported)! - (39.7 / 20.35 - 1)) < 1e-6)
    }

    @Test func weekAndYear() throws {
        let now = date(12, 17, 12, 30)
        let (history, dir) = try meter(until: date(12, 17, 12))
        defer { try? FileManager.default.removeItem(at: dir) }
        var cache = DayCache()
        let week = cache.report(.week, history: history, prices: nil, market: nil, now: now, calendar: calendar)
        #expect(week.bars.map(\.start).first == date(12, 11) && week.bars.count == 7)
        #expect(abs(week.previous!.imported! - 7 * 2.4) < 1e-6)

        let year = cache.report(.year, history: history, prices: nil, market: nil, now: now, calendar: calendar)
        #expect(year.bars.map(\.start) == [date(11, 1), date(12, 1)])
        #expect(abs(year.bars[0].imported! - (30 * 24 - 1) * 0.05) < 1e-6)
        #expect(year.previous == nil)   // 2025 wasn't recorded
    }

    @Test func pastDaysAreKeptTodayIsNot() throws {
        let (history, dir) = try meter(until: date(12, 17, 12))
        defer { try? FileManager.default.removeItem(at: dir) }
        var cache = DayCache()
        let first = cache.report(.week, history: history, prices: nil, market: nil, now: date(12, 17, 12, 30), calendar: calendar)
        history.db.insert(Reading(time: date(12, 17, 12, 40), power: 100, energyIn: 1000, energyOut: 0), device: "p1", role: .grid)
        let again = cache.report(.week, history: history, prices: nil, market: nil, now: date(12, 17, 12, 45), calendar: calendar)
        #expect(again.days.dropLast().map(\.imported) == first.days.dropLast().map(\.imported))
        #expect(again.days.last!.imported! > first.days.last!.imported! + 100)
    }

    @Test func useOnlyCountsDaysWithAMeter() {
        let solarOnly = Summary(start: date(12, 1), flows: [.solar: Flow(input: 2)])
        let metered = Summary(start: date(12, 2), flows: [.solar: Flow(input: 1), .grid: Flow(input: 3, output: 0.5)])
        let total = Summary.combined([solarOnly, metered], start: date(12, 1))!
        #expect(total.solar == 3)
        #expect(total.used == 3.5)            // 1 + 3 − 0.5, not counting the first day's solar
        #expect(total.fromOwn == 0.5)
    }
}
