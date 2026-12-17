import Foundation

// Enphase IQ Gateway (Envoy) with IQ microinverters. Firmware 7 and later answer only
// HTTPS with a token: a year-long key you get once from Enphase (entrez.enphaseenergy.com,
// with your Enlighten login) and paste into WattBar. After that everything stays local.
// Older firmware needs no token.

enum Enphase {
    static let tokenHelp = "Gateways with firmware 7 or later need a token: sign in at entrez.enphaseenergy.com with your Enlighten account, choose your system and the gateway's serial number, and copy the token (an owner's token lasts a year)."
    static let hint = "Is the token right and not expired? " + tokenHelp
    static let setup = "nothing to switch on in the gateway. " + tokenHelp

    /// With a token: HTTPS (self-signed certificate) and the token as a bearer.
    static func get(_ host: String, token: String?, _ path: String) async throws -> JSONValue {
        let data: Data
        if let token {
            data = try await HTTP.get("https://\(host)\(path)", timeout: 6,
                                      headers: ["Authorization: Bearer \(token)", "Accept: application/json"], insecure: true)
        } else {
            data = try await HTTP.get("http://\(host)\(path)", timeout: 6)
        }
        return try JSONValue(data)
    }

    /// The gateway's CT meters (/ivp/meters), by what they measure, with their
    /// readings (/ivp/meters/readings): activePower W, actEnergyDlvd / actEnergyRcvd Wh.
    static func meters(_ host: String, token: String?) async throws -> [String: JSONValue] {
        let config = try await get(host, token: token, "/ivp/meters")
        let readings = try await get(host, token: token, "/ivp/meters/readings")
        return match(config: config, readings: readings)
    }

    static func match(config: JSONValue, readings: JSONValue) -> [String: JSONValue] {
        var byType: [String: JSONValue] = [:]
        for meter in config.array where meter["state"].string == "enabled" {
            guard let type = meter["measurementType"].string, let eid = meter["eid"].double,
                  let reading = readings.array.first(where: { $0["eid"].double == eid }) else { continue }
            byType[type] = reading
        }
        return byType
    }

