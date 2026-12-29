import BarographCore
import Fans
import IOKit

/// The speed of the fans. No root required. A Mac without a fan reports a count of 0 and no speed; if the
/// SMC cannot be read, nothing is reported.
final class FanCollector {
    private var connection: io_connect_t = 0

    func collect(into sink: inout MetricSink) {
        guard let fans = read() else { return }
        Self.report(fans, into: &sink)
    }

    static func report(_ fans: [Fan], into sink: inout MetricSink) {
        sink.add("fan_count", fans.count)
        for fan in fans {
            let labels = [("fan", String(fan.index))]
            if let v = fan.rpm { sink.add("fan_speed_rpm", v, labels) }
            if let v = fan.min { sink.add("fan_min_rpm", v, labels) }
            if let v = fan.max { sink.add("fan_max_rpm", v, labels) }
        }
    }

    func read() -> [Fan]? {
        if connection != 0 {
            if let fans = readFans({ Self.ask(connection, $0) }) { return fans }
            IOServiceClose(connection)   // for example after sleep: look for it again
            connection = 0
        }
        return connect()
    }

    /// Several services can have this class on Apple Silicon: keep the one that knows the fans. An answer that
    /// there are none is not kept, because the right service may not be ready yet: the next sample asks again.
    private func connect() -> [Fan]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSMC"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var found: [Fan]?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var candidate: io_connect_t = 0
            guard connection == 0, IOServiceOpen(service, mach_task_self_, 0, &candidate) == KERN_SUCCESS else { continue }
            let fans = readFans { Self.ask(candidate, $0) }
            if let fans { found = fans }
            if fans?.isEmpty == false { connection = candidate } else { IOServiceClose(candidate) }
        }
        return found
    }

    /// Sends one question, only if it reads.
    private static func ask(_ connection: io_connect_t, _ question: [UInt8]) -> [UInt8]? {
        guard question.count == SMC.size, SMC.Command(rawValue: question[SMC.At.command]) != nil else { return nil }
        var answer = [UInt8](repeating: 0, count: SMC.size)
        var length = SMC.size
        let handleKey: UInt32 = 2   // the driver's function for all questions about keys
        guard IOConnectCallStructMethod(connection, handleKey, question, question.count, &answer, &length) == KERN_SUCCESS,
              length == SMC.size else { return nil }
        return answer
    }
}
