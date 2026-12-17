import Foundation
import Testing
@testable import WattCore

/// Parsing of Fronius, SMA, Shelly and Enphase answers, from the shapes their API
/// documentation gives. Not yet checked against real devices.
@Suite struct BrandsTests {
    func json(_ s: String) throws -> JSONValue { try JSONValue(Data(s.utf8)) }

    // MARK: Fronius

    @Test func froniusPowerFlow() throws {
        let data = try json("""
            {"Inverters": {"1": {"DT": 1, "E_Day": 5200, "E_Total": 15000000, "P": 2950}},
             "Site": {"E_Day": 5200, "E_Total": 15000000, "Mode": "meter", "P_Akku": null, "P_Grid": -1200.5,
                      "P_Load": -1750, "P_PV": 3010.2}}
            """)
        let r = try FroniusInverter.reading(fromPowerFlow: data)
        #expect(r.power == 3010.2 && r.energyIn == 15000 && r.energyInAtDayStart == 15000 - 5.2)
        #expect(throws: DeviceError.self) { try FroniusBattery.reading(fromPowerFlow: data) }   // no battery

        // GEN24 at night with a battery: no P_PV, no site counters, battery discharging.
        let gen24 = try json("""
            {"Inverters": {"1": {"Battery_Mode": "normal", "E_Day": null, "E_Total": 9876543, "P": 400, "SOC": 63.5}},
             "Site": {"E_Day": null, "E_Total": null, "P_Akku": 420, "P_Grid": 30, "P_Load": -450, "P_PV": null}}
            """)
        let night = try FroniusInverter.reading(fromPowerFlow: gen24)
        #expect(night.power == 400 && abs(night.energyIn! - 9876.543) < 1e-9 && night.energyInAtDayStart == nil)
        let battery = try FroniusBattery.reading(fromPowerFlow: gen24)
        #expect(battery.power == -420 && battery.stateOfCharge == 63.5)   // discharging
    }

