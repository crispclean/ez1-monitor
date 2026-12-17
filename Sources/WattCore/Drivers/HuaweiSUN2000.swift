import Foundation

/// Huawei SUN2000 inverter over Wi-Fi/LAN, read with Modbus TCP (port 502) through the
/// SDongleA-05 (or the inverter's own Wi-Fi). Modbus TCP is off by default: enable it in
/// the SUN2000 app (Device commissioning → Settings → Communication configuration →
/// Dongle parameter settings → Modbus-TCP). Host is "192.168.1.50" or "192.168.1.50:6607".
public struct HuaweiSUN2000: Driver {
    public static let kind = "huawei-sun2000"
    public static let title = "Huawei SUN2000"
    public static let role = Role.solar
    public static let hint = "Is Modbus-TCP enabled on the dongle (SUN2000 app, installer login)? Is the IP right? At night the inverter may not answer."
    public static let setup = "in the FusionSolar app, Me → Device commissioning, connect to the inverter (scan its QR code, or join its Wi-Fi SUN2000-…, password Changeme) and log in as installer (default password 00000a or 0000000a; otherwise ask your installer, who can also do this remotely). Then Settings → Communication configuration → Dongle parameter settings → Modbus TCP → Enable (unrestricted)."
    public static let ports = [502, 6607]

    let host: String

    public init(host: String) { self.host = host }

    // Registers 32064...32115 in one request: input power, active power, status,
    // accumulated and daily yield. Addresses from Huawei's "Modbus Interface Definitions".
    static let first = 32064, count = 52

    // shortcut: a slave id is not cached, so a wrong first guess costs one failed request; cache it if polling gets slow.
    static let units: [UInt8] = [0, 1]  // SDongle answers on 0, a direct RS485/Wi-Fi link on 1

    static let states: [UInt16: String] = [
        0x0000: "Standby: initializing", 0x0001: "Standby: detecting insulation",
        0x0002: "Standby: detecting irradiation", 0x0003: "Standby: grid detecting",
        0x0100: "Starting", 0x0200: "On-grid", 0x0201: "On-grid: power limited",
        0x0202: "On-grid: self-derating", 0x0300: "Shutdown: fault", 0x0301: "Shutdown: command",
        0x0302: "Shutdown: OVGR", 0x0303: "Shutdown: communication disconnected",
        0x0304: "Shutdown: power limited", 0x0305: "Shutdown: manual start needed",
        0x0306: "Shutdown: DC switch off", 0x0307: "Shutdown: rapid cutoff",
        0x0308: "Shutdown: input underpower", 0xA000: "Standby: no irradiation",
    ]

    public func read() async throws -> Reading {
        try Self.reading(from: try await Self.registers(host: host, first: Self.first, count: Self.count))
    }

    /// Registers from the inverter, trying each unit id the dongle may answer on.
    static func registers(host: String, first: Int, count: Int) async throws -> [UInt16] {
        let (hostName, port) = split(host)
        var failure: Error = DeviceError("no answer")
        for unit in units {
            do {
                return try await Modbus.read(host: hostName, port: port, unit: unit, address: first, count: count)
            } catch { failure = error }
        }
        throw failure
    }

    static func reading(from r: [UInt16]) throws -> Reading {
        guard r.count == count else { throw DeviceError("unexpected response") }
        func u32(_ address: Int) -> Double { Double(UInt32(r[address - first]) << 16 | UInt32(r[address - first + 1])) }
        let watts = Double(Int32(bitPattern: UInt32(u32(32080))))        // active power, W
        let input = Double(Int32(bitPattern: UInt32(u32(32064))))        // DC input power, W
        let lifetime = u32(32106) / 100, today = u32(32114) / 100         // kWh
        let status = r[32089 - first]
        let state = states[status] ?? String(format: "Status 0x%04X", status)
        return Reading(
            power: max(0, watts),
            energyIn: lifetime,
            energyInAtDayStart: lifetime - today,  // daily yield resets at midnight
            summary: state,
            details: [
                Detail("Today", Format.kWh(today)),
                Detail("Lifetime", Format.kWh(lifetime, digits: 1)),
                Detail("Panels (DC)", Format.watts(input)),
            ],
            alarms: status >= 0x0300 && status < 0x0308 && status != 0x0301 ? [state] : [])
    }

    static func split(_ host: String) -> (String, Int) {
        let parts = host.split(separator: ":", maxSplits: 1).map(String.init)
        return (parts[0], parts.count > 1 ? Int(parts[1]) ?? 502 : 502)
    }
}

/// The Huawei power meter (DTSU666-H and the like) wired to a SUN2000, read through
/// the same dongle: add it with the inverter's address. Huawei counts feed-in as
/// positive; WattBar's grid role counts import as positive, so the signs flip here.
public struct HuaweiMeter: Driver {
    public static let kind = "huawei-meter"
    public static let title = "Huawei power meter"
    public static let role = Role.grid
    public static let hint = HuaweiSUN2000.hint + " Use the inverter's address; the meter must be connected to it."
    public static let setup = HuaweiSUN2000.setup
    public static let ports = HuaweiSUN2000.ports

    let host: String
    public init(host: String) { self.host = host }

    static let first = 37100, count = 38   // 37100 status … 37137 phase C power

    public func read() async throws -> Reading {
        try Self.reading(from: try await HuaweiSUN2000.registers(host: host, first: Self.first, count: Self.count))
    }

