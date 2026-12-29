import Testing
@testable import Fans

/// An SMC with made-up keys, which remembers what it was asked.
private final class FakeSMC {
    var keys: [String: (type: String, bytes: [UInt8])]
    var refuses = false
    var commands: Set<UInt8> = []
    init(_ keys: [String: (String, [UInt8])]) { self.keys = keys.mapValues { (type: $0.0, bytes: $0.1) } }

    func ask(_ q: [UInt8]) -> [UInt8]? {
        #expect(q.count == 80)
        commands.insert(q[42])
        if refuses { return nil }
        var a = [UInt8](repeating: 0, count: 80)
        guard let k = keys[String(decoding: q[0..<4].reversed(), as: UTF8.self)] else { a[40] = 0x84; return a }
        if q[42] == 9 {
            a[28] = UInt8(k.bytes.count)
            a.replaceSubrange(32..<36, with: k.type.utf8.reversed())
        } else {
            #expect(Int(q[28]) == k.bytes.count)
            a.replaceSubrange(48..<48 + k.bytes.count, with: k.bytes)
        }
        return a
    }
}

private func flt(_ v: Float) -> (String, [UInt8]) {
    ("flt ", (0..<4).map { UInt8(truncatingIfNeeded: v.bitPattern >> (8 * UInt32($0))) })
}

@Suite struct FanSpeed {
    private let keyCount: (String, [UInt8]) = ("ui32", [0, 0, 1, 0])

    @Test func twoFansOfAnAppleSiliconMac() {
        let smc = FakeSMC(["FNum": ("ui8 ", [2]), "F0Ac": flt(2317.767), "F0Mn": flt(1350), "F0Mx": flt(5777),
                           "F1Ac": flt(0), "F1Mn": flt(1350), "F1Mx": flt(6241)])
        #expect(readFans(smc.ask) == [Fan(index: 0, rpm: 2318, min: 1350, max: 5777), Fan(index: 1, rpm: 0, min: 1350, max: 6241)])
    }

    @Test func anOlderIntelMac() {
        let smc = FakeSMC(["FNum": ("ui8 ", [1]), "F0Ac": ("fpe2", [0x1F, 0x40])])   // 0x1F40 / 4
        #expect(readFans(smc.ask) == [Fan(index: 0, rpm: 2000)])
    }

    @Test func aMacWithoutAFan() {
        #expect(readFans(FakeSMC(["FNum": ("ui8 ", [0])]).ask) == [])
        #expect(readFans(FakeSMC(["#KEY": keyCount]).ask) == [])
    }

    @Test func whatCannotBeReadIsNotAMacWithoutAFan() {
        let refused = FakeSMC(["FNum": ("ui8 ", [2])])
        refused.refuses = true
        #expect(readFans(refused.ask) == nil)
        #expect(readFans(FakeSMC([:]).ask) == nil)                             // it knows no key at all
        for wrong in [("ui8 ", [200]), flt(-1), flt(.nan)] { #expect(readFans(FakeSMC(["FNum": wrong]).ask) == nil) }
        #expect(readFans(FakeSMC(["FNum": ("what", [2])]).ask) == nil)
        #expect(readFans({ _ in [1, 2, 3] }) == nil)
    }

    @Test func aSpeedThatLooksWrongIsLeftOut() {
        for wrong in [flt(.nan), flt(.infinity), flt(-1), flt(1e9), ("flt ", [1, 2]), ("ioft", [0, 0, 0, 0, 0, 0, 0, 1])] {
            let smc = FakeSMC(["FNum": ("ui8 ", [1]), "F0Ac": wrong, "F0Mx": flt(5777)])
            #expect(readFans(smc.ask) == [Fan(index: 0, max: 5777)])
        }
    }

    @Test func barographOnlyReads() {
        let smc = FakeSMC(["FNum": ("ui8 ", [1]), "F0Ac": flt(2000)])
        _ = readFans(smc.ask)
        #expect(smc.commands == [5, 9])
        #expect(SMC.Command(rawValue: 6) == nil)   // the SMC's command to write
    }
}
