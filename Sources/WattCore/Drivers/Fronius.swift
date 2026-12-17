import Foundation

// Fronius inverters (Symo, Primo, Eco, Tauro with a Datamanager; GEN24 and Tauro
// with Solar API on), read with the Fronius Solar API v1 over HTTP, no password.
// The Smart Meter and a battery are read through the inverter: add them with its address.

enum Fronius {
    static let setup = "in a browser, open the inverter's address and log in (on a GEN24: as technician or customer), then Communication → Solar API → Activate communication via Solar API → on, and save. Older inverters with a Datamanager have it on already."
    static let hint = "Is the Solar API switched on in the inverter's web interface (Communication → Solar API)?"

    static func get(_ host: String, _ path: String) async throws -> JSONValue {
        let json = try JSONValue(try await HTTP.get("http://\(host)/solar_api/v1/\(path)"))
        let code = json["Head"]["Status"]["Code"].double ?? 0
        guard code == 0 else {
            throw DeviceError(json["Head"]["Status"]["Reason"].string.flatMap { $0.isEmpty ? nil : $0 } ?? "Fronius error \(Int(code))")
        }
        return json["Body"]["Data"]
    }

    static func powerFlow(_ host: String) async throws -> JSONValue {
        try await get(host, "GetPowerFlowRealtimeData.fcgi")
    }
}

/// The inverter: what the panels produce.
public struct FroniusInverter: Driver {
    public static let kind = "fronius"
    public static let title = "Fronius inverter"
    public static let role = Role.solar
    public static let hint = Fronius.hint + " The inverter may also be asleep without sun."
    public static let setup = Fronius.setup

    let host: String
    public init(host: String) { self.host = host }

    public static let probe: Probe? = Probe(port: 80, path: "/solar_api/GetAPIVersion.cgi") { data in
        guard let json = try? JSONValue(data), let version = json["APIVersion"].double, json["BaseURL"].exists else { return nil }
        return "Solar API v\(Int(version))"
    }

    public func read() async throws -> Reading {
        try Self.reading(fromPowerFlow: try await Fronius.powerFlow(host))
    }

    /// From GetPowerFlowRealtimeData's Data: Site.P_PV in W (null at night), E_Day
    /// and E_Total in Wh (null on some GEN24 firmware; then per inverter).
    static func reading(fromPowerFlow data: JSONValue) throws -> Reading {
        let site = data["Site"]
        guard site.exists else { throw DeviceError("unexpected response") }
        let inverters = data["Inverters"].entries.map(\.value)
        func sum(_ key: String) -> Double? {
            let values = inverters.compactMap { $0[key].double }
            return values.isEmpty ? nil : values.reduce(0, +)
        }
        let watts = site["P_PV"].double ?? sum("P") ?? 0
        let lifetime = (site["E_Total"].double ?? sum("E_Total")).map { $0 / 1000 }
        let today = (site["E_Day"].double ?? sum("E_Day")).map { $0 / 1000 }
        var details: [Detail] = []
        if let today { details.append(Detail("Today", Format.kWh(today))) }
        if let lifetime { details.append(Detail("Lifetime", Format.kWh(lifetime, digits: 1))) }
        return Reading(
            power: max(0, watts),
            energyIn: lifetime,
            energyInAtDayStart: lifetime.flatMap { l in today.map { l - $0 } },
            summary: inverters.count > 1 ? "\(inverters.count) inverters" : nil,
            details: details)
    }

    /// The Smart Meter and battery, when the inverter reports them.
    public static func companions(host: String) async -> [Found] {
        var found: [Found] = []
        if let data = try? await Fronius.get(host, "GetMeterRealtimeData.cgi?Scope=System"),
           let reading = try? FroniusMeter.reading(fromMeters: data) {
            found.append(Found(kind: FroniusMeter.kind, title: FroniusMeter.title, host: host,
                               description: "connected · \(Format.watts(reading.power)) now"))
        }
        if let flow = try? await Fronius.powerFlow(host), let reading = try? FroniusBattery.reading(fromPowerFlow: flow) {
            found.append(Found(kind: FroniusBattery.kind, title: FroniusBattery.title, host: host,
                               description: "\(Int(reading.stateOfCharge ?? 0)) % charged"))
        }
        return found
    }

