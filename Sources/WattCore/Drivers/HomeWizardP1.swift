import Foundation

/// HomeWizard P1 Meter on a digital electricity meter, local API v1 (no authentication).
/// Enable it in the HomeWizard Energy app: Settings → Meters → your meter → Local API.
public struct HomeWizardP1: Driver {
    public static let kind = "homewizard-p1"
    public static let title = "HomeWizard P1 Meter"
    public static let role = Role.grid
    public static let hint = "Is the Local API switched on in the HomeWizard Energy app?"
    public static let setup = "in the HomeWizard Energy app, Settings → Meters → your P1 Meter → Local API → on."

    let host: String

    public init(host: String) { self.host = host }

    /// The P1 Meter answers /api with its product type, once its Local API is on.
    public static let probe: Probe? = Probe(port: 80, path: "/api") { data in
        guard let info = try? JSONDecoder().decode([String: String].self, from: data),
              info["product_type"] == "HWE-P1" else { return nil }
        return "\(info["product_name"] ?? "P1 Meter") · firmware \(info["firmware_version"] ?? "?")"
    }

    private struct Payload: Decodable {
        let activePowerW: Double                    // net: + importing, − exporting
        let activePowerL1W: Double?
        let activePowerL2W: Double?
        let activePowerL3W: Double?
        let totalPowerImportKwh: Double
        let totalPowerExportKwh: Double
        let activePowerAverageW: Double?            // current quarter-hour average (Belgium)
        let montlyPowerPeakW: Double?               // sic: the API spells it "montly"
        let montlyPowerPeakTimestamp: Int?          // YYMMDDhhmmss
        let wifiStrength: Int?
        let external: [External]?
    }

    private struct External: Decodable {
        let type: String
        let value: Double?
        let unit: String?
    }

    public func read() async throws -> Reading {
        let d = try await HTTP.json(Payload.self, from: "http://\(host)/api/v1/data", snakeCase: true)

        let phases = [d.activePowerL1W, d.activePowerL2W, d.activePowerL3W]
            .enumerated().compactMap { i, w in w.map { "L\(i + 1) \(Format.watts($0))" } }
        var details: [Detail] = []
        if let avg = d.activePowerAverageW {
            details.append(Detail("Quarter-hour", "\(Format.watts(avg)) average so far"))
        }
        if let peak = d.montlyPowerPeakW {
            let when = Self.peakTime(d.montlyPowerPeakTimestamp).map { " · " + Format.shortDateTime($0) } ?? ""
            details.append(Detail("Month peak", String(format: "%.2f kW", peak / 1000) + when))
        }
        details.append(Detail("Meter", "\(Format.kWh(d.totalPowerImportKwh, digits: 1)) imported · "
                                      + "\(Format.kWh(d.totalPowerExportKwh, digits: 1)) exported"))
        if let gas = d.external?.first(where: { $0.type == "gas_meter" }), let value = gas.value {
            details.append(Detail("Gas", String(format: "%.3f %@", value, gas.unit ?? "m³")))
        }
        if let wifi = d.wifiStrength {
            details.append(Detail("Wi-Fi", wifi < 40 ? "\(wifi) % · weak signal" : "\(wifi) %", warning: wifi < 40))
        }

        return Reading(
            power: d.activePowerW,
            energyIn: d.totalPowerImportKwh,
            energyOut: d.totalPowerExportKwh,
            summary: phases.isEmpty ? nil : phases.joined(separator: " · "),
            details: details,
            demand: d.activePowerAverageW.map {
                Demand(average: $0, monthPeak: d.montlyPowerPeakW, monthPeakTime: Self.peakTime(d.montlyPowerPeakTimestamp))
            })
    }

    public func info() async throws -> [Detail] {
        let i = try await HTTP.json([String: String].self, from: "http://\(host)/api")
        return [
            Detail("Product", "\(i["product_name"] ?? "—") (\(i["product_type"] ?? "—"))"),
            Detail("Serial", i["serial"] ?? "—"),
            Detail("Firmware", i["firmware_version"] ?? "—"),
            Detail("API", i["api_version"] ?? "—"),
        ]
    }

    /// The API gives the monthly peak time as a YYMMDDhhmmss number.
    static func peakTime(_ stamp: Int?) -> Date? {
        guard let stamp else { return nil }
        let digits = String(stamp)
        let f = DateFormatter()
        f.dateFormat = "yyMMddHHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: String(repeating: "0", count: max(0, 12 - digits.count)) + digits)
    }
}
