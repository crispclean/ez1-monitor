import Testing
@testable import WattCore

/// A Modbus answer as the SDongle would send it, for registers 32064…32115.
private func frame(_ values: [Int: UInt32], status: UInt16) -> [UInt8] {
    var regs = [UInt16](repeating: 0, count: HuaweiSUN2000.count)
    for (address, v) in values {
        regs[address - HuaweiSUN2000.first] = UInt16(v >> 16)
        regs[address - HuaweiSUN2000.first + 1] = UInt16(v & 0xFFFF)
    }
    regs[32089 - HuaweiSUN2000.first] = status
    let data = regs.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    let length = 3 + data.count
    return [0, 1, 0, 0, UInt8(length >> 8), UInt8(length & 0xFF), 1, 3, UInt8(data.count)] + data
}

@Test func huaweiReadingFromRegisters() throws {
    let bytes = frame([32064: 1_520, 32080: 1_430, 32106: 1_234_567, 32114: 842], status: 0x0200)
    let regs = try Modbus.registers(from: bytes, count: HuaweiSUN2000.count)
    let r = try HuaweiSUN2000.reading(from: regs)
    #expect(r.power == 1_430)
    #expect(r.energyIn == 12_345.67)
    #expect(abs((r.energyInAtDayStart ?? 0) - (12_345.67 - 8.42)) < 0.001)
    #expect(r.summary == "On-grid")
    #expect(r.alarms.isEmpty)
}

@Test func huaweiNegativeNightPowerAndFault() throws {
    let night = UInt32(bitPattern: -12)
    let regs = try Modbus.registers(from: frame([32080: night], status: 0x0300), count: HuaweiSUN2000.count)
    let r = try HuaweiSUN2000.reading(from: regs)
    #expect(r.power == 0)
    #expect(r.alarms == ["Shutdown: fault"])
}

@Test func modbusRequestAndErrorFrame() throws {
    #expect(Modbus.request(unit: 1, address: 32064, count: 52) == [0, 1, 0, 0, 0, 6, 1, 3, 0x7D, 0x40, 0, 52])
    #expect(throws: DeviceError.self) { try Modbus.registers(from: [0, 1, 0, 0, 0, 3, 1, 0x83, 2], count: 52) }
}

private func registers(first: Int, count: Int, _ values: [Int: Int32], _ words: [Int: UInt16] = [:]) -> [UInt16] {
    var regs = [UInt16](repeating: 0, count: count)
    for (address, v) in values {
        let u = UInt32(bitPattern: v)
        regs[address - first] = UInt16(u >> 16)
        regs[address - first + 1] = UInt16(u & 0xFFFF)
    }
    for (address, w) in words { regs[address - first] = w }
    return regs
}

@Test func huaweiMeterFlipsToImportPositive() throws {
    // Huawei: feeding 300 W into the grid is +300; phase A exports, B and C import.
    let regs = registers(first: HuaweiMeter.first, count: HuaweiMeter.count,
                         [37113: 300, 37119: 12_345, 37121: 67_890, 37132: 500, 37134: -150, 37136: -50],
                         [37100: 1])
    let r = try HuaweiMeter.reading(from: regs)
    #expect(r.power == -300)            // WattBar: exporting is negative
    #expect(r.energyIn == 678.9)        // imported kWh
    #expect(r.energyOut == 123.45)      // exported kWh
    #expect(r.summary == "L1 −500 W · L2 150 W · L3 50 W")
}

@Test func huaweiMeterOffline() {
    let regs = registers(first: HuaweiMeter.first, count: HuaweiMeter.count, [:], [37100: 0])
    #expect(throws: DeviceError.self) { try HuaweiMeter.reading(from: regs) }
}

@Test func huaweiBatteryReading() throws {
    let regs = registers(first: HuaweiLuna2000.first, count: HuaweiLuna2000.count,
                         [37765: -850, 37780: 150_000, 37782: 140_000, 37784: 520, 37786: 310],
                         [37760: 675, 37762: 2])
    let r = try HuaweiLuna2000.reading(from: regs)
    #expect(r.power == -850)            // discharging
    #expect(r.stateOfCharge == 67.5)
    #expect(r.energyIn == 1_500)
    #expect(r.energyOut == 1_400)
    #expect(r.summary == "Running")
}
