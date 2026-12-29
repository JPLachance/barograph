import MetricItems
import SwiftUI
import WidgetKit

/// One widget. The size is a parameter, so that tests can draw each one without WidgetKit.
struct MomentView: View {
    let moment: Moment
    let family: WidgetFamily
    static let margin: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch moment.content {
            case .waiting:
                Notice(symbol: "hourglass", title: "Waiting for barograph",
                       text: "Data comes within a minute while barograph is in the menu bar.")
            case .unset:
                Notice(symbol: "slider.horizontal.3", title: "Choose a metric", text: "Right-click this widget, and select Edit “Trend”.")
            case .gone(let name):
                Notice(symbol: "questionmark.circle", title: "No longer in your list",
                       text: "“\(name)” was removed. Edit this widget to choose another metric.")
            case .entry(let entry):
                if entry.rows == nil { MetricView(moment: moment, entry: entry, family: family) }
                else { ListView(moment: moment, entry: entry, family: family) }
                Age(moment: moment)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // macOS adds margins only to an app built against a recent SDK, which this one is not.
        .padding(Self.margin)
        .widgetURL(link)
    }

    private var link: URL? {
        guard case .entry(let entry) = moment.content else { return nil }
        return WidgetLink(entry.dashboard, moment.range).url
    }
}

private struct Notice: View {
    let symbol: String, title: String, text: String

