import Foundation
import Testing
@testable import BarographCore
@testable import MetricItems

@Suite struct Items {
    let file = ItemsFile(path: NSTemporaryDirectory() + "barograph-items-\(UUID().uuidString).json")
    let load = Item.custom(Metric(label: "Load", query: "system_load1", unit: .number))

    private func write(_ text: String) throws { try text.write(toFile: file.path, atomically: true, encoding: .utf8) }
    private func problem(_ text: String) throws -> String {
        try write(text)
        do { _ = try file.load() } catch { return "\(error)" }
        return "none"
    }

    @Test func withoutAFileTheDefaultsAreShown() throws {
        #expect(try file.load() == ItemsFile.defaults)
    }

    @Test func aHandWrittenFileMixesNamesAndQueries() throws {
        try write(#"{"items": ["battery", {"label": "Load", "query": "system_load1", "unit": "number"}]}"#)
        #expect(try file.load() == [.builtIn(.battery), load])
    }

    @Test func whatIsSavedIsReadBackInOrder() throws {
        try file.save([load, .builtIn(.cpu)])
        #expect(try file.load() == [load, .builtIn(.cpu)])
    }

    @Test func pickingAddsAtTheEndAndRemoves() throws {
        try file.save([load, .builtIn(.cpu)])
        try file.set(.disk, shown: true)
        #expect(try file.load() == [load, .builtIn(.cpu), .builtIn(.disk)])
        try file.set(.cpu, shown: false)
        #expect(try file.load() == [load, .builtIn(.disk)])
    }

    @Test func pickingWhatIsAlreadySoChangesNothing() throws {
        try file.save([load, .builtIn(.cpu)])
        try file.set(.cpu, shown: true)
        try file.set(.disk, shown: false)
        #expect(try file.load() == [load, .builtIn(.cpu)])
    }

    @Test func anEmptyListStaysEmpty() throws {
        try file.save([])
        #expect(try file.load().isEmpty)
    }

    @Test func mistakesAreNamed() throws {
        #expect(try problem(#"{"items": ["cpuu"]}"#).contains("\"cpuu\" is not a built-in metric"))
        #expect(try problem(#"{"items": [{"label": "x", "unit": "number"}]}"#) == "\"query\" is missing")
        #expect(try problem(#"{"items": ["cpu", {"label": "x", "query": "y", "unit": "parsecs"}]}"#).hasPrefix("items, item 2, unit: "))
        #expect(try problem("{") != "none")
        #expect(try problem("{\"items\": [\(Array(repeating: "\"cpu\"", count: 21).joined(separator: ","))]}") == "21 items; the most is 20")
    }

    @Test func aFullListIsNeverSavedPastTheLimit() throws {
        try file.save(Array(repeating: load, count: ItemsFile.maxItems))
        #expect(throws: ItemsError.self) { try file.set(.disk, shown: true) }
        #expect(try file.load().count == ItemsFile.maxItems)
    }

    @Test func aFileWithAMistakeIsNeverOverwritten() throws {
        try write(#"{"items": ["cpuu"]}"#)
        #expect(throws: ItemsError.self) { try file.set(.disk, shown: true) }
        #expect(try String(contentsOfFile: file.path, encoding: .utf8) == #"{"items": ["cpuu"]}"#)
    }
}

@Suite struct Readings {
    let metric = Metric(label: "CPU", query: "up # mine", unit: .percent)
    private func read(_ answer: Result<[Double], PushError>) -> Reading { MetricReader { _ in answer }.current([metric])[0] }

    @Test func aZeroMissingDataAndAFailureLookDifferent() {
        #expect(metric.title(read(.success([0]))) == "CPU 0%")
        #expect(metric.title(read(.success([]))) == "CPU –")
        #expect(metric.title(read(.failure(PushError("down")))) == "CPU ⚠")
        #expect(metric.detail(read(.failure(PushError("down")))) == "CPU: down")
    }

    @Test func severalSeriesAreNotOneNumber() {
        guard case .failed = read(.success([1, 2])) else { Issue.record("read as one value"); return }
    }

    @Test func aTrailingCommentDoesNotSwallowTheQuery() {
        let echo = MetricReader { .failure(PushError($0)) }
        #expect(echo.current([metric]) == [.failed("limitk(2, (up # mine\n))")])
        #expect(echo.dayAverages([metric]) == [.failed("limitk(2, (avg_over_time((up # mine\n)[24h:5m])\n))")])
    }

    @Test func aServerThatHangsFailsTheMetricsStillToRead() {
        let slow = MetricReader(patience: 0.05) { _ in Thread.sleep(forTimeInterval: 0.1); return .success([1]) }
        #expect(slow.current([metric, metric, metric])
            == [.value(1), .failed("VictoriaMetrics is slow to answer"), .failed("VictoriaMetrics is slow to answer")])
    }

    @Test func theMenuBarOnlyHoldsWholeItemsThatFit() {
        let row = (metric: metric, reading: Reading.value(38))   // "CPU 38%", then two spaces
        #expect(MenuBarTitle.text([row, row]) == "CPU 38%  CPU 38%")
        #expect(MenuBarTitle.text(Array(repeating: row, count: 20)) == Array(repeating: "CPU 38%", count: 5).joined(separator: "  ") + "…")
        let endless = Metric(label: String(repeating: "x", count: 500), query: "up", unit: .number)
        #expect(MenuBarTitle.text([(endless, .noData)]) == "…")
        #expect(MenuBarTitle.text([]).isEmpty)
    }

    @Test func aSmallPercentageLeavesTheNextMetricInPlace() {
        #expect(MenuBarTitle.text([(metric, .value(6)), (metric, .noData), (metric, .value(38))])
            == "CPU 6%\u{2007}  CPU –\u{2007}\u{2007}  CPU 38%")
    }

