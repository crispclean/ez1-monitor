import Foundation

/// Turns one brand's local API into `Reading`s. Adding a device type = one of these,
/// plus a line in `Drivers.all`.
public protocol Driver: Sendable {
    /// Identifier used in the config file, e.g. "apsystems-ez1".
    static var kind: String { get }
    /// Human name, e.g. "APsystems EZ1".
    static var title: String { get }
    static var role: Role { get }
    /// What to check when the device can't be reached.
    static var hint: String { get }
    /// How to switch on the local access WattBar uses, step by step.
    static var setup: String { get }
    /// The TCP ports it answers on, to tell why it doesn't.
    static var ports: [Int] { get }

    /// How to recognise this device when scanning the network, if possible.
    static var probe: Probe? { get }
    /// Whether it takes a token (`DeviceConfig.token`), and where to get one.
    static var tokenHelp: String? { get }

    init(host: String)
    init(host: String, token: String?)
    /// Devices reached through this one, found when it is: a meter or battery wired
    /// to an inverter.
    static func companions(host: String) async -> [Found]
    func read() async throws -> Reading
    /// Static facts for `wattbar info`: firmware, serial, Wi-Fi …
    func info() async throws -> [Detail]
}

public extension Driver {
    static var probe: Probe? { nil }
    static var ports: [Int] { probe.map { [$0.port] } ?? [] }
    static var tokenHelp: String? { nil }
    init(host: String, token: String?) { self.init(host: host) }
    static func companions(host: String) async -> [Found] { [] }
    func info() async throws -> [Detail] { [] }
}

/// A request to try on every address of the network, and a check on the answer.
public struct Probe: Sendable {
    public let port: Int
    public let path: String
    /// A short description if the answer comes from this kind of device, else nil.
    public let identify: @Sendable (Data) -> String?

    public init(port: Int, path: String, identify: @escaping @Sendable (Data) -> String?) {
        self.port = port
        self.path = path
        self.identify = identify
    }
}

/// Devices whose output can be switched or limited (inverters).
public protocol PowerControl: Driver {
    func isOn() async throws -> Bool
    func setOn(_ on: Bool) async throws
    func powerLimit() async throws -> Int
    func powerLimitRange() async throws -> ClosedRange<Int>
    func setPowerLimit(_ watts: Int) async throws
}

public enum Drivers {
    public static var all: [any Driver.Type] {
        [APsystemsEZ1.self, HomeWizardP1.self, HuaweiSUN2000.self, HuaweiMeter.self, HuaweiLuna2000.self,
         FroniusInverter.self, FroniusMeter.self, FroniusBattery.self, SMAInverter.self, ShellyEM.self,
         EnphaseGateway.self, EnphaseMeter.self, HuaweiKiosk.self]
    }

    public static func type(for kind: String) -> (any Driver.Type)? {
        all.first { $0.kind == kind }
    }
}

/// A configured device with its driver.
public struct Device: Sendable, Identifiable {
    public let config: DeviceConfig
    public let driver: any Driver
    public let role: Role

    public var id: String { config.name }
    public var name: String { config.name }
    public var host: String { config.host }
    public var title: String { type(of: driver).title }

    public init(_ config: DeviceConfig) throws {
        guard let type = Drivers.type(for: config.kind) else {
            throw DeviceError("unknown device kind '\(config.kind)' for \(config.name). Known kinds: "
                              + Drivers.all.map { $0.kind }.joined(separator: ", "))
        }
        self.config = config
        self.driver = type.init(host: config.host, token: config.token)
        self.role = config.role ?? type.role
    }

    /// Read, turning any failure into a message that says what to check.
    public func read() async -> Result<Reading, DeviceError> {
        do {
            return .success(try await driver.read())
        } catch {
            return .failure(DeviceError("cannot reach \(title) at \(host) (\(error.localizedDescription)). "
                                        + type(of: driver).hint))
        }
    }
}

// MARK: - HTTP

public enum HTTP {
    /// GET a URL from a device on the LAN.
    ///
    /// Requests go through Apple's /usr/bin/curl, not URLSession: macOS Local Network
    /// privacy silently blocks LAN access for background (launchd) processes and
    /// ad-hoc signed apps, but not for curl.
    ///
    /// `headers` go in through stdin, so a token doesn't show in the process list;
    /// `insecure` accepts the self-signed certificate devices serve HTTPS with.
    public static func get(_ url: String, timeout: Int = 4, headers: [String] = [], insecure: Bool = false) async throws -> Data {
        let result: Result<Data, DeviceError> = await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = ["-sS", "--fail", "-m", String(timeout)] + (insecure ? ["-k"] : [])
                + (headers.isEmpty ? [] : ["-H", "@-"]) + [url]
            let out = Pipe(), err = Pipe(), input = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = headers.isEmpty ? FileHandle.nullDevice : input
            do { try process.run() } catch { return .failure(DeviceError("\(error)")) }
            if !headers.isEmpty {
                input.fileHandleForWriting.write(Data((headers.joined(separator: "\n") + "\n").utf8))
                try? input.fileHandleForWriting.close()
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                let reason = message.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(DeviceError(reason.replacingOccurrences(of: "curl: ", with: "")))
            }
            return .success(data)
        }.value
        Traffic.http(url, result)   // only while a diagnostics report reads
        return try result.get()
    }

    public static func json<T: Decodable>(_ type: T.Type, from url: String, snakeCase: Bool = false) async throws -> T {
        let data = try await get(url)
        return try decode(type, from: data, snakeCase: snakeCase)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data, snakeCase: Bool = false) throws -> T {
        let decoder = JSONDecoder()
        if snakeCase { decoder.keyDecodingStrategy = .convertFromSnakeCase }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw DeviceError("unexpected response")
        }
    }
}
