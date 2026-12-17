import Foundation

/// Shelly energy meters with clamps on the grid cables: Pro 3EM and 3EM-63 (three
/// phases), Pro EM and EM Gen3 (first channel), and the first-generation EM and 3EM.
/// Local HTTP API, on by default; WattBar can't log in, so leave its password off.
public struct ShellyEM: Driver {
    public static let kind = "shelly-em"
    public static let title = "Shelly energy meter"
    public static let role = Role.grid
    public static let hint = "Is the Shelly on the same network, without a password? (Shelly app → device → Settings → Authentication off.)"
    public static let setup = "nothing to switch on: Shelly's local API is on by default. If you set a password (Settings → Authentication), switch it off. The clamps go on the grid cables, arrow towards the house, so import counts as positive."

    let host: String
    public init(host: String) { self.host = host }

    /// Every Shelly answers /shelly: generation 1 with "type", later ones with "gen".
    public static let probe: Probe? = Probe(port: 80, path: "/shelly") { data in
        guard let json = try? JSONValue(data) else { return nil }
        if let type = json["type"].string {   // generation 1
            return ["SHEM": "Shelly EM", "SHEM-3": "Shelly 3EM"][type]
        }
        guard let gen = json["gen"].double, gen >= 2 else { return nil }
        let app = json["app"].string ?? "", model = json["model"].string ?? ""
        guard app.contains("EM") || model.contains("EM") else { return nil }   // not a plug or relay
        return ["Shelly \(app.isEmpty ? model : app)", json["ver"].string ?? json["fw_id"].string].compactMap { $0 }.joined(separator: " · ")
    }

    public func read() async throws -> Reading {
        // Generation 2 and later; generation 1 has no /rpc.
        if let data = try? await HTTP.get("http://\(host)/rpc/Shelly.GetStatus"), let json = try? JSONValue(data),
           json["em:0"].exists || json["em1:0"].exists {
            return try Self.reading(rpc: json)
        }
        return try Self.reading(gen1: try JSONValue(try await HTTP.get("http://\(host)/status")))
    }

    /// Shelly.GetStatus: "em:0" (power per phase) and "emdata:0" (Wh counters), or
    /// "em1:0" / "em1data:0" for a single channel.
    static func reading(rpc json: JSONValue) throws -> Reading {
        let em = json["em:0"], data = json["emdata:0"]
        if let watts = em["total_act_power"].double {
            let phases = ["a", "b", "c"].enumerated().compactMap { i, p in
                em["\(p)_act_power"].double.map { "L\(i + 1) \(Format.watts($0))" }
            }
            return reading(watts: watts, imported: data["total_act"].double, exported: data["total_act_ret"].double,
                           phases: phases)
        }
        let em1 = json["em1:0"], data1 = json["em1data:0"]
        guard let watts = em1["act_power"].double else { throw DeviceError("unexpected response") }
        return reading(watts: watts, imported: data1["total_act_energy"].double,
                       exported: data1["total_act_ret_energy"].double, phases: [])
    }

    /// Generation 1 /status: "emeters" with power (W) and total / total_returned (Wh).
    /// A 3EM has three, one per phase; an EM's second channel measures something else.
    static func reading(gen1 json: JSONValue) throws -> Reading {
        let meters = json["emeters"].array
        guard !meters.isEmpty else { throw DeviceError("unexpected response") }
        let used = meters.count == 3 ? meters : [meters[0]]
        func sum(_ key: String) -> Double? {
            let values = used.compactMap { $0[key].double }
            return values.count == used.count ? values.reduce(0, +) : nil
        }
        let phases = used.count == 3
            ? used.enumerated().compactMap { i, m in m["power"].double.map { "L\(i + 1) \(Format.watts($0))" } } : []
        return reading(watts: sum("power") ?? 0, imported: sum("total"), exported: sum("total_returned"), phases: phases)
    }

    static func reading(watts: Double, imported: Double?, exported: Double?, phases: [String]) -> Reading {
        let (i, e) = (imported.map { $0 / 1000 }, exported.map { $0 / 1000 })
        var details: [Detail] = []
        if let i, let e {
            details.append(Detail("Meter", "\(Format.kWh(i, digits: 1)) imported · \(Format.kWh(e, digits: 1)) exported"))
        }
        return Reading(power: watts, energyIn: i, energyOut: e,
                       summary: phases.isEmpty ? nil : phases.joined(separator: " · "), details: details)
    }
}