    @Test func theAverageJoinsTheValueOnlyWhenThereIsOne() {
        #expect(metric.detail(.value(38), dayAverage: .value(12)) == "CPU 38%  (24-hour average 12%)")
        #expect(metric.detail(.value(38), dayAverage: .failed("slow")) == "CPU 38%")
    }

    @Test func builtInMetricsHaveNamesOfTheirOwn() {
        #expect(Set(BuiltIn.allCases.map(\.metric.label)).count == BuiltIn.allCases.count)
    }
}

@Suite struct Units {
    static let examples: [(MetricUnit, Double, String)] = [
        (.percent, 9.4, "9%"), (.percent, 9.6, "10%"), (.percent, 100, "100%"),
        (.bytes, 0, "0 B"), (.bytes, 1023, "1.00 KiB"), (.bytes, 1536, "1.50 KiB"), (.bytes, 442_381_631_488, "412 GiB"),
        (.bytes, 1e18, "909495 TiB"), (.bytesPerSecond, 20_480, "20.0 KiB/s"),
        (.watts, 12.34, "12.3 W"), (.usd, 3.456, "$3.46"), (.number, 2.5, "2.50"), (.number, 1234, "1234"),
    ]

    @Test(arguments: examples)
    func format(_ unit: MetricUnit, _ value: Double, _ text: String) {
        #expect(unit.format(value) == text)
    }
}

@Suite struct Server {
    let server = VictoriaMetrics(url: URL(string: "http://127.0.0.1:18428/api/v1/import")!, user: "u", password: "p")

    @Test func operatorsInAQuerySurviveTheURL() {
        #expect(server.endpoint("/api/v1/query", ["query": "a + b&c"])?.absoluteString
            == "http://127.0.0.1:18428/api/v1/query?query=a%20%2B%20b%26c")
    }

    @Test func onlyFiniteValuesCount() {
        let answer = #"{"status":"success","data":{"result":[{"value":[1,"NaN"]},{"value":[1,"2.5"]},{"value":[1,"+Inf"]}]}}"#
        #expect(VictoriaMetrics.values(in: Data(answer.utf8)) == [2.5])
        #expect(VictoriaMetrics.values(in: Data(#"{"status":"error"}"#.utf8)) == nil)
    }
}
