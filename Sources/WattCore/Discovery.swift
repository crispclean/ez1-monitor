import Darwin
import Foundation

/// A supported device that answered during a network scan.
public struct Found: Sendable, Identifiable, Hashable {
    public let kind: String
    public let title: String
    public let host: String
    public let description: String
    public var id: String { "\(kind)@\(host)" }
}

/// Finds supported devices by asking every address on the Mac's network the
/// question each driver's `probe` describes.
public enum Discovery {
    /// The addresses to scan: the Mac's own IPv4 network, at most a /24.
    public static func localNetwork() -> (hosts: [String], label: String)? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }

        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en"), flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let maskAddr = entry.pointee.ifa_netmask else { continue }
            func ipv4(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            let own = ipv4(addr)
            guard own >> 16 != 0xA9FE else { continue }                // 169.254.x.x: no DHCP
            let mask = max(ipv4(maskAddr), 0xFFFF_FF00)                // larger networks: scan our /24
            let network = own & mask
            let hosts = (network + 1..<(network | ~mask)).filter { $0 != own }.map(dotted)
            let prefix = mask.nonzeroBitCount
            return (hosts, "\(dotted(network))/\(prefix)")
        }
        return nil
    }

    static func dotted(_ ip: UInt32) -> String {
        "\(ip >> 24).\(ip >> 16 & 0xFF).\(ip >> 8 & 0xFF).\(ip & 0xFF)"
    }

    /// Ask every address on the network; takes a few seconds. Finds web APIs on every
    /// address, then Modbus inverters (Huawei, SMA) among the addresses that exist.
    public static func scan() async -> [Found] {
        guard let network = localNetwork() else { return [] }
        let probes = Drivers.all.compactMap { type in type.probe.map { (type, $0) } }
        var requests: [(type: any Driver.Type, probe: Probe, host: String)] = []
        for host in network.hosts {
            for (type, probe) in probes { requests.append((type, probe, host)) }
        }
        let answers = await fetchAll(requests.map { r in
            "http://\(r.host)\(r.probe.port == 80 ? "" : ":\(r.probe.port)")\(r.probe.path)"
        })
        let web = answers.compactMap { index, data in
            let r = requests[index]
            return r.probe.identify(data).map { Found(kind: r.type.kind, title: r.type.title, host: r.host, description: $0) }
        }
        // The web scan has knocked on every address, so the ARP table now lists the
        // devices that exist; only those are asked about Modbus.
        async let modbus = modbusScan(among: Set(network.hosts).subtracting(web.map(\.host)))
        let withCompanions = await addingCompanions(web)
        return (withCompanions + (await modbus))
        .sorted { ($0.host.split(separator: ".").compactMap { Int($0) }.last ?? 0)
            < ($1.host.split(separator: ".").compactMap { Int($0) }.last ?? 0) }
    }

    /// A meter or battery read through a found inverter, listed after it.
    static func addingCompanions(_ found: [Found]) async -> [Found] {
        let extra = await withTaskGroup(of: (Int, [Found]).self) { group in
            for (i, f) in found.enumerated() {
                guard let type = Drivers.type(for: f.kind) else { continue }
                group.addTask { (i, await type.companions(host: f.host)) }
            }
            return await group.reduce(into: [Int: [Found]]()) { $0[$1.0] = $1.1 }
        }
        return found.enumerated().flatMap { i, f in [f] + (extra[i] ?? []) }
    }

    /// Fetch many URLs with a single parallel curl (see `HTTP.get` for why curl),
    /// returning the bodies that arrived, by index.
    static func fetchAll(_ urls: [String]) async -> [Int: Data] {
        await Task.detached { () -> [Int: Data] in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wattbar-scan-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            var args = ["-s", "--parallel", "--parallel-max", "256", "--connect-timeout", "1", "--max-time", "3"]
            for (i, url) in urls.enumerated() {
                args += ["-o", dir.appendingPathComponent("\(i)").path, url]
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = args
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return [:] }
            process.waitUntilExit()

            var out: [Int: Data] = [:]
            for i in urls.indices {
                if let data = try? Data(contentsOf: dir.appendingPathComponent("\(i)")), !data.isEmpty {
                    out[i] = data
                }
            }
            return out
        }.value
    }
}
