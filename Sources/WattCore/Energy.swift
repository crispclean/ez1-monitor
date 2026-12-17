import Foundation

/// Energy through one role in a period. For solar `input` is production; for the
/// grid `input` is imported and `output` exported; for a battery charged/discharged.
public struct Flow: Sendable, Equatable {
    public var input: Double
    public var output: Double
    /// Readings start well after the period does and nothing precedes them
    /// (e.g. the day logging began), so the totals miss a part.
    public var partial: Bool

    public init(input: Double = 0, output: Double = 0, partial: Bool = false) {
        self.input = input
        self.output = output
        self.partial = partial
    }

    static func + (a: Flow, b: Flow) -> Flow {
        Flow(input: a.input + b.input, output: a.output + b.output, partial: a.partial || b.partial)
    }
}

/// Totals for one period (a day or an hour), summed over the devices of each role.
public struct Summary: Sendable, Identifiable {
    public let start: Date
    public var flows: [Role: Flow] = [:]
    /// Highest power per role in the period.
    public var peak: [Role: Double] = [:]
    /// For several periods combined: their use added up, as only periods with a grid
    /// meter know theirs (solar from before the meter was added isn't use).
    var combinedUse: (used: Double, fromOwn: Double)?

    public var id: Date { start }

    public init(start: Date, flows: [Role: Flow] = [:], peak: [Role: Double] = [:]) {
        self.start = start
        self.flows = flows
        self.peak = peak
    }

    public var solar: Double? { flows[.solar]?.input }
    public var imported: Double? { flows[.grid]?.input }
    public var exported: Double? { flows[.grid]?.output }
    public var partial: Bool { flows.values.contains { $0.partial } }

    /// What the house used: everything that came in minus what went out or into storage.
    /// Only known with a grid meter.
    public var used: Double? {
        if let combinedUse { return combinedUse.used }
        guard let grid = flows[.grid] else { return nil }
        let battery = flows[.battery] ?? Flow()
        return max(0, (solar ?? 0) + grid.input - grid.output - battery.input + battery.output)
    }

    /// Part of `used` that didn't come from the grid (panels, battery).
    public var fromOwn: Double? {
        if let combinedUse { return combinedUse.fromOwn }
        return used.map { max(0, $0 - (imported ?? 0)) }
    }

    /// Share of use covered without the grid.
    public var selfSufficiency: Double? {
        guard let used, used > 0, let own = fromOwn, flows[.grid]?.partial == false else { return nil }
        return own / used
    }
}

public enum Energy {
    /// Energy through one device in [start, end).
    ///
    /// With counters (the normal case) it's the counter's change, measured from the
    /// last reading before the period, so readings missed while the Mac slept still
    /// count. With `useDayStart`, a device that reports where its counter stood at
    /// its own start of day (an inverter) is measured from there when that's later,
    /// so days the Mac slept through don't spill into the next.
    /// Devices without counters are integrated from power over time.
    public static func flow(_ rows: [Row], before: Row?, start: Date, useDayStart: Bool = false) -> Flow? {
        guard let first = rows.first, let last = rows.last else { return nil }
        let lateStart = before == nil && first.time.timeIntervalSince(start) > 900

        guard let lastIn = last.energyIn else {
            return integrate(rows, before: before, partial: lateStart)
        }

        var baseIn = before?.energyIn ?? first.energyIn ?? lastIn
        var partial = lateStart
        if useDayStart, let dayStart = rows.compactMap(\.energyInAtDayStart).min() {
            baseIn = before?.energyIn.map { max($0, dayStart) } ?? dayStart
            partial = false
        }
        var flow = Flow(input: max(0, lastIn - baseIn), partial: partial)
        if let lastOut = last.energyOut {
            let baseOut = before?.energyOut ?? first.energyOut ?? lastOut
            flow.output = max(0, lastOut - baseOut)
        }
        return flow
    }

    /// Trapezoids between readings at most 10 minutes apart; positive power is input.
    static func integrate(_ rows: [Row], before: Row?, partial: Bool) -> Flow {
        var points = rows
        if let before, let first = rows.first, first.time.timeIntervalSince(before.time) <= 600 {
            points.insert(before, at: 0)
        }
        var flow = Flow(partial: partial)
        for (a, b) in zip(points, points.dropFirst()) {
            let seconds = b.time.timeIntervalSince(a.time)
            guard seconds > 0, seconds <= 600 else { continue }
            let kWh = (a.power + b.power) / 2 * seconds / 3_600_000
            if kWh >= 0 { flow.input += kWh } else { flow.output -= kWh }
        }
        return flow
    }
}

