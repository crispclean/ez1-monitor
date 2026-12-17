import Foundation

// Helping people add a device: recognising what's at an address, finding Huawei
// inverters (which speak Modbus, not HTTP) in a scan, and explaining why a device
// doesn't answer.

/// What a TCP port did when WattBar knocked.
public enum PortState: Sendable, Equatable {
    /// Accepts connections: something listens there.
    case open
    /// Refused at once: a device is at that address, but nothing listens on the port.
    case refused
    /// No reply at all: no device at that address, or one that ignores the port.
    case silent
}

public enum Ports {
    /// Knock on a TCP port, through Apple's /usr/bin/nc (see `HTTP.get` on why).
    public static func check(_ host: String, port: Int, timeout: Int = 2) async -> PortState {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
            process.arguments = ["-vz", "-G", String(timeout), "-w", String(timeout), host, String(port)]
            let err = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = err
            do { try process.run() } catch { return .silent }
            let output = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return parse(output)
        }.value
    }

    /// nc's verdict: "… succeeded!", "… failed: Connection refused", or a timeout.
    static func parse(_ ncOutput: String) -> PortState {
        if ncOutput.contains("succeeded") { return .open }
        if ncOutput.contains("refused") { return .refused }
        return .silent
    }

    /// Addresses on the LAN that answered at the network level lately (the ARP table).
    /// After a scan has knocked on every address, these are the devices that exist.
    public static func neighbours() -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
        process.arguments = ["-an"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return parseARP(text)
    }

    /// "? (192.168.1.6) at 5c:2f:af:4a:5e:5c on en0 …"; "(incomplete)" entries didn't answer.
    static func parseARP(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").compactMap { line -> String? in
            guard !line.contains("incomplete"), let open = line.firstIndex(of: "("),
                  let close = line[open...].firstIndex(of: ")") else { return nil }
            return String(line[line.index(after: open)..<close])
        })
    }

    /// "192.168.1.50:6607" → ("192.168.1.50", 6607).
    static func split(_ host: String) -> (name: String, port: Int?) {
        let parts = host.split(separator: ":", maxSplits: 1).map(String.init)
        return (parts.first ?? host, parts.count > 1 ? Int(parts[1]) : nil)
    }
}

// MARK: - Recognising devices

extension Discovery {
    /// Every supported kind that answers at one address: an inverter, or a Huawei
    /// inverter with its power meter and battery.
    public static func identify(_ host: String) async -> [Found] {
        let (name, port) = Ports.split(host)
        let probes = Drivers.all.compactMap { type in type.probe.map { (type, $0) } }
            .filter { port == nil || $0.1.port == port }
        let urls = probes.map { "http://\(name)\($0.1.port == 80 ? "" : ":\($0.1.port)")\($0.1.path)" }
        let modbusPorts = port.map { [$0] } ?? HuaweiSUN2000.ports
        let modbus = Task { await modbusAt(name, ports: modbusPorts) }   // meanwhile
        let answers = await fetchAll(urls)
        let found = answers.compactMap { index, data -> Found? in
            let (type, probe) = probes[index]
            return probe.identify(data).map { Found(kind: type.kind, title: type.title, host: name, description: $0) }
        }
        return (await addingCompanions(found)) + (await modbus.value)
    }

