import Foundation

struct Reading: Decodable, Sendable {
    let p1, p2: Int            // watts per DC input
    let e1, e2: Double         // kWh since inverter start-up (≈ today)
    let te1, te2: Double       // lifetime kWh

    var watts: Int { p1 + p2 }
    var today: Double { e1 + e2 }
    var lifetime: Double { te1 + te2 }
}

/// The EZ1 Local API (enable "Local Mode" in the AP EasyPower app).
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

    /// Requests go through Apple's /usr/bin/curl rather than URLSession: macOS Local
    /// Network privacy silently blocks LAN access for unsigned helper apps like this.
    private static func curl(_ url: String) async -> Data? {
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
}
