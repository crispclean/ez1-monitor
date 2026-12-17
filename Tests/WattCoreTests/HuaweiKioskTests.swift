import Foundation
import Testing
@testable import WattCore

@Suite struct HuaweiKioskTests {
    // The Kiosk endpoint returns its JSON as an HTML-escaped string inside "data".
    private let answer = """
    {"data":"{&quot;realKpi&quot;:{&quot;realTimePower&quot;:3.5,&quot;dailyEnergy&quot;:12.34,\
    &quot;monthEnergy&quot;:100.5,&quot;cumulativeEnergy&quot;:15862.01}}","success":true,"failCode":0}
    """

    @Test func readsPowerAndCounters() throws {
        let r = try HuaweiKiosk.parse(Data(answer.utf8))
        #expect(r.power == 3500)
        #expect(r.energyIn == 15862.01)
        #expect(abs(r.energyInAtDayStart! - (15862.01 - 12.34)) < 1e-9)
    }

    @Test func rejectedLink() {
        let gone = #"{"data":"neteco.pvms.systemSetting.notExist","success":false,"failCode":0}"#
        #expect(throws: DeviceError.self) { _ = try HuaweiKiosk.parse(Data(gone.utf8)) }
    }
}
