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

    public var id: String { name }

    public init(name: String, kind: String, host: String, role: Role? = nil) {
        self.name = name
        self.kind = kind
        self.host = host
        self.role = role
    }
}

/// ~/.config/wattbar/config.json:  { "devices": [ { "name", "kind", "host", "role"? } ] }
public struct Config: Codable, Sendable {
    public var devices: [DeviceConfig] = []

    public init(devices: [DeviceConfig] = []) { self.devices = devices }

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
    }

    /// Resolve each entry to a driver. Unknown kinds are an error, so typos surface.
    public func resolve() throws -> [Device] {
        try devices.map(Device.init)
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
