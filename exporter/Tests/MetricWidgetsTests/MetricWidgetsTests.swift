import AppKit
import AppIntents
import Foundation
import MetricItems
import SwiftUI
import Testing
import WidgetKit
@testable import MetricWidgets

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func entry(_ name: String, rows: [WidgetRange: [WidgetSnapshot.Row]]? = nil, problem: String? = nil, value: Double? = 38) -> WidgetSnapshot.Entry {
    let wave = (0..<60).map { (20..<26).contains($0) ? nil : Optional(30 + 20 * sin(Double($0) / 6)) }
    return .init(name: name, unit: .percent, dashboard: .overview, value: value, problem: problem,
                 trends: [.day: wave, .month: wave], averages: [.day: 31, .month: 33], rows: rows)
}

@Suite struct Moments {
    private let snapshot = WidgetSnapshot(written: now, entries: [entry("CPU"), entry("Load")])
    private func contents(_ name: String?) -> Moment.Content { Moment.timeline(snapshot, name: name, range: .day, look: .chart, now: now)[0].content }

    @Test func twoWidgetsShowTwoMetrics() {
        #expect(contents("CPU") == .entry(entry("CPU")))
        #expect(contents("Load") == .entry(entry("Load")))
        #expect(contents(nil) == .unset)   // not the first metric: a lost setting must show
    }

    @Test func aRemovedMetricIsNotReplacedByAnother() { #expect(contents("Gone") == .gone("Gone")) }

    @Test func dataLooksOldWithoutARefresh() {
        let moments = Moment.timeline(snapshot, name: "CPU", range: .day, look: .chart, now: now + 60)
        #expect(moments.map(\.isStale) == [false, true])
        #expect(moments[1].date == now + 5 * 60)
        #expect(Moment.timeline(snapshot, name: "CPU", range: .day, look: .chart, now: now + 9999).map(\.isStale) == [true])
        #expect(Moment.timeline(nil, name: nil, range: .day, look: .chart, now: now).map(\.content) == [.waiting])
    }

    @Test func aTopListIsAsOldAsItsRowsNotAsTheValues() {
        let lists = WidgetSnapshot(written: now, entries: [entry("CPU"), entry("Top CPU", rows: [.day: []])]).with([.value(5)], at: now + 900)
        func moments(_ name: String) -> [Moment] { Moment.timeline(lists, name: name, range: .day, look: .chart, now: now + 900) }
        #expect(moments("CPU").map(\.isStale) == [false, true])
        #expect(moments("Top CPU").map(\.isStale) == [true] && moments("Top CPU")[0].written == now)
    }

    @Test func aChartEndsWhenItsTrendWasRead() {
        let live = snapshot.with([.value(5)], at: now + 200)
        let moment = Moment.timeline(live, name: "CPU", range: .day, look: .chart, now: now + 200)[0]
        #expect(moment.trended == now && moment.written == now + 200)
    }

    @Test func theAxesHaveRoundValuesAndTimes() throws {
        #expect(Axis.values(0...27) == [0, 10, 20])
        #expect(Axis.values(0...100) == [0, 50, 100])
        #expect(Axis.values(-5...0) == [-4, -2, 0])
        #expect(Axis.values(0...1).count == 3 && Axis.values(0...3e9) == [0, 1e9, 2e9, 3e9])
        #expect(Axis.short("$20.00") == "$20" && Axis.short("$2.50") == "$2.50")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Toronto"))
        for range in WidgetRange.allCases {
            for count in [2, 4] {
                let times = Axis.times(range, end: now, count: count, calendar: calendar)
                #expect((count / 2...count + 1).contains(times.count), "\(range) \(count)")
                #expect(times.allSatisfy { calendar.component(.minute, from: $0) == 0 && $0 <= now })
            }
        }
        #expect(Axis.times(.day, end: now, count: 2, calendar: calendar).map { calendar.component(.hour, from: $0) % 12 } == [0, 0])
    }

    @Test func aGapSplitsTheLine() {
        let trend = Trend([1, nil, 3, 5])
        #expect(trend.points.map(\.part) == [0, 1, 1])
        #expect(Trend([nil, nil]).isEmpty)
        #expect(Trend([0, 0]).domain == 0...1)
        #expect(Trend([-5, -2]).domain == -5...0)
        let box = CGRect(x: 0, y: 0, width: 120, height: 60)
        let path = Line(trend: Trend([nil, 0, 10] + Array(repeating: nil, count: 56) + [10])).path(in: box)
        #expect(path.boundingRect.maxX == 119 && path.boundingRect.minY == 1 && path.boundingRect.maxY == 59)
        #expect(!path.strokedPath(StrokeStyle(lineWidth: 2)).contains(CGPoint(x: 60, y: 1)))   // the gap
        let area = Line(trend: Trend([10, 10, nil, 10, 10] + Array(repeating: nil, count: 55)), filled: true).path(in: box)
        #expect(area.contains(CGPoint(x: 2, y: 30)) && !area.contains(CGPoint(x: 5, y: 30)) && area.contains(CGPoint(x: 8, y: 30)))
    }
}

/// config/widget/Metadata.appintents tells macOS about the types in Intent.swift.
@Suite struct IntentTests {
    @available(macOS 14, *)
    @Test func theMetadataMatchesTheCode() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../config/widget/Metadata.appintents/extract.actionsdata")
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        func object(_ value: Any?, _ key: String) throws -> [String: Any] { try #require((value as? [String: Any])?[key] as? [String: Any]) }
        func isDescribed(_ described: [String: Any], as type: Any.Type) {
            #expect(described["mangledTypeName"] as? String == _mangledTypeName(type))
            #expect(described["fullyQualifiedTypeName"] as? String == String(reflecting: type))
        }

        let intent = try object(json["actions"], "ShowMetric")
        isDescribed(intent, as: ShowMetric.self)
        let parameters = try #require(intent["parameters"] as? [[String: Any]])
        #expect(parameters.compactMap { $0["name"] as? String }
            == Mirror(reflecting: ShowMetric()).children.compactMap { $0.label.map { String($0.dropFirst()) } })
        // Plain text only: macOS gives nothing else to an app without a Team ID.
        for parameter in parameters { #expect("\(try object(parameter["valueType"], "primitive"))".contains("typeIdentifier = 0")) }
        #expect((json["entities"] as? [String: Any])?.isEmpty == true && (json["enums"] as? [Any])?.isEmpty == true)
    }

