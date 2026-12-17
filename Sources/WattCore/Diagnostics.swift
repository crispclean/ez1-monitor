import Foundation

/// What devices answered, recorded while a diagnostics report reads them: with a
/// driver built from documentation, the raw answer says what to fix.
public final class Traffic: @unchecked Sendable {
    @TaskLocal static var current: Traffic?

    private let lock = NSLock()
    private var entries: [String] = []
    /// Longest answer kept, in characters.
    static let limit = 4000

    init() {}

    var lines: [String] { lock.withLock { entries } }

    func record(_ line: String) {
        lock.withLock { entries.append(line) }
    }

    /// Records the request, inside `Traffic.$current.withValue`, and passes the result on.
    static func http(_ url: String, _ result: Result<Data, DeviceError>) {
        guard let current else { return }
        switch result {
        case .success(let data): current.record("GET \(url)\n\(text(data))")
        case .failure(let error): current.record("GET \(url)\n→ \(error.message)")
        }
    }

    static func modbus(_ host: String, port: Int, unit: UInt8, address: Int, count: Int, _ result: Result<[UInt16], Error>) {
        guard let current else { return }
        let request = "Modbus \(host):\(port) unit \(unit), registers \(address)–\(address + count - 1)"
        switch result {
        case .success(let registers):
            current.record(request + "\n" + registers.map { String(format: "%04x", $0) }.joined(separator: " "))
        case .failure(let error): current.record(request + "\n→ \(error.localizedDescription)")
        }
    }

    static func text(_ data: Data) -> String {
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "(empty answer)" }
        return s.count > limit ? s.prefix(limit) + " … (\(data.count) bytes)" : s
    }
}

