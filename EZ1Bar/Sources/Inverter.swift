import Foundation

// MARK: - Configuration

/// Shared with the `ez1` CLI: ~/.config/ez1/config.json ({"host": …, "p1_host": …}).
/// `defaults write local.ez1.bar host|p1_host <ip>` overrides it for the app only.
enum Config {
    static var host: String { value("host") ?? "192.168.1.194" }
    static var p1Host: String? { value("p1_host") }

    private static func value(_ key: String) -> String? {
        if let v = UserDefaults.standard.string(forKey: key), !v.isEmpty { return v }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ez1/config.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json[key] as? String
    }
}

/// Requests go through Apple's /usr/bin/curl rather than URLSession: macOS Local
/// Network privacy silently blocks LAN access for unsigned helper apps like this.
func curl(_ url: String) async -> Data? {
    await Task.detached {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-sf", "-m", "4", url]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }.value
}

// MARK: - APsystems EZ1 (Local API, port 8050)

struct Reading: Decodable, Sendable {
    let p1, p2: Int            // watts per DC input
    let e1, e2: Double         // kWh since inverter start-up (≈ today)
    let te1, te2: Double       // lifetime kWh

    var watts: Int { p1 + p2 }
    var today: Double { e1 + e2 }
    var lifetime: Double { te1 + te2 }
}

enum Inverter {
    static let alarmNames = [
        "og": "Off-grid (no grid connection)",
        "isce1": "Panel 1 input short circuit",
        "isce2": "Panel 2 input short circuit",
        "oe": "Output fault",
    ]

    static func output(host: String) async -> Reading? {
        await get("getOutputData", host: host)
    }

    static func alarms(host: String) async -> [String]? {
        let raw: [String: String]? = await get("getAlarm", host: host)
        return raw.map { $0.filter { $0.value == "1" }.map { alarmNames[$0.key] ?? $0.key }.sorted() }
    }

    private struct Envelope<T: Decodable>: Decodable {
        let data: T
        let message: String
    }

    private static func get<T: Decodable & Sendable>(_ endpoint: String, host: String) async -> T? {
        guard let data = await curl("http://\(host):8050/\(endpoint)"),
              let body = try? JSONDecoder().decode(Envelope<T>.self, from: data),
              body.message == "SUCCESS" else { return nil }
        return body.data
    }
}

// MARK: - HomeWizard P1 Meter (local API v1)

struct GridReading: Decodable, Sendable {
    let activePowerW: Double                 // net: + importing, - exporting
    let activePowerL1W: Double?
    let activePowerL2W: Double?
    let activePowerL3W: Double?
    let totalPowerImportKwh: Double
    let totalPowerExportKwh: Double
    let activePowerAverageW: Double?         // current quarter-hour average (BE)
    let montlyPowerPeakW: Double?            // sic: the API spells it "montly"
    let montlyPowerPeakTimestamp: Int?       // YYMMDDhhmmss
    let wifiStrength: Int?                   // percent

    var watts: Int { Int(activePowerW.rounded()) }
    var phases: [Int] { [activePowerL1W, activePowerL2W, activePowerL3W].compactMap { $0.map { Int($0.rounded()) } } }

    var peakTime: Date? {
        guard let stamp = montlyPowerPeakTimestamp else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyMMddHHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let digits = String(stamp)
        return f.date(from: String(repeating: "0", count: max(0, 12 - digits.count)) + digits)
    }
}

enum HomeWizard {
    static func data(host: String) async -> GridReading? {
        guard let data = await curl("http://\(host)/api/v1/data") else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(GridReading.self, from: data)
    }
}
