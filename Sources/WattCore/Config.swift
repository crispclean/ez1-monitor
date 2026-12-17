import Foundation

public enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let env = ProcessInfo.processInfo.environment

    /// $WATTBAR_CONFIG or ~/.config/wattbar/config.json
    public static var config: URL {
        env["WATTBAR_CONFIG"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".config/wattbar/config.json")
    }

    /// $WATTBAR_DB or ~/.local/share/wattbar/history.db
    public static var database: URL {
        env["WATTBAR_DB"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".local/share/wattbar/history.db")
    }

    public static var dataDirectory: URL { database.deletingLastPathComponent() }

    // From when this project was `ez1-monitor`.
    static let legacyConfig = home.appendingPathComponent(".config/ez1/config.json")
    static let legacyDatabase = home.appendingPathComponent(".local/share/ez1/history.db")
}

public struct DeviceConfig: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var kind: String
    public var host: String
    /// Defaults to the driver's role; set it to use a meter for something else.
    public var role: Role?
    /// For devices that want one (an Enphase gateway with firmware 7 or later).
    public var token: String?

    public var id: String { name }

    public init(name: String, kind: String, host: String, role: Role? = nil, token: String? = nil) {
        self.name = name
        self.kind = kind
        self.host = host
        self.role = role
        self.token = token?.isEmpty == true ? nil : token
    }
}

/// ~/.config/wattbar/config.json:
/// { "devices": [ { "name", "kind", "host", "role"?, "token"? } ], "prices"?: { "import", "export", "capacity"? } }
public struct Config: Codable, Sendable {
    public var devices: [DeviceConfig] = []
    /// For euros next to kWh; none until you enter your tariff.
    public var prices: Prices?

    public init(devices: [DeviceConfig] = [], prices: Prices? = nil) {
        self.devices = devices
        self.prices = prices
    }

    public static func load() -> Config {
        if let data = try? Data(contentsOf: Paths.config),
           let config = try? JSONDecoder().decode(Config.self, from: data) {
            return config
        }
        if let legacy = importLegacy() {
            try? legacy.save()
            return legacy
        }
        return Config()
    }

    public func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: Paths.config.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try encoder.encode(self).write(to: Paths.config)
        // A device token is a password of sorts: only you may read the file then.
        if devices.contains(where: { $0.token != nil }) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Paths.config.path)
        }
    }

    /// Resolve each entry to a driver. Unknown kinds are an error, so typos surface.
    public func resolve() throws -> [Device] {
        try devices.map(Device.init)
    }

    // MARK: Editing (shared by `wattbar devices` and the app)

    /// "ez1", "p1", then "ez1-2" … for a kind like "apsystems-ez1".
    public func suggestedName(for kind: String) -> String {
        let base = kind.split(separator: "-").last.map(String.init) ?? kind
        var name = base, n = 2
        while devices.contains(where: { $0.name == name }) {
            name = "\(base)-\(n)"
            n += 1
        }
        return name
    }

    public mutating func add(_ device: DeviceConfig) throws {
        let name = device.name.trimmingCharacters(in: .whitespaces)
        let host = device.host.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw DeviceError("give the device a name") }
        guard !host.isEmpty else { throw DeviceError("enter the device's IP address") }
        guard !devices.contains(where: { $0.name == name }) else {
            throw DeviceError("a device named '\(name)' already exists")
        }
        let entry = DeviceConfig(name: name, kind: device.kind, host: host, role: device.role,
                                 token: device.token?.trimmingCharacters(in: .whitespacesAndNewlines))
        _ = try Device(entry)   // known kind
        devices.append(entry)
    }

    public mutating func remove(_ name: String) throws {
        guard devices.contains(where: { $0.name == name }) else { throw DeviceError("no device named '\(name)'") }
        devices.removeAll { $0.name == name }
    }

    /// Renames the device and its recorded history, which is stored by name.
    public mutating func rename(_ old: String, to new: String) throws {
        let new = new.trimmingCharacters(in: .whitespaces)
        guard let i = devices.firstIndex(where: { $0.name == old }) else { throw DeviceError("no device named '\(old)'") }
        guard !new.isEmpty else { throw DeviceError("give the device a name") }
        guard new == old || !devices.contains(where: { $0.name == new }) else {
            throw DeviceError("a device named '\(new)' already exists")
        }
        devices[i].name = new
        if FileManager.default.fileExists(atPath: Paths.database.path) {
            try Database(readOnly: false).renameDevice(old, to: new)
        }
    }

    /// ez1-monitor kept {"host", "p1_host"} in ~/.config/ez1/config.json.
    static func importLegacy() -> Config? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Paths.legacyConfig.path) || fm.fileExists(atPath: Paths.legacyDatabase.path)
        else { return nil }
        let old = (try? Data(contentsOf: Paths.legacyConfig))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        var config = Config(devices: [
            DeviceConfig(name: "ez1", kind: APsystemsEZ1.kind, host: old["host"] ?? "192.168.1.194"),
        ])
        if let p1 = old["p1_host"] {
            config.devices.append(DeviceConfig(name: "p1", kind: HomeWizardP1.kind, host: p1))
        }
        return config
    }
}
