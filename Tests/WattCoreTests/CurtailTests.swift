import Foundation
import Testing
@testable import WattCore

struct CurtailTests {
    let dynamic = Prices(importRate: .market(factor: 1.1, add: 10, extra: 0.15),
                         exportRate: .market(factor: 0.9, add: -10, extra: 0), billing: .quarter)

    @Test func appliesOnlyToADynamicExportPrice() {
        #expect(Curtail.applies(to: dynamic))
        var monthly = dynamic
        monthly.billing = .month
        #expect(!Curtail.applies(to: monthly))
        #expect(!Curtail.applies(to: Prices(importPrice: 0.3, exportPrice: 0.04)))
        #expect(!Curtail.applies(to: nil))
    }

    @Test func exportPriceNow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let quarter = 1_800_000_000 - 1_800_000_000 % 900
        let market = SpotPrices(zone: "BE", prices: [quarter: -40])
        // (0.9 × −40 − 10) / 1000 = −0.046 €/kWh
        #expect(abs(Curtail.exportPrice(dynamic, market: market, at: now)! + 0.046) < 1e-9)
        #expect(Curtail.exportPrice(dynamic, market: market, at: now.addingTimeInterval(3600)) == nil)
        #expect(Curtail.exportPrice(Prices(importPrice: 0.3, exportPrice: 0.04), market: market, at: now) == nil)
    }

    @Test func targetIsWhatTheHouseUsesPlusHeadroom() {
        let range = 30...800
        // Making 700 W, exporting 500: the house uses 200, so 250.
        #expect(Curtail.target(controlled: 700, grid: -500, count: 1, range: range, ceiling: 800) == 250)
        // Already turned down to 250, importing 100 (the kettle): 400.
        #expect(Curtail.target(controlled: 250, grid: 100, count: 1, range: range, ceiling: 800) == 400)
        // Never below the inverter's minimum, nor above the limit it had.
        #expect(Curtail.target(controlled: 100, grid: -400, count: 1, range: range, ceiling: 800) == 30)
        #expect(Curtail.target(controlled: 600, grid: 2000, count: 1, range: range, ceiling: 600) == 600)
        // Two inverters share it.
        #expect(Curtail.target(controlled: 1000, grid: -550, count: 2, range: range, ceiling: 800) == 250)
    }

    @Test func changesAreSentNowAndThen() {
        let now = Date.now
        #expect(Curtail.shouldChange(from: 800, to: 250, lastChange: nil, now: now))
        #expect(!Curtail.shouldChange(from: 250, to: 280, lastChange: nil, now: now))          // too small
        #expect(!Curtail.shouldChange(from: 400, to: 250, lastChange: now.addingTimeInterval(-30), now: now))
        #expect(Curtail.shouldChange(from: 400, to: 250, lastChange: now.addingTimeInterval(-60), now: now))
        #expect(Curtail.shouldChange(from: 250, to: 400, lastChange: now.addingTimeInterval(-20), now: now))   // raising: sooner
    }
}