    @available(macOS 14, *)
    @Test func eachChoiceLeadsBackToWhatItNames() async {
        #expect(Metrics.all(nil) == ["CPU", "Pressure"])
        #expect(Metrics.all(WidgetSnapshot(written: now, entries: [entry("Load")])) == ["Load"])
        #expect(await Ranges().results().map(WidgetRange.init(title:)) == WidgetRange.allCases)
        #expect(await Styles().results().map(Look.init(title:)) == Look.allCases)
        #expect(await WidgetRange(title: Ranges().defaultResult()) == .day && WidgetRange(title: nil) == .day)
        #expect(await Look(title: Styles().defaultResult()) == .sparkline && Look(title: "gone") == .sparkline)
    }
}

/// Draws each widget. To look at them: BAROGRAPH_RENDER_DIR=/some/folder swift test --filter Pictures
@Suite struct Pictures {
    private static let sizes: [(String, WidgetFamily, CGSize)] = [
        ("small", .systemSmall, CGSize(width: 164, height: 164)), ("medium", .systemMedium, CGSize(width: 344, height: 164)),
        ("large", .systemLarge, CGSize(width: 344, height: 344)),
    ]

    /// Nothing is drawn near an edge, where the round corners of a widget would cut it.
    private static func marginIsEmpty(_ image: CGImage) -> Bool {
        let bitmap = NSBitmapImageRep(cgImage: image), inset = Int(MomentView.margin * 2) - 4
        let background = bitmap.colorAt(x: 0, y: 0)
        let (right, bottom) = (bitmap.pixelsWide - 1, bitmap.pixelsHigh - 1)
        return (0...right).allSatisfy { bitmap.colorAt(x: $0, y: inset) == background && bitmap.colorAt(x: $0, y: bottom - inset) == background }
            && (0...bottom).allSatisfy { bitmap.colorAt(x: inset, y: $0) == background && bitmap.colorAt(x: right - inset, y: $0) == background }
    }

    @available(macOS 14, *)
    @MainActor @Test func everyContentCanBeDrawn() throws {
        let rows = [WidgetRange.day: ["Browser", "Editor with a very long name", "Music", "Mail", "Terminal"].enumerated()
            .map { WidgetSnapshot.Row(name: $1, value: Double(90 - 17 * $0)) }]
        func moment(_ content: Moment.Content, _ look: Look = .sparkline, _ range: WidgetRange = .day, stale: Bool = false) -> Moment {
            Moment(date: .now, written: .now - (stale ? 9000 : 240), content: content, range: range, look: look, isStale: stale)
        }
        let contents: [(String, Moment)] = [
            ("trend", moment(.entry(entry("CPU")))), ("chart", moment(.entry(entry("CPU")), .chart)),
            ("month", moment(.entry(entry("CPU")), .chart, .month)), ("usual", moment(.entry(entry("CPU")), .usual)),
            ("old", moment(.entry(entry("CPU")), stale: true)), ("nodata", moment(.entry(entry("Battery", value: nil)))),
            ("problem", moment(.entry(entry("Docker", problem: "several series: use sum(), max() or a label filter")))),
            ("unread", moment(.entry(entry("CPU")), .chart, .week)), ("list", moment(.entry(entry("Top apps by CPU", rows: rows)))), ("longlist", moment(.entry(entry("Top apps", rows: rows)), .chart, .month)),
            ("waiting", moment(.waiting)), ("unset", moment(.unset)), ("gone", moment(.gone("Docker"))),
        ]
        let folder = ProcessInfo.processInfo.environment["BAROGRAPH_RENDER_DIR"]
        for (name, moment) in contents {
            for (size, family, box) in Self.sizes {
                for scheme in [ColorScheme.light, .dark] {
                    let view = MomentView(moment: moment, family: family).frame(width: box.width, height: box.height)
                        .background(scheme == .dark ? Color(white: 0.12) : .white).environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    let image = try #require(renderer.cgImage)
                    #expect(image.width == Int(box.width) * 2)
                    #expect(Self.marginIsEmpty(image), "\(name) \(size)")
                    if let folder {
                        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                        try png.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(size)-\(scheme == .dark ? "dark" : "light").png"))
                    }
                }
            }
        }
    }
}
