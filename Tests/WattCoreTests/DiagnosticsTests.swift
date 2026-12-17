import Foundation
import Testing
@testable import WattCore

struct DiagnosticsTests {
    @Test func leavesOutTokensAndWiFiNames() {
        let text = """
            {"wifi_ssid":"Home Net","wifi_strength":30}
            {"data":{"ssid":"Home Net","ipAddr":"192.168.1.194"}}
            Wi-Fi: Home Net (192.168.1.194)
            Authorization echoed: abcdef123456789
            """
        let names = Diagnostics.wifiNames(in: text)
        #expect(names == ["Home Net"])
        let clean = Diagnostics.redact(text, tokens: ["abcdef123456789"])
        #expect(!clean.contains("Home Net"))
        #expect(!clean.contains("abcdef123456789"))
        #expect(clean.contains("Wi-Fi: <Wi-Fi name> (192.168.1.194)"))
        #expect(clean.contains("<token>"))
    }

    @Test func recordsOnlyWhileAReportReads() async {
        let url = "http://127.0.0.1:9/nothing"   // the discard port: refused
        let traffic = Traffic()
        _ = try? await HTTP.get(url, timeout: 1)
        await Traffic.$current.withValue(traffic) {
            _ = try? await HTTP.get(url, timeout: 1)
            _ = try? await Modbus.read(host: "127.0.0.1", port: 9, unit: 1, address: 32064, count: 2)
        }
        _ = try? await HTTP.get(url, timeout: 1)
        #expect(traffic.lines.count == 2)
        #expect(traffic.lines[0].hasPrefix("GET \(url)\n→ "))
        #expect(traffic.lines[1].hasPrefix("Modbus 127.0.0.1:9 unit 1, registers 32064–32065\n→ "))
    }

    @Test func shortensLongAnswers() {
        let long = Data(String(repeating: "x", count: Traffic.limit + 100).utf8)
        #expect(Traffic.text(long).hasSuffix("… (\(Traffic.limit + 100) bytes)"))
        #expect(Traffic.text(Data()) == "(empty answer)")
    }

    @Test func unknownKind() async {
        let text = await Diagnostics.section(DeviceConfig(name: "x", kind: "toaster", host: "10.0.0.9"))
        #expect(text.contains("x: unknown (toaster) at 10.0.0.9"))
        #expect(text.contains("doesn't know toaster"))
    }
}
