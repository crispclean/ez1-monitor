import Foundation

/// What a device does in the house. The app and CLI are built from roles, not brands.
public enum Role: String, Codable, Sendable, CaseIterable, Comparable {
    case solar, grid, battery

    public var title: String {
        switch self {
        case .solar: "Solar"
        case .grid: "Grid"
        case .battery: "Battery"
        }
    }

    public static func < (a: Role, b: Role) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// One line of device-specific information, e.g. ("Month peak", "2.68 kW · 6 Dec 09:30").
public struct Detail: Sendable, Hashable {
    public let label: String
    public let value: String
    public let warning: Bool

    public init(_ label: String, _ value: String, warning: Bool = false) {
        self.label = label
        self.value = value
        self.warning = warning
    }
}

/// Grid demand as a capacity tariff bills it (Belgium): the average power of each
/// quarter-hour, and the highest one this month.
public struct Demand: Sendable {
    /// Average watts so far in the current quarter-hour.
    public var average: Double
    public var monthPeak: Double?
    public var monthPeakTime: Date?

    public init(average: Double, monthPeak: Double? = nil, monthPeakTime: Date? = nil) {
        self.average = average
        self.monthPeak = monthPeak
        self.monthPeakTime = monthPeakTime
    }
}

/// A device's state at one moment, in the same shape for every brand.
///
/// Signs and counters by role:
/// - solar:   power = production;                 energyIn = produced
/// - grid:    power = + importing / − exporting;  energyIn = imported, energyOut = exported
/// - battery: power = + charging / − discharging;  energyIn = charged,  energyOut = discharged
public struct Reading: Sendable {
    public var time: Date
    /// Watts.
    public var power: Double
    /// Ever-increasing kWh counters. Daily totals come from their change over the day,
    /// so they stay right when readings are missing (the Mac was asleep).
    public var energyIn: Double?
    public var energyOut: Double?
    /// The value `energyIn` had when the device itself started counting today, if the
    /// device knows (an inverter that restarts every morning). Lets the first day, or a
    /// day after a long gap, be counted exactly.
    public var energyInAtDayStart: Double?
    /// Percent, for batteries.
    public var stateOfCharge: Double?
    /// One short line for under the live numbers, e.g. "Panel 1 13 W · Panel 2 15 W".
    public var summary: String?
    public var details: [Detail]
    public var alarms: [String]
    /// Grid meters that report quarter-hour demand.
    public var demand: Demand?

    public init(time: Date = .now, power: Double, energyIn: Double? = nil, energyOut: Double? = nil,
                energyInAtDayStart: Double? = nil, stateOfCharge: Double? = nil, summary: String? = nil,
                details: [Detail] = [], alarms: [String] = [], demand: Demand? = nil) {
        self.time = time
        self.power = power
        self.energyIn = energyIn
        self.energyOut = energyOut
        self.energyInAtDayStart = energyInAtDayStart
        self.stateOfCharge = stateOfCharge
        self.summary = summary
        self.details = details
        self.alarms = alarms
        self.demand = demand
    }
}

public struct DeviceError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

// MARK: - Formatting shared by the CLI and the app

public enum Format {
    /// "−40 W" with a real minus sign, like the menu bar.
    public static func watts(_ w: Double) -> String {
        let v = Int(w.rounded())
        return v < 0 ? "−\(-v) W" : "\(v) W"
    }

    public static func kWh(_ v: Double, digits: Int = 2) -> String {
        String(format: "%.\(digits)f kWh", v)
    }

    public static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded())) %" }

    public static func shortDateTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM HH:mm"
        return f.string(from: d)
    }
}