    /// Modbus inverters on the addresses that exist: a scan only finds web APIs, and
    /// knocking on Modbus ports of every address would be slow.
    static func modbusScan(among hosts: Set<String>) async -> [Found] {
        let candidates = Ports.neighbours().intersection(hosts)
        return await withTaskGroup(of: [Found].self) { group in
            for host in candidates { group.addTask { await modbusAt(host, ports: HuaweiSUN2000.ports) } }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    /// The Modbus devices at an address, on the first port that's open: a Huawei
    /// inverter (with its meter and battery), or an SMA inverter.
    static func modbusAt(_ host: String, ports: [Int]) async -> [Found] {
        for port in ports {
            guard await Ports.check(host, port: port, timeout: 1) == .open else { continue }
            let address = port == 502 ? host : "\(host):\(port)"
            let huawei = await HuaweiSUN2000.identify(address)
            if !huawei.isEmpty { return huawei }
            let sma = await SMAInverter.identify(address)
            if !sma.isEmpty { return sma }
        }
        return []
    }
}

extension HuaweiSUN2000 {
    /// The inverter (model and serial number, registers 30000…30024) and the power
    /// meter and battery connected to it, if they report in.
    static func identify(_ host: String) async -> [Found] {
        guard let r = try? await registers(host: host, first: 30000, count: 25) else { return [] }
        let model = text(r[0..<15]), serial = text(r[15..<25])
        guard !model.isEmpty else { return [] }
        var found = [Found(kind: kind, title: title, host: host,
                           description: [model, serial].filter { !$0.isEmpty }.joined(separator: " · "))]
        if let m = try? await registers(host: host, first: HuaweiMeter.first, count: HuaweiMeter.count),
           let reading = try? HuaweiMeter.reading(from: m) {
            found.append(Found(kind: HuaweiMeter.kind, title: HuaweiMeter.title, host: host,
                               description: "connected · \(Format.watts(reading.power)) now"))
        }
        if let b = try? await registers(host: host, first: HuaweiLuna2000.first, count: HuaweiLuna2000.count),
           let reading = try? HuaweiLuna2000.reading(from: b),
           b[2] != 0 || (reading.stateOfCharge ?? 0) > 0 {   // status 0 and empty: no battery
            found.append(Found(kind: HuaweiLuna2000.kind, title: HuaweiLuna2000.title, host: host,
                               description: "\(reading.summary ?? "connected") · \(Int(reading.stateOfCharge ?? 0)) % charged"))
        }
        return found
    }

    /// A Modbus string: two ASCII characters per register, padded with zeros.
    static func text(_ registers: ArraySlice<UInt16>) -> String {
        let bytes = registers.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Explaining why a device doesn't answer

/// Why a device doesn't answer, and for the brands it may be, how to switch on the
/// local access WattBar uses.
public struct Diagnosis: Sendable, Equatable {
    public struct Setup: Sendable, Equatable, Identifiable {
        public let title: String
        public let steps: String
        public var id: String { title }
    }

    public let summary: String
    public var setup: [Setup] = []

    /// For the command line, or to copy into a message.
    public var text: String {
        ([summary] + setup.map { "\($0.title): \($0.steps)" }).joined(separator: "\n")
    }
}

extension Discovery {
    /// Why nothing (of these kinds) answers at an address, and what to do about it.
    public static func diagnose(_ host: String, kinds: [any Driver.Type]? = nil) async -> Diagnosis {
        let (name, explicitPort) = Ports.split(host)
        let kinds = distinctSetups(kinds ?? Drivers.all)
        let ports = explicitPort.map { [$0] } ?? Array(Set(kinds.flatMap { $0.ports })).sorted()
        let states = await withTaskGroup(of: (Int, PortState).self) { group in
            for port in ports { group.addTask { (port, await Ports.check(name, port: port)) } }
            return await group.reduce(into: [Int: PortState]()) { $0[$1.0] = $1.1 }
        }
        // An address outside the Mac's network: on a hotspot, a guest network, another Wi-Fi.
        let network = localNetwork()
        let elsewhere = network.flatMap { $0.hosts.contains(name) || !name.allSatisfy({ $0.isNumber || $0 == "." }) ? nil : $0.label }
        return explain(host: name, kinds: kinds, ports: states, present: Ports.neighbours().contains(name),
                       otherNetwork: elsewhere)
    }

    /// One kind per way of switching it on: Huawei's meter and battery go through the inverter.
    /// Kinds without a port (cloud ones, like the Huawei Kiosk) say nothing about a device on the network.
    static func distinctSetups(_ kinds: [any Driver.Type]) -> [any Driver.Type] {
        var seen = Set<String>()
        return kinds.filter { !$0.ports.isEmpty && seen.insert($0.setup).inserted }
    }

    /// "an APsystems EZ1", "a Huawei SUN2000".
    static func article(_ title: String) -> String { ("AEIOU".contains(title.prefix(1)) ? "an " : "a ") + title }

    /// The message, from how each port answered and whether the address exists at all.
    static func explain(host: String, kinds: [any Driver.Type], ports: [Int: PortState], present: Bool,
                        otherNetwork: String? = nil) -> Diagnosis {
        func list(_ ps: [Int]) -> String {
            (ps.count == 1 ? "port " : "ports ") + ps.map { String($0) }.joined(separator: " and ")
        }
        let open = ports.filter { $0.value == .open }.map { $0.key }.sorted()
        let refused = ports.filter { $0.value == .refused }.map { $0.key }.sorted()
        let single: (any Driver.Type)? = kinds.count == 1 ? kinds[0] : nil

        if !open.isEmpty {
            // The kinds that use those ports; an unusual port given by hand could be any.
            let matching = kinds.filter { !Set($0.ports).isDisjoint(with: open) }
            let owners = matching.isEmpty ? kinds : matching
            if let single, let help = single.tokenHelp {
                return Diagnosis(summary: "\(host) answers on \(list(open)), but WattBar couldn't read \(article(single.title)) "
                    + "there. Is the token right and not expired? " + help)
            }
            if owners.contains(where: { $0.kind == HuaweiSUN2000.kind }) {
                return Diagnosis(summary: "\(host) accepts connections on \(list(open)), but sends no Modbus data. "
                    + "On a Huawei dongle, set Modbus TCP to Enable (unrestricted): in restricted mode it only "
                    + "answers the devices on its list.")
            }
            let names = owners.map { $0.title }
            let what = names.count == 1 ? article(names[0]) : "a device WattBar knows (\(names.joined(separator: ", ")))"
            var message = "Something at \(host) answers on \(list(open)), but it isn't \(what). "
                + "Check the address in your router's list of devices."
            if let single { message += " " + single.hint }
            return Diagnosis(summary: message)
        }
        if !refused.isEmpty || present {
            let summary = refused.isEmpty
                ? "There is a device at \(host), but it doesn't answer on \(list(ports.keys.sorted())). Is local access switched on?"
                : "There is a device at \(host), but it refuses connections on \(list(refused)): "
                    + "local access is switched off, or it's another device."
            return Diagnosis(summary: summary, setup: kinds.map { Diagnosis.Setup(title: $0.title, steps: $0.setup) })
        }
        if let otherNetwork {
            return Diagnosis(summary: "Nothing answers at \(host), and it isn't on this Mac's network (\(otherNetwork)). "
                + "Is the Mac on another Wi-Fi, a phone's hotspot or a guest network? Connect it to the network the device is on.")
        }
        let solar = kinds.contains { $0.role == .solar }
        return Diagnosis(summary: "Nothing answers at \(host). Check the IP address in your router's list of devices, "
            + "and that the device is on the same network as this Mac."
            + (solar ? " An inverter switches off when there's no sun." : ""))
    }
}
