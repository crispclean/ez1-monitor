import Foundation
import Testing
@testable import WattCore

@Suite struct AlertsTests {
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return c
    }

    func time(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: hour, minute: minute, second: second))!
    }

    @Test func quarterHoursStartOnTheQuarter() {
        #expect(Peak.start(of: time(10, 37, 12), calendar: calendar) == time(10, 30))
        #expect(Peak.start(of: time(10, 0), calendar: calendar) == time(10, 0))
        #expect(Peak.start(of: time(10, 59, 59), calendar: calendar) == time(10, 45))
    }

    @Test func forecastWarnsInTimeAndSaysHowMuchIsLeft() throws {
        // 10:35: 5 minutes at 2 kW so far, now 4 kW; month peak 2.68 kW.
        let f = try #require(Peak.forecast(average: 2000, importing: 4000, monthPeak: 2680, at: time(10, 35), calendar: calendar))
        #expect(abs(f.projected - 3333.3) < 1)     // (2000 × 300 + 4000 × 600) / 900
        #expect(f.limit == 2680)
        #expect(abs(f.allowed - 3020) < 1)         // (2680 × 900 − 2000 × 300) / 600
        #expect(f.exceeds && f.avoidable)
        #expect(f.end == time(10, 45))
    }

    @Test func noWarningBelowTheMinimumOrAtTheEdges() throws {
        // Month peak 1.2 kW, but the tariff bills at least 2.5 kW: 2 kW is fine.
        let f = try #require(Peak.forecast(average: 2000, importing: 2000, monthPeak: 1200, at: time(10, 35), calendar: calendar))
        #expect(f.limit == 2500)
        #expect(!f.exceeds)
        #expect(Peak.forecast(average: 9000, importing: 9000, monthPeak: 0, at: time(10, 30, 30), calendar: calendar) == nil)
        #expect(Peak.forecast(average: 9000, importing: 9000, monthPeak: 0, at: time(10, 44, 30), calendar: calendar) == nil)
    }

    @Test func unavoidablePeakIsNotAvoidable() throws {
        // 10:43, already averaging 4 kW: even importing nothing it ends above 2.5 kW.
        let f = try #require(Peak.forecast(average: 4000, importing: 4000, monthPeak: nil, at: time(10, 43), calendar: calendar))
        #expect(f.exceeds && !f.avoidable)
    }

    @Test func surplusAfterTenMinutesThenQuietForAnHour() {
        var watch = SurplusWatch(threshold: 300)
        let start = time(12, 0)
        var notified: [Double] = []
        for i in 0...(90 * 6) {   // 90 minutes of readings every 10 s, exporting 400 W (a cloud at 5 min)
            let grid = i == 30 ? -150.0 : -400.0
            if let w = watch.update(grid: grid, at: start.addingTimeInterval(Double(i) * 10)) { notified.append(w) }
        }
        #expect(notified.count == 2)                // at about 10 minutes, and again after the hour
        #expect(notified.allSatisfy { $0 > 380 && $0 <= 400 })
    }

    @Test func importingInBetweenIsNoSurplus() {
        var watch = SurplusWatch(threshold: 300)
        let start = time(12, 0)
        var notified = false
        // A kettle at 7 minutes: the house needed the grid, so the next 10-minute
        // window without import only ends at 17 minutes, after this quarter of an hour.
        for i in 0...(15 * 6) {
            let grid = i == 42 ? 1500.0 : -600.0
            if watch.update(grid: grid, at: start.addingTimeInterval(Double(i) * 10)) != nil { notified = true }
        }
        #expect(!notified)
        var off = SurplusWatch(threshold: 0)
        for i in 0...100 { #expect(off.update(grid: -2000, at: start.addingTimeInterval(Double(i) * 10)) == nil) }
    }

    @Test func moneyFromADay() throws {
        let prices = Prices(importPrice: 0.30, exportPrice: 0.04, capacityPrice: 53)
        // 0.65 kWh solar, 3.40 imported, 0.11 exported: used 3.94, own 0.54
        let day = Summary(start: time(0, 0), flows: [.solar: Flow(input: 0.65), .grid: Flow(input: 3.40, output: 0.11)])
        let m = try #require(prices.money(day))
        #expect(abs(m.cost - (3.40 * 0.30 - 0.11 * 0.04)) < 1e-9)
        #expect(abs(m.earned - 0.0044) < 1e-9)
        #expect(abs(m.saved - 0.54 * 0.30) < 1e-9)
        #expect(abs(m.solarValue - (0.162 + 0.0044)) < 1e-9)
        #expect(prices.money(Summary(start: time(0, 0), flows: [.solar: Flow(input: 1)])) == nil)   // no grid meter
        #expect(abs(prices.capacityCost(monthPeak: 2680)! - 2.68 * 53 / 12) < 1e-9)
        #expect(abs(prices.capacityCost(monthPeak: 1000)! - 2.5 * 53 / 12) < 1e-9)       // the minimum
    }

    @Test func eurosAndConfig() throws {
        #expect(Format.euros(0.573) == "€0.57")
        #expect(Format.euros(-0.12) == "−€0.12")
        #expect(Format.euros(-0.001) == "€0.00")
        let json = #"{"devices": [], "prices": {"import": 0.3, "export": 0.04}}"#
        let config = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        #expect(config.prices == Prices(importPrice: 0.3, exportPrice: 0.04))
        #expect(try JSONDecoder().decode(Config.self, from: Data(#"{"devices": []}"#.utf8)).prices == nil)
    }
}