    static func reading(from r: [UInt16]) throws -> Reading {
        guard r.count == count else { throw DeviceError("unexpected response") }
        func i32(_ address: Int) -> Double {
            Double(Int32(bitPattern: UInt32(r[address - first]) << 16 | UInt32(r[address - first + 1])))
        }
        guard r[37100 - first] == 1 else { throw DeviceError("the inverter reports its power meter offline") }
        let exported = i32(37119) / 100, imported = i32(37121) / 100   // kWh
        let phases = [37132, 37134, 37136].enumerated().map { i, address in "L\(i + 1) \(Format.watts(-i32(address)))" }
        return Reading(
            power: -i32(37113),
            energyIn: imported,
            energyOut: exported,
            summary: phases.joined(separator: " · "),
            details: [Detail("Meter", "\(Format.kWh(imported, digits: 1)) imported · \(Format.kWh(exported, digits: 1)) exported")])
    }
}

/// A Huawei LUNA2000 battery on a SUN2000, read through the same dongle: add it with
/// the inverter's address.
public struct HuaweiLuna2000: Driver {
    public static let kind = "huawei-luna2000"
    public static let title = "Huawei LUNA2000"
    public static let role = Role.battery
    public static let hint = HuaweiSUN2000.hint + " Use the inverter's address; the battery must be connected to it."
    public static let setup = HuaweiSUN2000.setup
    public static let ports = HuaweiSUN2000.ports

    let host: String
    public init(host: String) { self.host = host }

    static let first = 37760, count = 28   // 37760 charge level … 37787 discharged today

    static let states: [UInt16: String] = [0: "Offline", 1: "Standby", 2: "Running", 3: "Fault", 4: "Sleep"]

    public func read() async throws -> Reading {
        try Self.reading(from: try await HuaweiSUN2000.registers(host: host, first: Self.first, count: Self.count))
    }

    static func reading(from r: [UInt16]) throws -> Reading {
        guard r.count == count else { throw DeviceError("unexpected response") }
        func u32(_ address: Int) -> Double { Double(UInt32(r[address - first]) << 16 | UInt32(r[address - first + 1])) }
        let watts = Double(Int32(bitPattern: UInt32(u32(37765))))       // + charging, − discharging
        let status = r[37762 - first]
        let state = states[status] ?? "Status \(status)"
        return Reading(
            power: watts,
            energyIn: u32(37780) / 100,                                 // charged, kWh
            energyOut: u32(37782) / 100,                                // discharged, kWh
            stateOfCharge: Double(r[37760 - first]) / 10,
            summary: state,
            details: [Detail("Today", "\(Format.kWh(u32(37784) / 100)) charged · \(Format.kWh(u32(37786) / 100)) discharged")],
            alarms: status == 3 ? ["Battery fault"] : [])
    }
}

/// Modbus TCP "read holding registers" through Apple's /usr/bin/nc: like curl, it is let
/// through macOS Local Network privacy where a raw socket in the app would not be.
enum Modbus {
    static func request(unit: UInt8, address: Int, count: Int, transaction: UInt16 = 1) -> [UInt8] {
        [UInt8(transaction >> 8), UInt8(transaction & 0xFF), 0, 0, 0, 6, unit, 3,
         UInt8(address >> 8), UInt8(address & 0xFF), UInt8(count >> 8), UInt8(count & 0xFF)]
    }

    /// The registers in a response frame (MBAP header + function + byte count + data).
    static func registers(from frame: [UInt8], count: Int) throws -> [UInt16] {
        guard frame.count >= 9 else { throw DeviceError("short response") }
        if frame[7] & 0x80 != 0 { throw DeviceError("Modbus error \(frame.count > 8 ? frame[8] : 0)") }
        guard frame[7] == 3, Int(frame[8]) == count * 2, frame.count >= 9 + count * 2 else {
            throw DeviceError("unexpected response")
        }
        return (0..<count).map { UInt16(frame[9 + $0 * 2]) << 8 | UInt16(frame[10 + $0 * 2]) }
    }

    static func read(host: String, port: Int, unit: UInt8, address: Int, count: Int) async throws -> [UInt16] {
        let frame: Result<[UInt8], DeviceError> = await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
            process.arguments = ["-w", "4", host, String(port)]
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return .failure(DeviceError("\(error)")) }
            // nc only gives up on a silent device when stdin closes, so cut it off ourselves.
            let timer = DispatchWorkItem { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timer)
            defer { timer.cancel(); process.terminate() }

            input.fileHandleForWriting.write(Data(request(unit: unit, address: address, count: count)))
            func take(_ n: Int, into bytes: inout [UInt8]) -> Bool {
                while bytes.count < n {
                    guard let chunk = try? output.fileHandleForReading.read(upToCount: n - bytes.count),
                          !chunk.isEmpty else { return false }
                    bytes += chunk
                }
                return true
            }
            var bytes: [UInt8] = []
            guard take(6, into: &bytes) else { return .failure(DeviceError("no answer on port \(port)")) }
            let length = Int(bytes[4]) << 8 | Int(bytes[5])
            guard take(6 + length, into: &bytes) else { return .failure(DeviceError("truncated response")) }
            return .success(bytes)
        }.value
        let result = Result { try registers(from: try frame.get(), count: count) }
        Traffic.modbus(host, port: port, unit: unit, address: address, count: count, result)
        return try result.get()
    }
}
