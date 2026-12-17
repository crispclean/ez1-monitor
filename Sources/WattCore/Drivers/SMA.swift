import Foundation

/// SMA inverter (Sunny Boy, Sunny Tripower …) over Modbus TCP, port 502, unit 3.
/// Modbus is off by default: switch the TCP server on in the inverter's web interface.
/// Registers from SMA's Modbus list: 30201 status, 30529 total yield, 30535 day yield
/// (Wh), 30775 AC power (W). A register SMA can't fill reads as NaN (0x8000… / 0xFFFF…).
public struct SMAInverter: Driver {
    public static let kind = "sma-inverter"
    public static let title = "SMA inverter"
    public static let role = Role.solar
    public static let hint = "Is the Modbus TCP server switched on in the inverter's web interface? At night the inverter may not answer."
    public static let setup = "in a browser, open the inverter's address and log in (as installer if the setting is locked), then Device parameters → External communication → Modbus → TCP server → Yes (port 502), and save."
    public static let ports = [502]

    static let unit: UInt8 = 3

    let host: String
    public init(host: String) { self.host = host }

    static let states: [UInt32: String] = [35: "Fault", 303: "Off", 307: "OK", 455: "Warning"]

    public func read() async throws -> Reading {
        let (name, port) = HuaweiSUN2000.split(host)
        let yield = try await Modbus.read(host: name, port: port, unit: Self.unit, address: 30529, count: 8)
        let power = try await Modbus.read(host: name, port: port, unit: Self.unit, address: 30775, count: 2)
        let status = try? await Modbus.read(host: name, port: port, unit: Self.unit, address: 30201, count: 2)
        return try Self.reading(yield: yield, power: power, status: status)
    }

    static func u32(_ r: ArraySlice<UInt16>) -> UInt32? {
        let v = UInt32(r[r.startIndex]) << 16 | UInt32(r[r.startIndex + 1])
        return v == 0xFFFF_FFFF ? nil : v
    }

    static func s32(_ r: ArraySlice<UInt16>) -> Int32? {
        let v = Int32(bitPattern: UInt32(r[r.startIndex]) << 16 | UInt32(r[r.startIndex + 1]))
        return v == Int32.min ? nil : v
    }

    /// `yield`: 30529…30536; `power`: 30775…30776; `status`: 30201…30202.
    static func reading(yield: [UInt16], power: [UInt16], status: [UInt16]?) throws -> Reading {
        guard yield.count == 8, power.count == 2 else { throw DeviceError("unexpected response") }
        let lifetime = u32(yield[0...1]).map { Double($0) / 1000 }       // kWh
        let today = u32(yield[6...7]).map { Double($0) / 1000 }
        let watts = s32(power[0...1]).map(Double.init) ?? 0             // NaN at night
        let code = status.flatMap { $0.count == 2 ? u32($0[0...1]) : nil }
        let state = code.map { states[$0] ?? "Status \($0)" }
        var details: [Detail] = []
        if let today { details.append(Detail("Today", Format.kWh(today))) }
        if let lifetime { details.append(Detail("Lifetime", Format.kWh(lifetime, digits: 1))) }
        return Reading(power: max(0, watts), energyIn: lifetime,
                       energyInAtDayStart: lifetime.flatMap { l in today.map { l - $0 } },
                       summary: state, details: details, alarms: code == 35 ? ["Inverter fault"] : [])
    }

    /// Device class 8001 (solar inverter) at 30051, serial number at 30057.
    static func identify(_ host: String) async -> [Found] {
        let (name, port) = HuaweiSUN2000.split(host)
        guard let r = try? await Modbus.read(host: name, port: port, unit: unit, address: 30051, count: 8),
              u32(r[0...1]) == 8001 else { return [] }
        let serial = u32(r[6...7]).map { "serial \($0)" } ?? "Modbus"
        return [Found(kind: kind, title: title, host: host, description: serial)]
    }
}
