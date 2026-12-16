import Foundation
import Testing
@testable import WattCore

private let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_765_000_000))
private func at(_ hours: Double) -> Date { day.addingTimeInterval(hours * 3600) }

@Suite struct FlowTests {
    @Test func counterChangeFromLastReadingBefore() {
        let before = Row(time: at(-2), power: 0, energyIn: 100, energyOut: 10)
        let rows = [Row(time: at(9), power: 300, energyIn: 101, energyOut: 10.5),
                    Row(time: at(17), power: 0, energyIn: 103, energyOut: 11)]
        let flow = Energy.flow(rows, before: before, start: day)
        #expect(flow == Flow(input: 3, output: 1, partial: false))
    }

    @Test func lateFirstReadingWithoutHistoryIsPartial() {
        let rows = [Row(time: at(16), power: 100, energyIn: 50), Row(time: at(17), power: 0, energyIn: 50.2)]
        let flow = Energy.flow(rows, before: nil, start: day)!
        #expect(abs(flow.input - 0.2) < 1e-9)
        #expect(flow.partial)
    }

    /// The Mac slept through yesterday: its production must not land on today.
    @Test func inverterDayStartBeatsStaleBaseline() {
        let staleBefore = Row(time: at(-30), power: 0, energyIn: 60)          // two days ago
        // This morning's start-up was at lifetime 61 (yesterday produced 1 kWh).
        let rows = [Row(time: at(12), power: 200, energyIn: 61.4, energyInAtDayStart: 61),
                    Row(time: at(16), power: 50, energyIn: 61.9, energyInAtDayStart: 61)]
        let whole = Energy.flow(rows, before: staleBefore, start: day, useDayStart: true)!
        #expect(abs(whole.input - 0.9) < 1e-9)
        #expect(!whole.partial)
        // Without the day-start information it would be counted from two days ago.
        #expect(abs(Energy.flow(rows, before: staleBefore, start: day)!.input - 1.9) < 1e-9)
    }

    @Test func firstDayOfLoggingCountsFromInverterStartUp() {
        let rows = [Row(time: at(10), power: 200, energyIn: 50.1, energyInAtDayStart: 50)]
        let flow = Energy.flow(rows, before: nil, start: day, useDayStart: true)!
        #expect(abs(flow.input - 0.1) < 1e-9)
        #expect(!flow.partial)
    }

    @Test func devicesWithoutCountersAreIntegrated() {
        // +1000 W for an hour in one-minute steps, then −500 W for an hour.
        let charging = (0...60).map { Row(time: at(10 + Double($0) / 60), power: 1000) }
        let discharging = (1...60).map { Row(time: at(11 + Double($0) / 60), power: -500) }
        let flow = Energy.flow(charging + discharging, before: nil, start: day)!
        #expect(abs(flow.input - 1.0 - 500.0 / 2 / 60 / 1000) < 0.01)   // the step at 11:00 is a trapezoid
        #expect(abs(flow.output - 0.5) < 0.01)
    }

    @Test func gapsAreNotIntegrated() {
        let rows = [Row(time: at(10), power: 1000), Row(time: at(12), power: 1000)]
        #expect(Energy.flow(rows, before: nil, start: day)!.input == 0)
    }
}

@Suite struct SummaryTests {
    @Test func usedAndSelfSufficiency() {
        let s = Summary(start: day, flows: [
            .solar: Flow(input: 2),
            .grid: Flow(input: 3, output: 0.5),
        ])
        #expect(s.used == 4.5)
        #expect(s.fromOwn == 1.5)
        #expect(abs(s.selfSufficiency! - 1.5 / 4.5) < 1e-9)
    }

    @Test func batteryStorageIsNotConsumption() {
        let s = Summary(start: day, flows: [
            .solar: Flow(input: 5),
            .grid: Flow(input: 1, output: 0),
            .battery: Flow(input: 2, output: 1.5),
        ])
        #expect(s.used == 5 + 1 - 2 + 1.5)
    }

    @Test func noGridNoConsumption() {
        #expect(Summary(start: day, flows: [.solar: Flow(input: 2)]).used == nil)
    }

    @Test func partialGridHidesSelfSufficiency() {
        let s = Summary(start: day, flows: [.solar: Flow(input: 2), .grid: Flow(input: 1, partial: true)])
        #expect(s.selfSufficiency == nil)
    }
}

@Suite struct DatabaseTests {
    @Test func importsEz1MonitorHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let legacy = dir.appendingPathComponent("legacy.db")
        let setup = Process()
        setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        setup.arguments = [legacy.path, """
            CREATE TABLE samples (ts INTEGER PRIMARY KEY, p1 INTEGER, p2 INTEGER, e1 REAL, e2 REAL, te1 REAL, te2 REAL);
            CREATE TABLE grid (ts INTEGER PRIMARY KEY, power_w INTEGER, l1_w INTEGER, l2_w INTEGER, l3_w INTEGER,
                               import_kwh REAL, export_kwh REAL, avg_w INTEGER, peak_w INTEGER);
            INSERT INTO samples VALUES (1000, 10, 20, 0.1, 0.2, 30.1, 40.2);
            INSERT INTO grid VALUES (1000, 150, 150, 0, 0, 600.5, 7.5, 140, 2600);
            """]
        try setup.run()
        setup.waitUntilExit()

        let db = try Database(path: dir.appendingPathComponent("new.db"), readOnly: false)
        let config = Config(devices: [DeviceConfig(name: "roof", kind: APsystemsEZ1.kind, host: "x"),
                                      DeviceConfig(name: "meter", kind: HomeWizardP1.kind, host: "y")])
        try db.importLegacy(from: legacy, config: config)

        #expect(db.devices().map(\.name) == ["meter", "roof"])
        let solar = try #require(db.rows(device: "roof", from: .distantPast, to: .distantFuture).first)
        #expect(solar.power == 30)
        #expect(abs(solar.energyIn! - 70.3) < 1e-9)
        #expect(abs(solar.energyInAtDayStart! - 70.0) < 1e-9)
        let grid = try #require(db.rows(device: "meter", from: .distantPast, to: .distantFuture).first)
        #expect(grid.energyIn == 600.5 && grid.energyOut == 7.5 && grid.power == 150)
    }
}

@Suite struct DriverTests {
    @Test func p1PeakTimestamp() {
        let date = HomeWizardP1.peakTime(261206093000)!
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        #expect([c.year, c.month, c.day, c.hour, c.minute] == [2026, 12, 6, 9, 30])
    }

    @Test func unknownKindIsAnError() {
        #expect(throws: DeviceError.self) { try Device(DeviceConfig(name: "x", kind: "nope", host: "h")) }
    }
}

@Test func homebrewCommandStartsThroughBin() {
    // Not a Cellar path: unchanged.
    #expect(LoggerService.stablePath(of: "/usr/bin/true") == "/usr/bin/true")
}
