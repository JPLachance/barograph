/// Reads the fans' speed from the SMC, the controller that runs them. Apple does not document it, so
/// each answer is checked, and what does not look right is left out: no number is better than a wrong one.
///
/// Only the questions and the answers are here, as bytes, so that they are tested without a Mac.
/// FanCollector sends them.
package struct Fan: Equatable {
    package let index: Int
    package var rpm: Double?
    package var min: Double?
    package var max: Double?

    package init(index: Int, rpm: Double? = nil, min: Double? = nil, max: Double? = nil) {
        (self.index, self.rpm, self.min, self.max) = (index, rpm, min, max)
    }
}

package enum SMC {
    /// The only two commands that barograph sends: both read. The SMC has others, and some change the fans.
    package enum Command: UInt8 { case value = 5, info = 9 }

    /// One question or answer: the 80 bytes of the C structure `SMCKeyData_t`, by position. A Swift
    /// structure would leave out some of C's empty bytes.
    package static let size = 80
    package enum At { package static let key = 0, dataSize = 28, dataType = 32, result = 40, command = 42, bytes = 48 }
    package static let noSuchKey: UInt8 = 0x84
    static let maxValueBytes = 32

    package static func question(_ command: Command, _ key: String, dataSize: UInt32 = 0) -> [UInt8] {
        var q = [UInt8](repeating: 0, count: size)
        q.replaceSubrange(At.key..<At.key + 4, with: key.utf8.reversed())   // a number of 4 bytes, the lowest one first
        for i in 0..<4 { q[At.dataSize + i] = UInt8(truncatingIfNeeded: dataSize >> (8 * UInt32(i))) }
        q[At.command] = command.rawValue
        return q
    }

    enum Answer: Equatable { case number(Double), noSuchKey, failed }

    /// `ask` sends 80 bytes and returns the 80 that come back, or nil if macOS refused.
    static func read(_ key: String, _ ask: ([UInt8]) -> [UInt8]?) -> Answer {
        guard let info = ask(question(.info, key)), info.count == size else { return .failed }
        if info[At.result] == noSuchKey { return .noSuchKey }
        guard info[At.result] == 0 else { return .failed }
        let length = (0..<4).reduce(UInt32(0)) { $0 | UInt32(info[At.dataSize + $1]) << (8 * UInt32($1)) }
        guard (1...UInt32(maxValueBytes)).contains(length) else { return .failed }
        let type = String(decoding: info[At.dataType..<At.dataType + 4].reversed(), as: UTF8.self)

        guard let answer = ask(question(.value, key, dataSize: length)), answer.count == size,
              answer[At.result] == 0,
              let number = decode(Array(answer[At.bytes..<At.bytes + Int(length)]), type: type) else { return .failed }
        return .number(number)
    }

    /// The types that fans use: `flt ` on Apple Silicon and new Intel Macs, `fpe2` on older ones.
    static func decode(_ b: [UInt8], type: String) -> Double? {
        switch (type, b.count) {
        case ("ui8 ", 1): return Double(b[0])
        case ("fpe2", 2): return Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4   // the highest byte first
        case ("flt ", 4):
            let bits = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
            return Double(Float(bitPattern: bits))
        default: return nil
        }
    }
}

/// A fan's name in the SMC has one digit.
let maxFans = 10.0
/// No fan of a Mac is near this speed.
let maxRPM = 20_000.0

/// The Mac's fans: empty if it has none, nil if this could not be read.
package func readFans(_ ask: ([UInt8]) -> [UInt8]?) -> [Fan]? {
    let count: Double
    switch SMC.read("FNum", ask) {
    case .number(let n): count = n
    case .noSuchKey:
        // A Mac without a fan can lack this key. The number of keys proves that the SMC answers us.
        guard let keys = ask(SMC.question(.info, "#KEY")), keys.count == SMC.size, keys[SMC.At.result] == 0 else { return nil }
        count = 0
    case .failed: return nil
    }
    guard (0...maxFans).contains(count) else { return nil }

    func speed(_ key: String) -> Double? {
        guard case .number(let rpm) = SMC.read(key, ask), (0...maxRPM).contains(rpm) else { return nil }
        return rpm.rounded()   // the rest is noise, which the database cannot compress
    }
    return (0..<Int(count)).map { i in
        // Zero is a real speed: some Macs stop their fans.
        Fan(index: i, rpm: speed("F\(i)Ac"), min: speed("F\(i)Mn"), max: speed("F\(i)Mx"))
    }
}