    public func info() async throws -> [Detail] {
        let data = try await Fronius.get(host, "GetInverterInfo.cgi")
        return data.entries.map { id, inverter in
            Detail("Inverter \(id)", [inverter["CustomName"].string, inverter["PVPower"].double.map { "\(Int($0)) Wp" },
                                      inverter["StatusCode"].double.map { "status \(Int($0))" }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }
}

/// The Fronius Smart Meter at the grid connection, through the inverter.
public struct FroniusMeter: Driver {
    public static let kind = "fronius-meter"
    public static let title = "Fronius Smart Meter"
    public static let role = Role.grid
    public static let hint = Fronius.hint + " Use the inverter's address; the meter must be connected to it."
    public static let setup = Fronius.setup

    let host: String
    public init(host: String) { self.host = host }

    public func read() async throws -> Reading {
        try Self.reading(fromMeters: try await Fronius.get(host, "GetMeterRealtimeData.cgi?Scope=System"))
    }

    /// GetMeterRealtimeData (System) gives meters by id. The one at the grid (location
    /// 0) counts import as positive, like WattBar. GEN24 firmware may name the fields
    /// SMARTMETER_…; both are read.
    static func reading(fromMeters data: JSONValue) throws -> Reading {
        let meters = data.entries.map(\.value)
        func location(_ m: JSONValue) -> Double? {
            m["Meter_Location_Current"].double ?? m["SMARTMETER_VALUE_LOCATION_U16"].double
        }
        guard let meter = meters.first(where: { location($0) == 0 }) ?? meters.first else {
            throw DeviceError("the inverter reports no Smart Meter")
        }
        if let l = location(meter), l != 0 {
            throw DeviceError("the Smart Meter is in the consumption path; WattBar needs one at the grid connection")
        }
        func value(_ classic: String, _ gen24: String) -> Double? { meter[classic].double ?? meter[gen24].double }
        guard let watts = value("PowerReal_P_Sum", "SMARTMETER_POWERACTIVE_MEAN_SUM_F64") else {
            throw DeviceError("unexpected response")
        }
        let imported = value("EnergyReal_WAC_Sum_Consumed", "SMARTMETER_ENERGYACTIVE_CONSUMED_SUM_F64").map { $0 / 1000 }
        let exported = value("EnergyReal_WAC_Sum_Produced", "SMARTMETER_ENERGYACTIVE_PRODUCED_SUM_F64").map { $0 / 1000 }
        let phases = (1...3).compactMap { i in
            value("PowerReal_P_Phase_\(i)", "SMARTMETER_POWERACTIVE_MEAN_0\(i)_F64").map { "L\(i) \(Format.watts($0))" }
        }
        var details: [Detail] = []
        if let imported, let exported {
            details.append(Detail("Meter", "\(Format.kWh(imported, digits: 1)) imported · \(Format.kWh(exported, digits: 1)) exported"))
        }
        return Reading(power: watts, energyIn: imported, energyOut: exported,
                       summary: phases.isEmpty ? nil : phases.joined(separator: " · "), details: details)
    }
}

/// A battery on a Fronius hybrid inverter (GEN24, Symo Hybrid), through the inverter.
public struct FroniusBattery: Driver {
    public static let kind = "fronius-battery"
    public static let title = "Fronius battery"
    public static let role = Role.battery
    public static let hint = Fronius.hint + " Use the inverter's address; the battery must be connected to it."
    public static let setup = Fronius.setup

    let host: String
    public init(host: String) { self.host = host }

    public func read() async throws -> Reading {
        try Self.reading(fromPowerFlow: try await Fronius.powerFlow(host))
    }

    /// Site.P_Akku is positive while discharging; WattBar counts charging as positive.
    /// No counters: energy comes from power over time.
    static func reading(fromPowerFlow data: JSONValue) throws -> Reading {
        let inverter = data["Inverters"].entries.map(\.value).first { $0["SOC"].exists }
        guard let soc = inverter?["SOC"].double else { throw DeviceError("the inverter reports no battery") }
        let watts = -(data["Site"]["P_Akku"].double ?? 0)
        return Reading(power: watts, stateOfCharge: soc, summary: inverter?["Battery_Mode"].string)
    }
}