    var body: some View {
        Label(title, systemImage: symbol).font(.headline)
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

/// How old the data is: its time, and once it is old, how long ago that was. macOS counts
/// that itself, so it needs no refresh.
private struct Age: View {
    let moment: Moment

    var body: some View {
        if let written = moment.written {
            HStack(spacing: 3) {
                if moment.isStale { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                if moment.isStale { Text("Old data: \(Text(written, style: .relative)) ago") } else { Text("Updated \(Text(written, style: .time))") }
            }
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

private struct Heading: View {
    let label: String, range: WidgetRange

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.headline).lineLimit(1)
            Spacer(minLength: 4)
            Text(range.title).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }
}

private struct MetricView: View {
    let moment: Moment
    let entry: WidgetSnapshot.Entry
    let family: WidgetFamily

    private var trend: Trend? { entry.trends[moment.range].map(Trend.init) }
    private var average: Double? { entry.averages[moment.range] }

    var body: some View {
        Heading(label: entry.name, range: moment.range)
        if let problem = entry.problem {
            Label(problem, systemImage: "exclamationmark.triangle").font(.caption).lineLimit(4)
        } else {
            value
        }
        if entry.problem == nil || trend?.isEmpty == false {
            if trend?.isEmpty ?? true {
                Text(trend == nil ? "This trend could not be read" : "Nothing recorded in this range")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let trend {
                Group {
                    if moment.look == .chart {
                        TrendChart(trend: trend, unit: entry.unit, end: moment.trended ?? moment.date, range: moment.range,
                                   axes: family == .systemSmall ? 2 : 4)
                    } else {
                        Sparkline(trend: trend, average: moment.look == .usual ? average : nil)
                    }
                }
                .opacity(moment.isStale ? 0.4 : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Trend over \(moment.range.title)")
                .accessibilityValue(average.map { "average \(entry.unit.format($0))" } ?? "")
            }
        }
        if trend?.isEmpty ?? true { Spacer(minLength: 0) }
    }

    private var value: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(entry.value.map(entry.unit.format) ?? "–")
                .font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                .foregroundStyle(moment.isStale ? .secondary : .primary)
                .lineLimit(1).minimumScaleFactor(0.5)
            if entry.value == nil {
                Text("No recent data").font(.caption).foregroundStyle(.secondary)
            } else if moment.look == .usual, let average {
                Text("average \(entry.unit.format(average))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    /// The chart style gives its room to the chart.
    private var size: CGFloat {
        if moment.look == .chart { return 18 }
        return family == .systemLarge ? 44 : 28
    }
}

/// The points of a trend. A gap in the recording splits the line: nothing is drawn there.
struct Trend: Equatable {
    struct Point: Equatable, Identifiable {
        let id: Int
        let value: Double
        let part: Int
    }

    let points: [Point]

    init(_ values: [Double?]) {
        var points: [Point] = [], part = 0
        for (index, value) in values.enumerated() {
            if let value { points.append(Point(id: index, value: value, part: part)) } else { part += 1 }
        }
        self.points = points
    }

    var isEmpty: Bool { points.isEmpty }


    /// From zero, so that a small change looks small.
    var domain: ClosedRange<Double> {
        let low = min(0, points.map(\.value).min() ?? 0), high = max(0, points.map(\.value).max() ?? 0)
        return low...(high > low ? high : low + 1)
    }
}

/// The line and the area under it.
private struct Sparkline: View {
    let trend: Trend
    let average: Double?

    var body: some View {
        ZStack {
            Line(trend: trend, filled: true).fill(LinearGradient(colors: [.blue.opacity(0.35), .blue.opacity(0.05)], startPoint: .top, endPoint: .bottom))
            if let average {
                Line(trend: trend, average: average).stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.secondary)
            }
            Line(trend: trend).stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).foregroundStyle(.blue)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The trend, or its average as a level line. A gap in the recording is a gap in the line.
struct Line: Shape {
    let trend: Trend
    var average: Double?
    /// The area between the line and zero.
    var filled = false

    func path(in rect: CGRect) -> Path {
        let area = rect.insetBy(dx: 1, dy: 1), domain = trend.domain
        func y(_ value: Double) -> CGFloat {
            area.maxY - area.height * CGFloat((value - domain.lowerBound) / (domain.upperBound - domain.lowerBound))
        }
        func x(_ point: Trend.Point) -> CGFloat { area.minX + area.width * CGFloat(point.id) / CGFloat(WidgetRange.points - 1) }
        var path = Path()
        if let average {
            path.move(to: CGPoint(x: area.minX, y: y(average)))
            path.addLine(to: CGPoint(x: area.maxX, y: y(average)))
            return path
        }
        if filled {
            for part in Dictionary(grouping: trend.points, by: \.part).values {
                guard let first = part.first, let last = part.last else { continue }
                path.move(to: CGPoint(x: x(first), y: y(0)))
                for point in part { path.addLine(to: CGPoint(x: x(point), y: y(point.value))) }
                path.addLine(to: CGPoint(x: x(last), y: y(0)))
                path.closeSubpath()
            }
            return path
        }
        var part: Int?
        for point in trend.points {
            let place = CGPoint(x: x(point), y: y(point.value))
            if point.part != part { path.move(to: place) }
            path.addLine(to: place)   // for a point alone: a dot, because of the round ends
            part = point.part
        }
        return path
    }
}

/// Where to write on the axes of a chart: round values, and hours or days on the clock.
enum Axis {
    /// About `count` values: steps of 1, 2 or 5, or ten times that, and so on.
    static func values(_ domain: ClosedRange<Double>, count: Int = 3) -> [Double] {
        let rough = (domain.upperBound - domain.lowerBound) / Double(count), power = pow(10, floor(log10(rough)))
        let step = power * ([1, 2, 5].first { $0 * power >= rough } ?? 10)
        return stride(from: (domain.lowerBound / step).rounded(.up), through: (domain.upperBound / step).rounded(.down), by: 1).map { $0 * step }
    }

    /// At most `count` times, or one more.
    static func times(_ range: WidgetRange, end: Date, count: Int, calendar: Calendar = .current) -> [Date] {
        let hours = range.seconds / 3600, start = end - TimeInterval(range.seconds), day = calendar.startOfDay(for: start)
        let step = [1, 2, 3, 6, 12, 24, 48, 72, 168, 336].first { Double(hours) / Double($0) <= Double(count) + 0.5 } ?? hours
        return (0...(hours + 24) / step).compactMap {
            step < 24 ? calendar.date(byAdding: .hour, value: $0 * step, to: day) : calendar.date(byAdding: .day, value: $0 * step / 24, to: day)
        }.filter { $0 >= start && $0 <= end }
    }

    /// "$20" on an axis, not "$20.00".
    static func short(_ text: String) -> String { text.hasSuffix(".00") ? String(text.dropLast(3)) : text }
}

/// The trend with its values and times. Not a Chart of Apple's: macOS takes five times longer
/// to draw one, and a widget is drawn again with each new value.
private struct TrendChart: View {
    let trend: Trend
    let unit: MetricUnit
    let end: Date
    let range: WidgetRange
    /// About how many times to write under the chart.
    let axes: Int

    private var values: [(at: CGFloat, text: String)] {
        let domain = trend.domain
        var last = ""
        return Axis.values(domain).compactMap { value in
            let text = Axis.short(unit.format(value))
            defer { last = text }
            return text == last ? nil : (1 - (value - domain.lowerBound) / (domain.upperBound - domain.lowerBound), text)
        }
    }

    private var times: [(at: CGFloat, text: String)] {
        let first = end - TimeInterval(range.seconds - range.step), length = TimeInterval(range.step * (WidgetRange.points - 1))
        return Axis.times(range, end: end, count: axes).map { time in
            (time.timeIntervalSince(first) / length,
             time.formatted(range.seconds > 24 * 3600 ? .dateTime.day().month(.abbreviated) : .dateTime.hour()))
        }.filter { $0.at >= 0 }
    }

    var body: some View {
        let values = values, times = times
        HStack(spacing: 4) {
            ZStack {
                Rules(across: values.map(\.at), down: times.map(\.at)).stroke(.secondary.opacity(0.35), lineWidth: 0.5)
                Sparkline(trend: trend, average: nil)
            }
            .overlay {
                GeometryReader { plot in
                    ForEach(times, id: \.at) { time in
                        if time.at * plot.size.width > 14 {
                            Text(time.text).fixedSize().position(x: time.at * plot.size.width, y: plot.size.height + 9)
                        }
                    }
                }
            }
            // As wide as the widest value.
            ZStack { ForEach(values, id: \.at) { Text($0.text) } }.hidden().frame(maxHeight: .infinity).overlay {
                GeometryReader { column in
                    ForEach(values, id: \.at) { value in
                        Text(value.text).fixedSize().frame(width: column.size.width, alignment: .leading)
                            .position(x: column.size.width / 2, y: value.at * column.size.height)
                    }
                }
            }
        }
        .padding(.top, 5).padding(.bottom, 16)   // the highest value, and the times
        .font(.caption2).foregroundStyle(.secondary)
    }
}

/// The lines of the axes, at parts of the height and of the width.
private struct Rules: Shape {
    let across: [CGFloat], down: [CGFloat]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for part in across {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + part * rect.height))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + part * rect.height))
        }
        for part in down {
            path.move(to: CGPoint(x: rect.minX + part * rect.width, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + part * rect.width, y: rect.maxY))
        }
        return path
    }
}

private struct ListView: View {
    let moment: Moment
    let entry: WidgetSnapshot.Entry
    let family: WidgetFamily

    var body: some View {
        Heading(label: entry.name, range: moment.range)
        if !TopList.ranges.contains(moment.range) {
            note("Top lists show 6 or 24 hours. Edit this widget to choose one.")
        } else if let rows = entry.rows?[moment.range] {
            if rows.isEmpty { note("Nothing recorded in this range") }
            ForEach(Array(rows.prefix(family == .systemSmall ? 3 : 5).enumerated()), id: \.offset) { _, row in
                HStack {
                    Text(row.name).lineLimit(1).privacySensitive()
                    Spacer(minLength: 4)
                    Text(entry.unit.format(row.value)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            .opacity(moment.isStale ? 0.5 : 1)
        } else {
            note("This list could not be read")
        }
        Spacer(minLength: 0)
    }

    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}
