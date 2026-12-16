import Foundation

/// Every configured device read once, at the same moment.
public struct Live: Sendable {
    public struct Entry: Sendable, Identifiable {
        public let device: Device
        public let result: Result<Reading, DeviceError>

        public var id: String { device.name }
        public var reading: Reading? { try? result.get() }
        public var error: DeviceError? {
            if case .failure(let e) = result { return e }
            return nil
        }
    }

    public let entries: [Entry]
    public let time: Date

    public init(entries: [Entry], time: Date = .now) {
        self.entries = entries
        self.time = time
    }

    /// Read all devices in parallel, keeping the configured order.
    public static func read(_ devices: [Device]) async -> Live {
        let results = await withTaskGroup(of: (Int, Result<Reading, DeviceError>).self) { group in
            for (i, device) in devices.enumerated() {
                group.addTask { (i, await device.read()) }
            }
            var out: [Int: Result<Reading, DeviceError>] = [:]
            for await (i, result) in group { out[i] = result }
            return out
        }
        return Live(entries: devices.indices.map { Entry(device: devices[$0], result: results[$0]!) })
    }

    public func entries(_ role: Role) -> [Entry] { entries.filter { $0.device.role == role } }

    public func has(_ role: Role) -> Bool { !entries(role).isEmpty }

    /// Summed power of the role's devices that answered; nil if none did.
    public func power(_ role: Role) -> Double? {
        let readings = entries(role).compactMap(\.reading)
        return readings.isEmpty ? nil : readings.reduce(0) { $0 + $1.power }
    }

    /// What the house uses right now: solar + grid − battery charging. Needs a grid meter.
    public var house: Double? {
        guard let grid = power(.grid) else { return nil }
        return max(0, (power(.solar) ?? 0) + grid - (power(.battery) ?? 0))
    }

    /// Average charge of the batteries that answered.
    public var stateOfCharge: Double? {
        let values = entries(.battery).compactMap { $0.reading?.stateOfCharge }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Quarter-hour demand, from the first grid meter that reports it.
    public var demand: Demand? { entries(.grid).lazy.compactMap { $0.reading?.demand }.first }

    public var alarms: [String] {
        entries.flatMap { entry in entry.reading?.alarms.map { "\(entry.device.name): \($0)" } ?? [] }
    }
}
