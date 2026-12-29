import Foundation
import Testing
@testable import BarographCore
@testable import MetricItems

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let load = Item.custom(Metric(label: "Load", query: "system_load1 # mine", unit: .number))

@Suite struct Snapshots {
    private func series(_ samples: [(Double, Double)], app: String? = nil) -> VictoriaMetrics.Series {
        .init(labels: app.map { ["app": $0] } ?? [:], samples: samples.map { (time: $0.0, value: $0.1) })
    }

    private func build(_ items: [Item], names: Bool = false, value: Result<[Double], PushError> = .success([1]),
                       patience: TimeInterval = 60, rows: Result<[VictoriaMetrics.Series], PushError> = .success([]),
                       recording: Result<[VictoriaMetrics.Series], PushError>? = nil,
                       trend: @escaping SnapshotBuilder.RangeQuery = { _, _, _, _ in .success([]) }) -> WidgetSnapshot? {
        let recorded = recording ?? .success([series([(1, 6)])])
        return SnapshotBuilder(reader: MetricReader { _ in value }, lookback: 60, patience: patience,
                               query: { $0.hasPrefix("count_over_time(") ? recorded : rows }, rangeQuery: trend)
            .build(items, names: names, now: now)
    }

    @Test func aGapStaysAGapAndEachSampleKeepsItsPlace() throws {
        let entry = try #require(build([.builtIn(.cpu)]) { _, start, _, step in
            .success([self.series([(Double(start), 5), (Double(start + 2 * step), 0)])])
        }?.entries.first)
        let day = try #require(entry.trends[.day])
        #expect(day.count == WidgetRange.points)
        #expect(day[0] == 5 && day[1] == nil && day[2] == 0)
    }

    @Test func aTrendEndsNowAndCoversItsRange() {
        _ = build([load]) { promql, start, end, step in
            #expect(end == Int(now.timeIntervalSince1970))
            #expect(end - start == step * (WidgetRange.points - 1))
            #expect(promql.contains("system_load1 # mine\n)["))   // the comment does not swallow the query
            return .success([])
        }
        #expect(WidgetRange.allCases.allSatisfy { $0.step * WidgetRange.points == $0.seconds })
    }

    @Test func missingDataAFailureAndAZeroAreDifferent() {
        #expect(build([load], value: .success([0]))?.entries[0].value == 0)
        #expect(build([load], value: .success([]))?.entries[0].value == nil)
        #expect(build([load], value: .success([]))?.entries[0].problem == nil)
        // Every item has a mistake, but VictoriaMetrics answers: the widget can say which.
        #expect(build([load, load], value: .success([1, 2]))?.entries.allSatisfy { $0.problem?.contains("several series") == true } == true)
    }

    @Test func oneBadItemDoesNotHideTheOthers() throws {
        let reader = MetricReader { $0.contains("load") ? .failure(PushError("bad query")) : .success([1]) }
        let snapshot = SnapshotBuilder(reader: reader, lookback: 60, query: { _ in .success([self.series([(1, 6)])]) }, rangeQuery: { _, _, _, _ in .success([]) })
            .build([load, .builtIn(.cpu)], names: false, now: now)
        #expect(snapshot?.entries.map(\.problem) == ["bad query", nil])
    }

    @Test func withoutNewMeasurementsTheLastSnapshotIsKept() {
        #expect(build([load], recording: .failure(PushError("down"))) == nil)
        #expect(build([load], recording: .success([])) == nil)   // the Mac just woke
    }

    @Test func theAverageIsOfTheRangeNotOfTheSteps() {
        nonisolated(unsafe) var asked: [String] = []
        let snapshot = SnapshotBuilder(reader: MetricReader { _ in .success([1]) }, lookback: 60,
                                       query: { asked.append($0); return .success([self.series([(1, 11)])]) },
                                       rangeQuery: { _, start, _, _ in .success([self.series([(Double(start), 80)])]) })
            .build([load], names: false, now: now)
        #expect(snapshot?.entries[0].averages[.month] == 11)
        #expect(asked.last == "limitk(2, (avg_over_time((system_load1 # mine\n)[30d:5m])\n))")
    }

    @Test func aTrendThatCouldNotBeReadIsNotAnEmptyOne() {
        #expect(build([load]) { _, _, _, _ in .failure(PushError("timeout")) }?.entries[0].trends[.day] == nil)
        #expect(build([load])?.entries[0].trends[.day] == Array(repeating: nil, count: WidgetRange.points))
    }

    @Test func severalSeriesAreNotATrend() {
        let two = build([load]) { _, start, _, _ in .success([self.series([(Double(start), 1)]), self.series([(Double(start), 2)])]) }
        #expect(two?.entries[0].trends[.day] == nil)
    }

    @Test func aSlowTrendLeavesNoTimeForItsAverage() {
        nonisolated(unsafe) var asked = 0, trends = 0
        // A second of patience: a busy computer must not use it up before the first trend.
        let builder = SnapshotBuilder(reader: MetricReader { _ in .success([1]) }, lookback: 60, patience: 1,
                                      query: { _ in asked += 1; return .success([self.series([(1, 6)])]) },
                                      rangeQuery: { _, _, _, _ in trends += 1; Thread.sleep(forTimeInterval: 1.1); return .success([]) })
        _ = builder.build([load], names: false, now: now)
        #expect(trends == 1)
        #expect(asked == 1)   // only whether barograph records
    }

    @Test func aSlowServerIsNotAskedWithoutEnd() {
        nonisolated(unsafe) var asked = 0
        _ = build([load, load, load], patience: 0.05) { _, _, _, _ in
            asked += 1
            Thread.sleep(forTimeInterval: 0.1)
            return .success([])
        }
        #expect(asked == 1)
    }

    @Test func namesOfAppsNeedAYes() throws {
        let rows: Result<[VictoriaMetrics.Series], PushError> = .success([series([(1, 2)], app: "Small"), series([(1, 9)], app: "Big")])
        #expect(try #require(build([load], rows: rows)).entries.allSatisfy { $0.rows == nil })
        let lists = try #require(build([load], names: true, rows: rows)).entries.dropFirst()
        #expect(lists.map(\.name) == ["Top CPU", "Top memory", "Top energy"])
        #expect(lists.first?.rows?[.day]?.map(\.name) == ["Big", "Small"])
        #expect(lists.first?.rows?[.month] == nil)
    }

    @Test func aTopListAveragesOverTheRecordedTime() {
        #expect(TopList.energy.query(.day) == "topk(5, sum by (app) (sum_over_time(barograph_process_energy_watts[24h]))"
            + " / scalar(max(count_over_time(barograph_memory_used_bytes[24h]))))")
    }

    @Test func aPlacedWidgetFindsItsItemAgain() {
        #expect(WidgetSnapshot.names(["CPU", "Load", "Load", "Load (2)"]) == ["CPU", "Load", "Load (3)", "Load (2)"])
        #expect(WidgetSnapshot.names(["Load (2)", "Load", "Load"]) == ["Load (2)", "Load", "Load (3)"])   // in any order
        #expect(WidgetSnapshot.names(["Load", "CPU"]) == ["Load", "CPU"])
        let mine = Item.custom(Metric(label: "Top CPU", query: "system_load5", unit: .number))
        #expect(build([load, mine], names: true)?.entries.map(\.name) == ["Load", "Top CPU", "Top CPU (2)", "Top memory", "Top energy"])
    }

    @Test func theWidgetsShowTheReadingsOfTheMenuBar() throws {
        let old = try #require(build([.builtIn(.cpu), load], names: true) { _, start, _, _ in .success([self.series([(Double(start), 5)])]) })
        let new = old.with([.value(12), .failed("bad query")], at: now + 10)
        #expect(new.entries.map(\.name) == old.entries.map(\.name) && new.entries.map(\.trends) == old.entries.map(\.trends))
        #expect(new.entries[0].value == 12 && new.entries[1].value == nil && new.entries[1].problem == "bad query")
        #expect(new.written == now + 10 && new.trended == now)
        #expect(new.with([.noData, .value(3)], at: now + 20).entries[0].value == nil)
        #expect(new.with([.noData, .value(3)], at: now + 20).entries[1].problem == nil)
    }

    @Test func theSameNumbersAreDrawnAgainOnlyOnceAMinute() throws {
        let first = try #require(build([.builtIn(.cpu)])).with([.value(12.1)], at: now)
        #expect(first.isNews(after: nil))
        #expect(!first.with([.value(12.2)], at: now + 10).isNews(after: first))   // both are "12%"
        #expect(first.with([.value(13)], at: now + 10).isNews(after: first))
        #expect(first.with([.noData], at: now + 10).isNews(after: first))
        #expect(first.with([.value(12.1)], at: now + 60).isNews(after: first))
        #expect(first.with([.value(12.1)], at: now - 5).isNews(after: first))   // the clock went back
        #expect(WidgetSnapshot(written: now + 5, entries: first.entries).isNews(after: first))   // new trends
    }

    @Test func trendsOfAListThatChangedMeanwhileAreNotShown() throws {
        let old: [Item] = [.builtIn(.cpu), load], new: [Item] = [load]
        var feed = WidgetFeed()
        feed.read(old, [.value(12), .value(1)], at: now)
        #expect(feed.next() == nil)   // no trends yet
        feed.read(new, [.value(2)], at: now + 10)   // you remove CPU while its trends are read
        feed.trended(old, try #require(build(old)))
        #expect(feed.next() == nil)
        feed.trended(new, try #require(build(new)))
        let shown = feed.next()
        #expect(shown?.entries.map(\.name) == ["Load"] && shown?.entries[0].value == 2 && shown?.written == now + 10)
        #expect(feed.next() == nil)   // nothing new
    }

    @Test func whatIsWrittenIsReadBackAndNothingElseIs() throws {
        let path = NSTemporaryDirectory() + "barograph-snapshot-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(WidgetSnapshot.read(path) == nil)
        var snapshot = try #require(build([.builtIn(.cpu)]) { _, start, _, _ in .success([self.series([(Double(start), 5)])]) })
        try snapshot.write(path)
        #expect(WidgetSnapshot.read(path) == snapshot)
        snapshot.version = 99
        try snapshot.write(path)
        #expect(WidgetSnapshot.read(path) == nil)
        try Data(repeating: 32, count: WidgetSnapshot.maxBytes + 1).write(to: URL(fileURLWithPath: path))
        #expect(WidgetSnapshot.read(path) == nil)
        try Data("{\"version\":1".utf8).write(to: URL(fileURLWithPath: path))
        #expect(WidgetSnapshot.read(path) == nil)
    }

    @Test func theLargestSnapshotCanBeRead() throws {
        let noisy = (0..<WidgetRange.points).map { Optional(Double($0) * .pi * 1e9) }
        let trends = Dictionary(uniqueKeysWithValues: WidgetRange.allCases.map { ($0, noisy) })
        let entry = WidgetSnapshot.Entry(name: "x", unit: .bytes, dashboard: .overview, value: .pi, trends: trends)
        let data = try JSONEncoder().encode(WidgetSnapshot(written: now, entries: Array(repeating: entry, count: ItemsFile.maxItems)))
        #expect(data.count < WidgetSnapshot.maxBytes / 2)
    }
}

/// The real queries, on a real VictoriaMetrics: scripts/tests/e2e-stack.sh sets the port of its own.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BAROGRAPH_TEST_VM_PORT"] != nil)) struct LiveQueries {
    @Test func everyQueryIsValid() throws {
        let environment = ProcessInfo.processInfo.environment
        let server = VictoriaMetrics(url: URL(string: "http://127.0.0.1:\(environment["BAROGRAPH_TEST_VM_PORT"]!)")!, user: "barograph",
                                     password: environment["BAROGRAPH_TEST_VM_PASSWORD_FILE"].flatMap { try? readSecretFile($0).get() }, timeout: 10)
        let builder = SnapshotBuilder(reader: MetricReader(patience: 30) { server.query($0, lookback: 60) }, lookback: 60,
                                      query: { server.series($0) }, rangeQuery: { server.series($0, from: $1, to: $2, step: $3) })
        let started = Date()
        let snapshot = try #require(builder.build(BuiltIn.allCases.map(Item.builtIn), names: true))
        print("snapshot of \(snapshot.entries.count) entries in \(Date().timeIntervalSince(started)) s")
        for entry in snapshot.entries {
            #expect(entry.problem == nil, "\(entry.name)")
            if let rows = entry.rows { #expect(Set(rows.keys) == Set(TopList.ranges), "\(entry.name)") }
            if entry.rows == nil { #expect(entry.trends.count == WidgetRange.allCases.count, "\(entry.name)") }
        }
        let pressure = try #require(snapshot.entries.first { $0.name == "Pressure" })
        #expect(pressure.value != nil)
        for range in WidgetRange.allCases {   // the history that e2e-stack.sh wrote
            #expect(abs((pressure.averages[range] ?? 0) - 60) < 3, "\(range)")
            #expect(pressure.trends[range]?.contains { $0 != nil } == true, "\(range)")
        }
        let hours = try #require(pressure.trends[.sixHours])
        #expect(hours[45] == 60 && hours[0] == nil)   // 1.5 hours ago, and before the history
    }
}

@Suite struct Schedules {
    private let items: [Item] = [.builtIn(.cpu)]

    @Test func trendsAreReadAtOnceThenEvery5Minutes() {
        var schedule = WidgetSchedule()
        #expect(schedule.isDue(items, now: now))
        schedule.wrote(items, now: now)
        #expect(!schedule.isDue(items, now: now + 299))
        #expect(schedule.isDue(items, now: now + 300))
        #expect(schedule.isDue(items, now: now - 5))
    }

    @Test func aChangeOfTheListIsWrittenAtOnceButOnlyOnce() {
        var schedule = WidgetSchedule()
        schedule.wrote(items, now: now)
        #expect(schedule.isDue([load], now: now + 1))
        schedule.failed([load], now: now + 1)
        #expect(!schedule.isDue([load], now: now + 2))
    }

    @Test func aFailureIsTriedAgainLaterAndLater() {
        var schedule = WidgetSchedule(), waits: [Int] = [], at = now
        for _ in 0..<6 {
            schedule.failed(items, now: at)
            let wait = (1...300).first { schedule.isDue(items, now: at + Double($0)) } ?? -1
            waits.append(wait)
            at += Double(wait)
        }
        #expect(waits == [15, 30, 60, 120, 240, 300])
        schedule.wrote(items, now: at)
        schedule.failed(items, now: at)
        #expect(schedule.isDue(items, now: at + 15))
    }
}

@Suite struct Links {
    @Test func aLinkLeadsBackToItsDashboard() {
        for range in WidgetRange.allCases {
            #expect(WidgetLink(WidgetLink(.processes, range).url) == WidgetLink(.processes, range))
        }
    }

    @Test(arguments: ["https://overview/24h", "barograph-widget://evil/24h", "barograph-widget://overview/99d", "barograph-widget://overview",
                      "barograph-widget://overview/24h/x", "barograph-widget://overview/;id", "barograph-widget://overview/--help"])
    func anythingElseIsRefused(_ link: String) {
        #expect(URL(string: link).flatMap(WidgetLink.init) == nil)
    }
}

@Suite struct SeriesAnswers {
    @Test func labelsAndFiniteSamplesAreRead() throws {
        let range = #"{"status":"success","data":{"result":[{"metric":{"app":"A"},"values":[[1,"2"],[2,"NaN"],[3.5,"4"]]}]}}"#
        let one = try #require(VictoriaMetrics.series(in: Data(range.utf8))?.first)
        #expect(one.labels == ["app": "A"])
        #expect(one.samples.map(\.time) == [1, 3.5] && one.samples.map(\.value) == [2, 4])
        let instant = #"{"status":"success","data":{"result":[{"metric":{},"value":[1,"2"]}]}}"#
        #expect(VictoriaMetrics.series(in: Data(instant.utf8))?.first?.samples.count == 1)
        #expect(VictoriaMetrics.series(in: Data(#"{"status":"error"}"#.utf8)) == nil)
    }
}
