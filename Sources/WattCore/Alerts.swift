import Foundation

// What's worth a notification: a quarter-hour heading for a new month peak (the
// capacity tariff), and solar power flowing to the grid that the house could use.

/// The capacity tariff bills the month's highest quarter-hour average import, measured
/// over quarter-hours starting at :00, :15, :30 and :45, with a minimum of 2.5 kW.
public enum Peak {
    public static let minimum = 2500.0
    static let quarter: TimeInterval = 900

    public struct Forecast: Sendable, Equatable {
        /// The quarter-hour's average if the house keeps importing what it does now.
        public let projected: Double
        /// What it must stay under: the month peak, or the minimum.
        public let limit: Double
        /// The most it may import, on average, for the rest of the quarter-hour.
        public let allowed: Double
        public let end: Date

        public var exceeds: Bool { projected > limit }
        /// Exceeding, but there's still time to stay under.
        public var avoidable: Bool { exceeds && allowed > 0 }
    }

    /// The start of the quarter-hour that `date` falls in.
    public static func start(of date: Date, calendar: Calendar = .current) -> Date {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        var start = c
        start.minute = (c.minute ?? 0) / 15 * 15
        return calendar.date(from: start) ?? date
    }

    /// From the meter's average so far this quarter-hour and the import right now.
    /// Nil in the first and last minute, when there's too little to go on or to do.
    public static func forecast(average: Double, importing power: Double, monthPeak: Double?,
                                at now: Date = .now, calendar: Calendar = .current) -> Forecast? {
        let start = start(of: now, calendar: calendar)
        let elapsed = now.timeIntervalSince(start), remaining = quarter - elapsed
        guard elapsed >= 60, remaining >= 60 else { return nil }
        let limit = max(monthPeak ?? 0, minimum)
        let projected = (average * elapsed + max(0, power) * remaining) / quarter
        let allowed = (limit * quarter - average * elapsed) / remaining
        return Forecast(projected: projected, limit: limit, allowed: allowed, end: start.addingTimeInterval(quarter))
    }
}

/// Notices solar power going to the grid for a while: a moment to run the dishwasher
/// or the water heater. Fed every reading; says when to notify.
public struct SurplusWatch: Sendable {
    /// Watts exported, on average, that count as surplus.
    public var threshold: Double
    public var duration: TimeInterval
    /// Time between two notifications, however the sun comes and goes.
    public var cooldown: TimeInterval

    private var samples: [(time: Date, export: Double)] = []
    private var lastNotified: Date?

    public init(threshold: Double, duration: TimeInterval = 600, cooldown: TimeInterval = 3600) {
        self.threshold = threshold
        self.duration = duration
        self.cooldown = cooldown
    }

    /// The average export over the last `duration`, when it's surplus and time to say so.
    /// `grid` is the grid power: negative while exporting.
    public mutating func update(grid: Double, at now: Date = .now) -> Double? {
        samples.append((now, -grid))
        samples.removeAll { now.timeIntervalSince($0.time) > duration }
        guard threshold > 0, let first = samples.first,
              now.timeIntervalSince(first.time) >= duration * 0.9,       // a full window of readings
              lastNotified.map({ now.timeIntervalSince($0) >= cooldown }) ?? true else { return nil }
        let average = samples.map(\.export).reduce(0, +) / Double(samples.count)
        // On average above the threshold, and never importing in between (a passing
        // cloud may lower the export, but the house shouldn't have needed the grid).
        guard average >= threshold, samples.allSatisfy({ $0.export > 0 }) else { return nil }
        lastNotified = now
        return average
    }
}

// MARK: - Money

/// Your tariff, in config.json: `"prices": { "import": 0.30, "export": 0.04, "capacity": 53 }`.
public struct Prices: Codable, Sendable, Equatable {
    /// What a kWh from the grid costs, all in (energy, network, taxes), €/kWh.
    public var importPrice: Double
    /// What your supplier pays for a kWh you send to the grid, €/kWh.
    public var exportPrice: Double
    /// Capacity tariff, € per kW of month peak per year (Flanders), if you pay one.
    public var capacityPrice: Double?

    enum CodingKeys: String, CodingKey {
        case importPrice = "import", exportPrice = "export", capacityPrice = "capacity"
    }

    public init(importPrice: Double, exportPrice: Double, capacityPrice: Double? = nil) {
        self.importPrice = importPrice
        self.exportPrice = exportPrice
        self.capacityPrice = capacityPrice
    }

    /// Euros for a period's energy, or nil without a grid meter.
    public func money(_ s: Summary) -> Money? {
        guard let imported = s.imported, let exported = s.exported else { return nil }
        let earned = exported * exportPrice
        return Money(cost: imported * importPrice - earned, earned: earned,
                     saved: (s.fromOwn ?? 0) * importPrice)
    }

    /// The capacity tariff for one month at this month peak (watts), at least 2.5 kW.
    public func capacityCost(monthPeak: Double?) -> Double? {
        capacityPrice.map { max(monthPeak ?? 0, Peak.minimum) / 1000 * $0 / 12 }
    }
}

public struct Money: Sendable, Equatable {
    /// What the energy from the grid cost, minus what the export earned.
    public var cost: Double
    /// What the export earned.
    public var earned: Double
    /// What own power (panels, battery) saved by not buying it.
    public var saved: Double

    /// What the panels were worth: energy not bought plus energy sold.
    public var solarValue: Double { saved + earned }

    public static func + (a: Money, b: Money) -> Money {
        Money(cost: a.cost + b.cost, earned: a.earned + b.earned, saved: a.saved + b.saved)
    }
}

extension Format {
    /// "€0.57", "−€0.12".
    public static func euros(_ v: Double) -> String {
        let s = String(format: "€%.2f", abs(v))
        return v < -0.004 ? "−" + s : s
    }
}