/// One point of the "today" chart.
public struct PowerPoint: Sendable, Identifiable {
    public enum Series: String, Sendable, CaseIterable {
        case solar = "Solar", house = "House use", battery = "Battery", grid = "Grid"
    }

    public let time: Date
    public let watts: Double
    public let series: Series
    /// Increments after a gap (the Mac was asleep), so lines don't bridge it.
    public let segment: Int

    public var id: String { "\(series.rawValue)\(time.timeIntervalSince1970)" }
    public var line: String { "\(series.rawValue)-\(segment)" }
}

/// Questions about the past, answered from the database.
public struct History {
    let db: Database

    public init(_ db: Database) { self.db = db }

    public var firstReading: Date? { db.firstReading() }

    /// Totals for [start, end) across every device that has history.
    public func summary(from start: Date, to end: Date, wholeDay: Bool) -> Summary? {
        var summary = Summary(start: start)
        for (device, role) in db.devices() {
            let rows = db.rows(device: device, from: start, to: end)
            guard let flow = Energy.flow(rows, before: db.last(device: device, before: start),
                                         start: start, useDayStart: wholeDay) else { continue }
            summary.flows[role] = summary.flows[role].map { $0 + flow } ?? flow
            let peak = rows.map(\.power).max() ?? 0
            summary.peak[role] = max(summary.peak[role] ?? 0, peak)
        }
        return summary.flows.isEmpty ? nil : summary
    }

    /// The last `count` days, oldest first; days without data are left out.
    public func days(_ count: Int, endingOn day: Date = .now) -> [Summary] {
        let cal = Calendar.current
        let last = cal.startOfDay(for: day)
        return (0..<count).reversed().compactMap { back in
            let start = cal.date(byAdding: .day, value: -back, to: last)!
            return summary(from: start, to: cal.date(byAdding: .day, value: 1, to: start)!, wholeDay: true)
        }
    }

    public func hours(of day: Date) -> [Summary] {
        let start = Calendar.current.startOfDay(for: day)
        return (0..<24).compactMap { h in
            let from = start.addingTimeInterval(Double(h) * 3600)
            return summary(from: from, to: from.addingTimeInterval(3600), wholeDay: false)
        }
    }

    /// Solar production, house use (solar + grid − battery), battery and grid power through a day.
    public func curve(of day: Date) -> [PowerPoint] {
        let start = Calendar.current.startOfDay(for: day)
        let end = start.addingTimeInterval(86_400)
        var byRole: [Role: [Int: Double]] = [:]   // role → minute → watts (summed over devices)
        for (device, role) in db.devices() {
            for row in db.rows(device: device, from: start, to: end) {
                byRole[role, default: [:]][Int(row.time.timeIntervalSince1970) / 60, default: 0] += row.power
            }
        }
        // Devices are read in the same logger pass; match them by minute.
        func at(_ role: Role, _ minute: Int) -> Double {
            byRole[role]?[minute] ?? byRole[role]?[minute - 1] ?? 0  // absent: an inverter off at night
        }
        func points(_ minutes: [Int: Double], _ series: PowerPoint.Series, _ value: (Int, Double) -> Double) -> [PowerPoint] {
            var segment = 0
            var previous: Int?
            return minutes.keys.sorted().map { minute in
                if let previous, minute - previous > 5 { segment += 1 }
                previous = minute
                return PowerPoint(time: Date(timeIntervalSince1970: Double(minute * 60)),
                                  watts: value(minute, minutes[minute]!), series: series, segment: segment)
            }
        }
        var result: [PowerPoint] = []
        if let solar = byRole[.solar] { result += points(solar, .solar) { $1 } }
        if let grid = byRole[.grid] {
            result += points(grid, .house) { minute, gridW in max(0, at(.solar, minute) + gridW - at(.battery, minute)) }
            result += points(grid, .grid) { $1 }
        }
        if let battery = byRole[.battery] { result += points(battery, .battery) { $1 } }
        return result
    }
}
