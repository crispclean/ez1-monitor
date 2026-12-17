import Foundation
import Testing
@testable import WattCore

@Suite struct SetupTests {
    @Test func ncVerdicts() {
        #expect(Ports.parse("Connection to 192.168.1.6 port 80 [tcp/http] succeeded!") == .open)
        #expect(Ports.parse("nc: connectx to 192.168.1.6 port 502 (tcp) failed: Connection refused") == .refused)
        #expect(Ports.parse("nc: connectx to 192.168.1.77 port 502 (tcp) failed: Operation timed out") == .silent)
        #expect(Ports.parse("") == .silent)
    }

    @Test func arpTableSkipsIncomplete() {
        let table = """
            ? (192.168.1.1) at 18:69:45:8c:1b:e7 on en0 ifscope [ethernet]
            ? (192.168.1.39) at (incomplete) on en0 ifscope [ethernet]
            ? (192.168.1.50) at 5c:2f:af:4a:5e:5c on en0 ifscope [ethernet]
            """
        #expect(Ports.parseARP(table) == ["192.168.1.1", "192.168.1.50"])
    }

    @Test func hostWithPort() {
        #expect(Ports.split("192.168.1.50:6607") == ("192.168.1.50", 6607))
        #expect(Ports.split("192.168.1.50").port == nil)
    }

    @Test func huaweiModelString() {
        // "SUN2000-5KTL" padded with zeros, two characters per register
        let bytes = Array("SUN2000-5KTL".utf8) + [0, 0, 0, 0]
        let registers = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
        #expect(HuaweiSUN2000.text(registers[...]) == "SUN2000-5KTL")
        #expect(HuaweiSUN2000.text([0, 0][...]) == "")
    }

    @Test func huaweiMeterAndBatteryShareTheInvertersSetup() {
        let kinds = Discovery.distinctSetups(Drivers.all).map { $0.kind }
        #expect(kinds == ["apsystems-ez1", "homewizard-p1", "huawei-sun2000", "fronius", "sma-inverter", "shelly-em",
                          "enphase-envoy"])
    }

    @Test func openModbusPortWithoutDataMeansRestricted() {
        let d = Discovery.explain(host: "192.168.1.50", kinds: [HuaweiSUN2000.self],
                                  ports: [502: .open, 6607: .refused], present: true)
        #expect(d.summary.contains("Enable (unrestricted)"))
        #expect(d.setup.isEmpty)
    }

    @Test func refusedPortGivesTheSetupSteps() {
        let d = Discovery.explain(host: "192.168.1.50", kinds: [HuaweiSUN2000.self],
                                  ports: [502: .refused, 6607: .refused], present: true)
        #expect(d.summary.contains("refuses connections on ports 502 and 6607"))
        #expect(d.setup.map(\.title) == ["Huawei SUN2000"])
        #expect(d.text.contains("Modbus TCP → Enable (unrestricted)"))
    }

    @Test func otherWebDeviceIsNamed() {
        let d = Discovery.explain(host: "192.168.1.1", kinds: Discovery.distinctSetups(Drivers.all),
                                  ports: [80: .open, 8050: .refused, 502: .refused, 6607: .refused], present: true)
        #expect(d.summary.contains("isn't a device WattBar knows (HomeWizard P1 Meter, Fronius inverter"))
        #expect(Discovery.article("APsystems EZ1") == "an APsystems EZ1")
    }

    @Test func nothingThereSuggestsTheRouterAndTheNight() {
        let d = Discovery.explain(host: "192.168.1.77", kinds: [APsystemsEZ1.self],
                                  ports: [8050: .silent], present: false)
        #expect(d.summary.hasPrefix("Nothing answers at 192.168.1.77"))
        #expect(d.summary.contains("no sun"))
        #expect(d.setup.isEmpty)
    }

    @Test func addressOnAnotherNetwork() {
        let d = Discovery.explain(host: "192.168.1.6", kinds: [HomeWizardP1.self], ports: [80: .silent],
                                  present: false, otherNetwork: "172.20.10.0/28")
        #expect(d.summary.contains("isn't on this Mac's network (172.20.10.0/28)"))
        #expect(d.summary.contains("hotspot"))
    }

    @Test func deviceThatIgnoresThePort() {
        let d = Discovery.explain(host: "192.168.1.50", kinds: [HomeWizardP1.self],
                                  ports: [80: .silent], present: true)
        #expect(d.summary.contains("doesn't answer on port 80"))
        #expect(d.setup.count == 1)
    }
}