    @Test func froniusMeter() throws {
        let classic = try json("""
            {"0": {"Meter_Location_Current": 0, "PowerReal_P_Sum": -1200, "PowerReal_P_Phase_1": -500,
                   "PowerReal_P_Phase_2": -400, "PowerReal_P_Phase_3": -300,
                   "EnergyReal_WAC_Sum_Consumed": 2500000, "EnergyReal_WAC_Sum_Produced": 1800000}}
            """)
        let r = try FroniusMeter.reading(fromMeters: classic)
        #expect(r.power == -1200 && r.energyIn == 2500 && r.energyOut == 1800)
        #expect(r.summary == "L1 −500 W · L2 −400 W · L3 −300 W")

        let gen24 = try json("""
            {"0": {"SMARTMETER_VALUE_LOCATION_U16": 0, "SMARTMETER_POWERACTIVE_MEAN_SUM_F64": 350.5,
                   "SMARTMETER_ENERGYACTIVE_CONSUMED_SUM_F64": 1000, "SMARTMETER_ENERGYACTIVE_PRODUCED_SUM_F64": 2000}}
            """)
        let g = try FroniusMeter.reading(fromMeters: gen24)
        #expect(g.power == 350.5 && g.energyIn == 1 && g.energyOut == 2)

        let load = try json(#"{"0": {"Meter_Location_Current": 1, "PowerReal_P_Sum": 800}}"#)
        #expect(throws: DeviceError.self) { try FroniusMeter.reading(fromMeters: load) }
    }

    @Test func froniusProbe() {
        let answer = Data(#"{"APIVersion": 1, "BaseURL": "/solar_api/v1/", "CompatibilityRange": "1.6-2"}"#.utf8)
        #expect(FroniusInverter.probe?.identify(answer) == "Solar API v1")
        #expect(FroniusInverter.probe?.identify(Data("<html>".utf8)) == nil)
    }

    // MARK: SMA

    @Test func smaRegisters() throws {
        func pair(_ v: UInt32) -> [UInt16] { [UInt16(v >> 16), UInt16(v & 0xFFFF)] }
        // Total 12 345 678 Wh, day 4 200 Wh (30535), 2 750 W, status OK.
        let yield = pair(12_345_678) + pair(12_345) + pair(12) + pair(4_200)
        let r = try SMAInverter.reading(yield: yield, power: pair(2750), status: pair(307))
        #expect(r.power == 2750 && r.energyIn == 12345.678 && abs(r.energyInAtDayStart! - (12345.678 - 4.2)) < 1e-9)
        #expect(r.summary == "OK" && r.alarms.isEmpty)
        // At night: power NaN (0x80000000), day yield NaN.
        let night = try SMAInverter.reading(yield: pair(12_345_678) + pair(0) + pair(0) + pair(0xFFFF_FFFF),
                                            power: pair(0x8000_0000), status: pair(303))
        #expect(night.power == 0 && night.energyInAtDayStart == nil && night.summary == "Off")
    }

    // MARK: Shelly

    @Test func shellyGenerations() throws {
        let pro3em = try json("""
            {"em:0": {"a_act_power": 120.5, "b_act_power": -300, "c_act_power": 10, "total_act_power": -169.5},
             "emdata:0": {"total_act": 1234567.8, "total_act_ret": 765432.1}}
            """)
        let r = try ShellyEM.reading(rpc: pro3em)
        #expect(r.power == -169.5 && abs(r.energyIn! - 1234.5678) < 1e-9 && abs(r.energyOut! - 765.4321) < 1e-9)
        #expect(r.summary == "L1 121 W · L2 −300 W · L3 10 W")

        let proEM = try json(#"{"em1:0": {"act_power": 450}, "em1data:0": {"total_act_energy": 5000, "total_act_ret_energy": 100}}"#)
        let e = try ShellyEM.reading(rpc: proEM)
        #expect(e.power == 450 && e.energyIn == 5 && e.energyOut == 0.1)

        let gen1EM = try json("""
            {"emeters": [{"power": -250, "total": 10000, "total_returned": 4000, "is_valid": true},
                         {"power": 900, "total": 99999, "total_returned": 0, "is_valid": true}]}
            """)
        let g = try ShellyEM.reading(gen1: gen1EM)
        #expect(g.power == -250 && g.energyIn == 10 && g.energyOut == 4)   // second channel is something else

        let gen1_3EM = try json("""
            {"emeters": [{"power": 100, "total": 1000, "total_returned": 0}, {"power": 200, "total": 2000, "total_returned": 0},
                         {"power": -50, "total": 500, "total_returned": 1500}], "total_power": 250}
            """)
        let t = try ShellyEM.reading(gen1: gen1_3EM)
        #expect(t.power == 250 && t.energyIn == 3.5 && t.energyOut == 1.5)
    }

    @Test func shellyProbe() {
        func id(_ s: String) -> String? { ShellyEM.probe?.identify(Data(s.utf8)) }
        #expect(id(#"{"type": "SHEM-3", "mac": "AABB", "auth": false, "fw": "20230913"}"#) == "Shelly 3EM")
        #expect(id(#"{"id": "shellypro3em-abc", "model": "SPEM-003CEBEU", "gen": 2, "app": "Pro3EM", "ver": "1.4.4"}"#)
                == "Shelly Pro3EM · 1.4.4")
        #expect(id(#"{"id": "shellyplusplugs-abc", "model": "SNPL-00112EU", "gen": 2, "app": "PlusPlugS"}"#) == nil)
        #expect(id(#"{"type": "SHPLG-S"}"#) == nil)
    }

    // MARK: Enphase

    @Test func enphaseMeters() throws {
        let config = try json("""
            [{"eid": 704643328, "state": "enabled", "measurementType": "production"},
             {"eid": 704643584, "state": "enabled", "measurementType": "net-consumption"}]
            """)
        let readings = try json("""
            [{"eid": 704643328, "activePower": 2100.4, "actEnergyDlvd": 8123456, "actEnergyRcvd": 12},
             {"eid": 704643584, "activePower": -800.2, "actEnergyDlvd": 3000000, "actEnergyRcvd": 4500000,
              "channels": [{"activePower": -400.1}, {"activePower": -400.1}]}]
            """)
        let meters = Enphase.match(config: config, readings: readings)
        let solar = try EnphaseGateway.reading(productionMeter: try #require(meters["production"]))
        #expect(solar.power == 2100.4 && solar.energyIn == 8123.456)
        let grid = try EnphaseMeter.reading(meters: meters)
        #expect(grid.power == -800.2 && grid.energyIn == 3000 && grid.energyOut == 4500)
        #expect(grid.summary == "L1 −400 W · L2 −400 W")

        // A total-consumption CT: grid = use − production, without counters.
        let total = Enphase.match(config: try json("""
            [{"eid": 1, "state": "enabled", "measurementType": "production"},
             {"eid": 2, "state": "enabled", "measurementType": "total-consumption"}]
            """), readings: try json(#"[{"eid": 1, "activePower": 1500}, {"eid": 2, "activePower": 600}]"#))
        let t = try EnphaseMeter.reading(meters: total)
        #expect(t.power == -900 && t.energyIn == nil)

        let none = Enphase.match(config: try json(#"[{"eid": 1, "state": "disabled", "measurementType": "net-consumption"}]"#),
                                 readings: try json(#"[{"eid": 1, "activePower": 5}]"#))
        #expect(throws: DeviceError.self) { try EnphaseMeter.reading(meters: none) }
    }

    @Test func enphaseProductionAndInfo() throws {
        let p = try EnphaseGateway.reading(production: try json(
            #"{"wattHoursToday": 4200, "wattHoursSevenDays": 30000, "wattHoursLifetime": 9000000, "wattsNow": 1234}"#))
        #expect(p.power == 1234 && p.energyIn == 9000 && p.energyInAtDayStart == 9000 - 4.2)
        let xml = "<?xml version='1.0'?><envoy_info><device><sn>122012345678</sn><pn>800-00654-r08</pn><software>D7.6.175</software></device></envoy_info>"
        #expect(Enphase.describe(xml) == "IQ Gateway · serial 122012345678 · D7.6.175")
        #expect(Enphase.describe("<html></html>") == nil)
    }

    // MARK: Config

    @Test func tokenIsStoredOnlyWhenGiven() throws {
        let plain = try JSONEncoder().encode(DeviceConfig(name: "p1", kind: "homewizard-p1", host: "1.2.3.4", token: ""))
        #expect(!String(decoding: plain, as: UTF8.self).contains("token"))
        let withToken = DeviceConfig(name: "envoy", kind: EnphaseGateway.kind, host: "1.2.3.4", token: "abc")
        let back = try JSONDecoder().decode(DeviceConfig.self, from: try JSONEncoder().encode(withToken))
        #expect(back.token == "abc")
        let device = try Device(withToken)
        #expect((device.driver as? EnphaseGateway)?.token == "abc")
        let kinds = Drivers.all.map { $0.kind }
        #expect(kinds.count == Set(kinds).count)   // kinds are unique
    }
}
