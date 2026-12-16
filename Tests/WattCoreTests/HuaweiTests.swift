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