    /// "serial 1220…, software D7.6.175" from /info (XML, no token needed).
    static func describe(_ xml: String) -> String? {
        guard xml.contains("<envoy_info") else { return nil }
        func tag(_ name: String) -> String? {
            guard let a = xml.range(of: "<\(name)>"), let b = xml.range(of: "</\(name)>", range: a.upperBound..<xml.endIndex) else { return nil }
            return String(xml[a.upperBound..<b.lowerBound])
        }
        return ["IQ Gateway", tag("sn").map { "serial \($0)" }, tag("software")].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The gateway: what the microinverters produce.
public struct EnphaseGateway: Driver {
    public static let kind = "enphase-envoy"
    public static let title = "Enphase IQ Gateway"
    public static let role = Role.solar
    public static let hint = Enphase.hint
    public static let setup = Enphase.setup
    public static let tokenHelp: String? = Enphase.tokenHelp
    public static let ports = [443, 80]

    let host: String
    let token: String?
    public init(host: String) { self.init(host: host, token: nil) }
    public init(host: String, token: String?) {
        self.host = host
        self.token = token
    }

    public static let probe: Probe? = Probe(port: 80, path: "/info") { data in
        Enphase.describe(String(decoding: data, as: UTF8.self))
    }

    /// The production CT when there is one (live); else the microinverters' own
    /// reports (/api/v1/production), which lag a few minutes.
    public func read() async throws -> Reading {
        if let meters = try? await Enphase.meters(host, token: token), let ct = meters["production"] {
            return try Self.reading(productionMeter: ct)
        }
        return try Self.reading(production: try await Enphase.get(host, token: token, "/api/v1/production"))
    }

    static func reading(productionMeter m: JSONValue) throws -> Reading {
        guard let watts = m["activePower"].double else { throw DeviceError("unexpected response") }
        let lifetime = m["actEnergyDlvd"].double.map { $0 / 1000 }
        return Reading(power: max(0, watts), energyIn: lifetime, summary: "Production meter",
                       details: lifetime.map { [Detail("Lifetime", Format.kWh($0, digits: 1))] } ?? [])
    }

    /// { wattsNow, wattHoursToday, wattHoursLifetime }
    static func reading(production p: JSONValue) throws -> Reading {
        guard let watts = p["wattsNow"].double else { throw DeviceError("unexpected response") }
        let lifetime = p["wattHoursLifetime"].double.map { $0 / 1000 }
        let today = p["wattHoursToday"].double.map { $0 / 1000 }
        var details: [Detail] = []
        if let today { details.append(Detail("Today", Format.kWh(today))) }
        if let lifetime { details.append(Detail("Lifetime", Format.kWh(lifetime, digits: 1))) }
        return Reading(power: max(0, watts), energyIn: lifetime,
                       energyInAtDayStart: lifetime.flatMap { l in today.map { l - $0 } },
                       summary: "Microinverters", details: details)
    }

    public static func companions(host: String) async -> [Found] { [] }   // needs the token; added with it
}

/// The gateway's consumption CTs, as the grid: a net-consumption CT measures the grid
/// connection itself; with a total-consumption CT, grid = use − production.
public struct EnphaseMeter: Driver {
    public static let kind = "enphase-meter"
    public static let title = "Enphase consumption meter"
    public static let role = Role.grid
    public static let hint = Enphase.hint + " The gateway needs its consumption CTs installed and enabled."
    public static let setup = Enphase.setup
    public static let tokenHelp: String? = Enphase.tokenHelp
    public static let ports = [443, 80]

    let host: String
    let token: String?
    public init(host: String) { self.init(host: host, token: nil) }
    public init(host: String, token: String?) {
        self.host = host
        self.token = token
    }

    public func read() async throws -> Reading {
        try Self.reading(meters: try await Enphase.meters(host, token: token))
    }

    static func reading(meters: [String: JSONValue]) throws -> Reading {
        func phases(_ m: JSONValue) -> String? {
            let channels = m["channels"].array.compactMap { $0["activePower"].double }
            guard channels.count > 1 else { return nil }
            return channels.enumerated().map { "L\($0 + 1) \(Format.watts($1))" }.joined(separator: " · ")
        }
        if let net = meters["net-consumption"], let watts = net["activePower"].double {
            // Delivered to the house is import; received from it is export.
            let imported = net["actEnergyDlvd"].double.map { $0 / 1000 }
            let exported = net["actEnergyRcvd"].double.map { $0 / 1000 }
            return Reading(power: watts, energyIn: imported, energyOut: exported, summary: phases(net))
        }
        if let total = meters["total-consumption"], let use = total["activePower"].double {
            // No import/export counters this way: energy comes from power over time.
            let produced = meters["production"]?["activePower"].double ?? 0
            return Reading(power: use - max(0, produced), summary: "From use − production")
        }
        throw DeviceError("the gateway reports no consumption CTs")
    }
}

extension Discovery {
    /// Found devices that take a token (an Enphase gateway), read once with it; the
    /// gateway's consumption meter is added when it has one. Throws, with where to get
    /// a token, when one is needed and missing or refused.
    public static func confirmTokens(_ found: [Found], token: String?) async throws -> [Found] {
        let token = token.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        var result: [Found] = []
        for f in found {
            result.append(f)
            guard let type = Drivers.type(for: f.kind), let help = type.tokenHelp else { continue }
            do {
                _ = try await type.init(host: f.host, token: token).read()
            } catch {
                throw DeviceError(token == nil
                    ? "Found \(article(f.title)) at \(f.host). It wants a token. \(help)"
                    : "\(f.title) at \(f.host) doesn't accept that token (\(error.localizedDescription)). \(help)")
            }
            if f.kind == EnphaseGateway.kind, let meter = try? await EnphaseMeter(host: f.host, token: token).read() {
                result.append(Found(kind: EnphaseMeter.kind, title: EnphaseMeter.title, host: f.host,
                                    description: "connected · \(Format.watts(meter.power)) now"))
            }
        }
        return result
    }
}