/// A report to copy into a message to whoever helps you: versions, recording, and per
/// device what it answered. No tokens or Wi-Fi names; it does hold the devices'
/// addresses and serial numbers.
public enum Diagnostics {
    public static func report(config: Config = .load(), now: Date = .now) async -> String {
        var out: [String] = []
        out.append("WattBar diagnostics, \(Format.shortDateTime(now))")
        out.append(system())
        if let network = Discovery.localNetwork() { out.append("Network: \(network.label)") }
        out.append(recording(now: now))
        out.append(prices(config.prices))

        out.append("")
        out.append(config.devices.isEmpty ? "No devices added." : "Devices (\(config.devices.count)):")
        let sections = await withTaskGroup(of: (Int, String).self) { group in
            for (i, device) in config.devices.enumerated() {
                group.addTask { (i, await section(device)) }
            }
            return await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        for i in config.devices.indices { out.append(sections[i] ?? "") }

        let log = loggerLines()
        if !log.isEmpty {
            out.append("")
            out.append("Logger, last events:")
            out += log.map { "  " + $0 }
        }
        return redact(out.joined(separator: "\n"), tokens: config.devices.compactMap(\.token)) + "\n"
    }

    /// Wi-Fi names devices report ("ssid", "wifi_ssid", "SSID" …), to leave them out.
    static func wifiNames(in text: String) -> Set<String> {
        let pattern = #""[A-Za-z_]*(?i:ssid)"\s*:\s*"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return Set(regex.matches(in: text, range: range).compactMap { m in
            Range(m.range(at: 1), in: text).map { String(text[$0]) }
        })
    }

    static func system() -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var arch = "Intel"
        #if arch(arm64)
        arch = "Apple silicon"
        #endif
        let install = Updates.homebrew != nil ? "Homebrew" : "not through Homebrew"
        return "WattBar \(wattBarVersion) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · \(arch) · \(install)"
    }

    static func recording(now: Date) -> String {
        let state = LoggerService.isInstalled ? (LoggerService.isRunning ? "on" : "on, but not running") : "off"
        guard let db = try? Database(readOnly: true) else { return "Recording: \(state), no history yet" }
        let stats = db.stats()
        var line = "Recording: \(state)"
        if let first = db.firstReading() { line += ", history since \(Format.shortDateTime(first))" }
        for s in stats {
            let ago = Int(now.timeIntervalSince(s.last) / 60)
            line += "\n  \(s.device): \(s.count) readings, last \(Format.shortDateTime(s.last))"
                + (ago > 5 ? " (\(ago) min ago)" : "")
        }
        return line
    }

    static func prices(_ prices: Prices?) -> String {
        guard let prices else { return "Prices: none" }
        func kind(_ rate: Rate) -> String {
            if case .fixed = rate { return "fixed" }
            return "market formula"
        }
        return "Prices: import \(kind(prices.importRate)), export \(kind(prices.exportRate))"
            + (prices.usesMarket ? ", \(prices.zone), \(prices.billing == .quarter ? "per quarter-hour" : "monthly")" : "")
            + (prices.capacityPrice != nil ? ", capacity tariff" : "")
    }

    /// One device: what it is, whether it answered, what it said, and why not.
    static func section(_ config: DeviceConfig) async -> String {
        let type = Drivers.type(for: config.kind)
        let role = config.role ?? type?.role
        var lines = ["", "\(config.name): \(type?.title ?? "unknown") (\(config.kind)) at \(config.host)"
                     + (role.map { " · \($0.title.lowercased())" } ?? "")
                     + (config.token != nil ? " · with token" : "")]
        guard let device = try? Device(config) else {
            lines.append("  Unknown kind: this WattBar doesn't know \(config.kind).")
            return lines.joined(separator: "\n")
        }
        let traffic = Traffic()
        let start = Date.now
        let (result, info) = await Traffic.$current.withValue(traffic) {
            let result = await device.read()
            guard case .success = result else { return (result, [Detail]()) }   // not twice for nothing
            return (result, (try? await device.driver.info()) ?? [])
        }
        let seconds = String(format: "%.1f", Date.now.timeIntervalSince(start))
        switch result {
        case .success(let r):
            lines.append("  Answers (\(seconds) s): " + describe(r))
            if let summary = r.summary { lines.append("  " + summary) }
            lines += (r.details + info).map { "  \($0.label): \($0.value)" + ($0.warning ? " (warning)" : "") }
            lines += r.alarms.map { "  Alarm: \($0)" }
        case .failure(let error):
            lines.append("  Doesn't answer (\(seconds) s): \(error.message)")
            let why = await Discovery.diagnose(config.host, kinds: type.map { [$0] })
            lines.append("  Why: \(why.summary)")
        }
        let raw = traffic.lines
        if !raw.isEmpty {
            lines.append("  What it sent:")
            lines += raw.map { indent($0, by: "    ") }
        }
        return lines.joined(separator: "\n")
    }

    static func describe(_ r: Reading) -> String {
        var parts = [Format.watts(r.power)]
        if let e = r.energyIn { parts.append("in \(Format.kWh(e, digits: 3))") }
        if let e = r.energyOut { parts.append("out \(Format.kWh(e, digits: 3))") }
        if let e = r.energyInAtDayStart { parts.append("at day start \(Format.kWh(e, digits: 3))") }
        if let soc = r.stateOfCharge { parts.append("charge \(Int(soc.rounded())) %") }
        return parts.joined(separator: ", ")
    }

    /// The logger's last events (online, offline, errors), without its start-up lines.
    static func loggerLines(count: Int = 12) -> [String] {
        guard let text = try? String(contentsOf: LoggerService.logFile, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("wattbar: logging ") }
        return Array(lines.suffix(count))
    }

    static func indent(_ text: String, by prefix: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { prefix + $0 }.joined(separator: "\n")
    }

    /// Tokens never leave, in case a device echoes one back; nor the Wi-Fi's name.
    static func redact(_ text: String, tokens: [String]) -> String {
        let withoutTokens = tokens.filter { $0.count >= 8 }.reduce(text) { $0.replacingOccurrences(of: $1, with: "<token>") }
        return wifiNames(in: withoutTokens).filter { $0.count >= 2 }
            .reduce(withoutTokens) { $0.replacingOccurrences(of: $1, with: "<Wi-Fi name>") }
    }
}
