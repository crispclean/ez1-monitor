import Foundation

/// Huawei FusionSolar plant, read from its public Kiosk link (no login, no installer rights).
/// In FusionSolar: Kiosk → copy the link. Host is "<server>/<kk value>", e.g.
/// "uni004eu5.fusionsolar.huawei.com/<kk>". This is the cloud's data, not the inverter's:
/// it updates about every 5 minutes, and Huawei could change the page without notice.
public struct HuaweiKiosk: Driver {
    public static let kind = "huawei-kiosk"
    public static let title = "Huawei FusionSolar (Kiosk)"
    public static let role = Role.solar
    public static let hint = "Is the Kiosk link still on in FusionSolar? Host is server/kk, e.g. uni004eu5.fusionsolar.huawei.com/<kk>."

    public static let setup = "in FusionSolar, open your plant, click Kiosk and copy the link. Host is server/kk: uni004eu5.fusionsolar.huawei.com/<value after kk=>. No local access is needed: this reads Huawei's cloud."

    let host: String

    public init(host: String) { self.host = host }

    private struct Envelope: Decodable {
        let success: Bool
        let data: String  // JSON, HTML-escaped (&quot;)
    }

    private struct Payload: Decodable {
        struct Kpi: Decodable {
            let realTimePower: Double   // kW
            let dailyEnergy: Double     // kWh
            let monthEnergy: Double
            let cumulativeEnergy: Double
        }
        let realKpi: Kpi
    }

    static func parse(_ body: Data) throws -> Reading {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: body), envelope.success else {
            throw DeviceError("Kiosk link rejected")
        }
        let json = envelope.data.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
        guard let k = (try? JSONDecoder().decode(Payload.self, from: Data(json.utf8)))?.realKpi else {
            throw DeviceError("unexpected response")
        }
        return Reading(
            power: k.realTimePower * 1000,
            energyIn: k.cumulativeEnergy,
            energyInAtDayStart: k.cumulativeEnergy - k.dailyEnergy,  // daily yield resets at midnight
            summary: "Cloud data, about 5 min behind",
            details: [
                Detail("Today", Format.kWh(k.dailyEnergy)),
                Detail("This month", Format.kWh(k.monthEnergy, digits: 1)),
                Detail("Lifetime", Format.kWh(k.cumulativeEnergy, digits: 1)),
            ])
    }

    public func read() async throws -> Reading {
        let parts = host.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw DeviceError("host must be server/kk") }
        let url = "https://\(parts[0])/rest/pvms/web/kiosk/v1/station-kiosk-file?kk=\(parts[1])"
        return try Self.parse(try await HTTP.get(url, timeout: 10))
    }
}
