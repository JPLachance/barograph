import Darwin
import Foundation
import Testing
@testable import BarographCore
@testable import Fans
@testable import barograph_exporter

/// exec() keeps a process's PID and start time; its metrics must follow the
/// program it became, not the wrapper that started it.
@Suite struct ProcessIdentity {
    @Test func cacheHoldsForTheSameProgram() {
        let cached = ProcessCollector.Identity(start: 1, shortName: "bash", process: "bash", app: "bash", user: "me")
        #expect(ProcessCollector.isStillValid(cached, start: 1, shortName: "bash"))
    }

    @Test func execInvalidatesTheCache() {
        let cached = ProcessCollector.Identity(start: 1, shortName: "bash", process: "bash", app: "bash", user: "me")
        #expect(!ProcessCollector.isStillValid(cached, start: 1, shortName: "java"))
    }

    @Test func pidReuseInvalidatesTheCache() {
        let cached = ProcessCollector.Identity(start: 1, shortName: "bash", process: "bash", app: "bash", user: "me")
        #expect(!ProcessCollector.isStillValid(cached, start: 2, shortName: "bash"))
    }

    /// End to end: a real bash that execs sleep after it has been scanned.
    @Test func aProcessThatExecsIsRenamed() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "read _; exec /bin/sleep 30"]
        let input = Pipe()
        p.standardInput = input
        try p.run()
        defer { p.terminate(); p.waitUntilExit() }

        // A full scan, as the exporter does every interval, fills the identity cache.
        let collector = ProcessCollector()
        var sink = MetricSink(timestampMs: 0)
        collector.collect(into: &sink)
        let before = try #require(collector.cachedIdentity(for: p.processIdentifier))
        #expect(before.process == "bash")

        input.fileHandleForWriting.write(Data("go\n".utf8))
        var after = before
        for _ in 0..<100 {   // up to 5 s for the exec to happen
            try await Task.sleep(nanoseconds: 50_000_000)
            collector.collect(into: &sink)
            after = try #require(collector.cachedIdentity(for: p.processIdentifier))
            if after.process != "bash" { break }
        }
        #expect(after.process == "sleep")
        #expect(after.start == before.start)   // same process: only exec() happened
    }
}

/// AppleSmartBattery's CurrentCapacity is a percentage on Apple Silicon but
/// mAh on Intel Macs.
@Suite struct BatteryCharge {
    @Test func appleSiliconPercentIsUnchanged() {
        #expect(IOKitCollector.chargePercent(current: 87, max: 100) == 87)
    }

    @Test func intelMilliampHoursBecomeAPercent() {
        #expect(IOKitCollector.chargePercent(current: 4500, max: 5000) == 90)
    }

    @Test func neverAbove100() {
        #expect(IOKitCollector.chargePercent(current: 5100, max: 5000) == 100)
    }

    @Test func unknownUnitIsDropped() {
        #expect(IOKitCollector.chargePercent(current: 4500, max: nil) == nil)
        #expect(IOKitCollector.chargePercent(current: 4500, max: 0) == nil)
        #expect(IOKitCollector.chargePercent(current: 55, max: nil) == 55)
    }
}

/// A powermetrics that exits at once must not be restarted every 30 s forever.
@Suite struct PowerMetricsRestart {
    @Test func firstRestartAfter30Seconds() {
        #expect(PowerMetricsCollector.restartDelay(failuresInARow: 0) == 30)
    }

    @Test func doublesForEachFailureInARow() {
        #expect(PowerMetricsCollector.restartDelay(failuresInARow: 1) == 60)
        #expect(PowerMetricsCollector.restartDelay(failuresInARow: 3) == 240)
    }

    @Test func cappedAtAnHour() {
        #expect(PowerMetricsCollector.restartDelay(failuresInARow: 7) == 3600)
        #expect(PowerMetricsCollector.restartDelay(failuresInARow: 10_000) == 3600)
        #expect(PowerMetricsCollector.restartDelay(failuresInARow: -1) == 30)
    }

    @Test func samplersMatchTheChip() {
        #if arch(arm64)
        #expect(PowerMetricsCollector.samplers.contains("ane_power"))
        #else
        #expect(!PowerMetricsCollector.samplers.contains("ane_power"))
        #endif
        #expect(PowerMetricsCollector.samplers.contains("thermal"))
    }
}

@Suite struct FanMetrics {
    @Test func aFanThatCannotBeReadHasNoSpeed() {
        var sink = MetricSink(timestampMs: 1)
        FanCollector.report([Fan(index: 0, rpm: 0, min: 1350, max: 5777), Fan(index: 1)], into: &sink)
        #expect(sink.lines == ["barograph_fan_count 2 1", "barograph_fan_speed_rpm{fan=\"0\"} 0 1",
                               "barograph_fan_min_rpm{fan=\"0\"} 1350 1", "barograph_fan_max_rpm{fan=\"0\"} 5777 1"])
    }

    /// On the Mac that runs the tests. A virtual Mac has no controller to ask: then there is no answer.
    @Test func thisMacGivesTheSameFansTwice() {
        let collector = FanCollector()
        let first = collector.read()
        #expect(collector.read()?.count == first?.count)
        for fan in first ?? [] { #expect(fan.rpm != nil, "fan \(fan.index) has no speed") }
    }
}
