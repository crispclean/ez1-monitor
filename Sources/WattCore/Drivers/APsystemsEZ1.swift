import Foundation

/// APsystems EZ1 microinverter (EZ1-M, EZ1-H …), Local API on port 8050.
/// Enable it in the AP EasyPower app: Settings → Local Mode → Continuous.
public struct APsystemsEZ1: PowerControl {
    public static let kind = "apsystems-ez1"
    public static let title = "APsystems EZ1"
    public static let role = Role.solar
    public static let hint = "Is Local Mode on in the AP EasyPower app? The inverter also switches off when there's no sun."
    public static let setup = "in the AP EasyPower app, connect to the inverter nearby (Bluetooth), then Settings → Local Mode → Continuous. The app shows the inverter's IP address there."

    let host: String

    public init(host: String) { self.host = host }

    public static let probe: Probe? = Probe(port: 8050, path: "/getDeviceInfo") { data in
        guard let body = try? JSONDecoder().decode(Envelope<[String: String]>.self, from: data),
              body.message == "SUCCESS", let id = body.data["deviceId"] else { return nil }
        return [body.data["devVer"], id].compactMap { $0 }.joined(separator: " · ")
    }

    private struct Envelope<T: Decodable>: Decodable {
        let data: T
        let message: String
    }

    private struct Output: Decodable {
        let p1, p2: Double         // watts per DC input
        let e1, e2: Double         // kWh since the inverter started this morning
        let te1, te2: Double       // lifetime kWh
    }

    private static let alarmNames = [
        "og": "Off-grid (no grid connection)",
        "isce1": "Panel 1 input short circuit",
        "isce2": "Panel 2 input short circuit",
        "oe": "Output fault",
    ]

    private func get<T: Decodable>(_ endpoint: String, _ type: T.Type = T.self) async throws -> T {
        let body = try await HTTP.json(Envelope<T>.self, from: "http://\(host):8050/\(endpoint)")
        guard body.message == "SUCCESS" else { throw DeviceError("\(endpoint) failed") }
        return body.data
    }

    public func read() async throws -> Reading {
        let o = try await get("getOutputData", Output.self)
        let alarms = (try? await get("getAlarm", [String: String].self))
            .map { $0.filter { $0.value == "1" }.map { Self.alarmNames[$0.key] ?? $0.key }.sorted() } ?? []
        let lifetime = o.te1 + o.te2, today = o.e1 + o.e2
        return Reading(
            power: o.p1 + o.p2,
            energyIn: lifetime,
            // e1/e2 count from this morning's start-up: lifetime minus them is the
            // lifetime total when the inverter started today.
            energyInAtDayStart: lifetime - today,
            summary: "Panel 1 \(Format.watts(o.p1)) · Panel 2 \(Format.watts(o.p2))",
            details: [
                Detail("Today", Format.kWh(today, digits: 3) + " since start-up"),
                Detail("Lifetime", Format.kWh(lifetime, digits: 1)),
            ],
            alarms: alarms)
    }

    public func info() async throws -> [Detail] {
        let i = try await get("getDeviceInfo", [String: String].self)
        return [
            Detail("Device ID", i["deviceId"] ?? "—"),
            Detail("Firmware", i["devVer"] ?? "—"),
            Detail("Wi-Fi", "\(i["ssid"] ?? "—") (\(i["ipAddr"] ?? host))"),
            Detail("Power range", "\(i["minPower"] ?? "?")–\(i["maxPower"] ?? "?") W"),
            Detail("Limit", "\(try await powerLimit()) W"),
            Detail("Output", try await isOn() ? "on" : "off"),
        ]
    }

    // MARK: PowerControl

    public func isOn() async throws -> Bool {
        try await get("getOnOff", [String: String].self)["status"] == "0"  // "0" = on, "1" = off
    }

    public func setOn(_ on: Bool) async throws {
        _ = try await get("setOnOff?status=\(on ? 0 : 1)", [String: String].self)
    }

    public func powerLimit() async throws -> Int {
        Int(try await get("getMaxPower", [String: String].self)["maxPower"] ?? "") ?? 0
    }

    public func powerLimitRange() async throws -> ClosedRange<Int> {
        let i = try await get("getDeviceInfo", [String: String].self)
        return (Int(i["minPower"] ?? "") ?? 30)...(Int(i["maxPower"] ?? "") ?? 800)
    }

    public func setPowerLimit(_ watts: Int) async throws {
        _ = try await get("setMaxPower?p=\(watts)", [String: String].self)
    }
}
