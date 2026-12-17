import Foundation
import Testing
@testable import WattCore

@Suite struct MarketTests {
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return c
    }

    func time(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func formulaOnTheMarketPrice() {
        let export = Rate.market(factor: 0.94, add: -11.33, extra: 0)
        #expect(abs(export.price(spot: 100)! - 0.08267) < 1e-9)        // (0.94 × 100 − 11.33) / 1000
        let imp = Rate.market(factor: 1, add: 12, extra: 0.15)
        #expect(abs(imp.price(spot: 186.6)! - 0.3486) < 1e-9)
        #expect(imp.price(spot: nil) == nil)
        #expect(Rate.fixed(0.30).price(spot: nil) == 0.30)
        #expect(export.summary(market: "Belpex") == "Belpex × 0.94 − 11.33 €/MWh")
        #expect(imp.summary(market: "Belpex") == "Belpex × 1 + 12.00 €/MWh + €0.15/kWh")
    }

    @Test func configKeepsOldFixedPricesAndReadsFormulas() throws {
        let old = try JSONDecoder().decode(Prices.self, from: Data(#"{"import": 0.3, "export": 0.04, "capacity": 53}"#.utf8))
        #expect(old == Prices(importPrice: 0.3, exportPrice: 0.04, capacityPrice: 53))
        #expect(old.billing == .quarter && old.zone == "BE" && !old.usesMarket)

        let json = #"{"import": {"factor": 1, "add": 12, "extra": 0.15}, "export": {"factor": 0.94, "add": -11.33}, "billing": "month"}"#
        let formula = try JSONDecoder().decode(Prices.self, from: Data(json.utf8))
        #expect(formula.importRate == .market(factor: 1, add: 12, extra: 0.15))
        #expect(formula.exportRate == .market(factor: 0.94, add: -11.33, extra: 0))
        #expect(formula.billing == .month && formula.usesMarket)
        let again = try JSONDecoder().decode(Prices.self, from: JSONEncoder().encode(formula))
        #expect(again == formula)
        // Fixed prices are written as before: no billing, no zone.
        let fixed = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(!fixed.contains("billing") && !fixed.contains("zone"))
    }

    @Test func energyChartsAnswer() throws {
        let json = #"{"license_info": "CC BY 4.0", "unix_seconds": [1765926000, 1765926900, 1765927800], "price": [122.15, null, -5.2], "unit": "EUR / MWh"}"#
        let prices = try #require(SpotPrices.parse(Data(json.utf8)))
        #expect(prices == [1765926000: 122.15, 1765927800: -5.2])
        #expect(SpotPrices.parse(Data("no content available".utf8)) == nil)
    }

    func market(_ values: [Double], from start: Date) -> SpotPrices {
        var p: [Int: Double] = [:]
        for (i, v) in values.enumerated() { p[Int(start.timeIntervalSince1970) + i * 900] = v }
        return SpotPrices(zone: "BE", prices: p)
    }

    @Test func pricesByQuarterAndHour() {
        let m = market([100, 200, 300, 400], from: time(17, 10))
        #expect(m.price(at: time(17, 10, 20)) == 200)
        #expect(m.average(from: time(17, 10), to: time(17, 11)) == 250)
        let hourly = SpotPrices(zone: "BE", prices: [Int(time(17, 10).timeIntervalSince1970): 90])
        #expect(hourly.price(at: time(17, 10, 45)) == 90)      // hourly data: the hour's price
        #expect(m.hasDay(time(17, 0), calendar: calendar) == false)
    }

    @Test func cheapestTwoHoursAndNegativeExport() throws {
        // From 10:00: 2 h at 200, then 2 h at 50, then 1 h at −20 (sunny afternoon), then 300.
        let values = Array(repeating: 200.0, count: 8) + Array(repeating: 50, count: 8)
            + Array(repeating: -20, count: 4) + Array(repeating: 300, count: 8)
        let m = market(values, from: time(17, 10))
        let rate = Rate.market(factor: 1, add: 0, extra: 0.15)
        let w = try #require(m.cheapest(hours: 2, from: time(17, 10, 5), rate: rate))
        #expect(w.start == time(17, 13) && w.end == time(17, 15))   // 13:00–15:00: two hours at 50 then −20 average lower
        #expect(abs(w.price - (0.15 + (4 * 0.05 + 4 * -0.02) / 8)) < 1e-9)
        let export = Rate.market(factor: 0.94, add: -11.33, extra: 0)
        let n = try #require(m.negative(from: time(17, 10), rate: export))
        #expect(n.start == time(17, 14) && n.end == time(17, 15))
        #expect(market([], from: time(17, 10)).cheapest(rate: rate) == nil)
    }

    @Test func eurosPerQuarterHourFollowTheMarket() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try Database(path: dir.appendingPathComponent("h.db"), readOnly: false)
        // The meter: 1 kWh imported in the first quarter-hour after 12:00, 1 kWh in the second.
        for (minute, imported) in [(0, 100.0), (5, 100.3), (14, 101.0), (20, 101.5), (29, 102.0)] {
            db.insert(Reading(time: time(17, 12, minute), power: 100, energyIn: imported, energyOut: 5),
                      device: "p1", role: .grid)
        }
        let history = History(db)
        let quarters = history.quarters(of: time(17, 0), now: time(17, 12, 40), calendar: calendar)
        #expect(quarters.map(\.start) == [time(17, 12), time(17, 12, 15)])
        #expect(abs(quarters[0].imported! - 1.0) < 1e-9 && abs(quarters[1].imported! - 1.0) < 1e-9)

        // 100 €/MWh then 300 €/MWh, plus 0.10 €/kWh: 0.20 + 0.40 = €0.60.
        let m = market([100, 300], from: time(17, 12))
        let dynamic = Prices(importRate: .market(factor: 1, add: 0, extra: 0.10), exportRate: .fixed(0))
        let money = try #require(history.money(on: time(17, 0), prices: dynamic, market: m, now: time(17, 12, 40), calendar: calendar))
        #expect(abs(money.cost - 0.60) < 1e-9)
        // Billed at the month's average (200 €/MWh): 2 kWh × 0.30 = €0.60 too, here.
        var monthly = dynamic
        monthly.billing = .month
        let m2 = try #require(history.money(on: time(17, 0), prices: monthly, market: m, now: time(17, 12, 40), calendar: calendar))
        #expect(abs(m2.cost - 0.60) < 1e-9)
        // Fixed: as before.
        let fixed = try #require(history.money(on: time(17, 0), prices: Prices(importPrice: 0.30, exportPrice: 0), market: nil,
                                               now: time(17, 12, 40), calendar: calendar))
        #expect(abs(fixed.cost - 0.60) < 1e-9)
    }
}
