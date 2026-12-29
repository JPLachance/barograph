import BarographCore
import Foundation
import MetricItems
import WidgetKit

/// Gives the desktop widgets their data: writes the snapshot, and tells macOS to show it.
/// The widgets themselves cannot reach VictoriaMetrics.
@MainActor
final class WidgetFeeder {
    private let path: String
    private let names: Bool
    private let builder: SnapshotBuilder
    private let queue = DispatchQueue(label: "dev.barograph.menubar.widgets", qos: .utility)
    private var schedule = WidgetSchedule()
    private var busy = false
    /// The last trends read, and the items that they are of.
    private var history: (items: [Item], snapshot: WidgetSnapshot)?
    /// The last readings of the menu bar.
    private var latest: (items: [Item], readings: [Reading], at: Date)?
    /// What the widgets show now.
    private var published: WidgetSnapshot?

    init(folder: String, names: Bool, builder: SnapshotBuilder) {
        path = folder + "/snapshot.json"
        self.names = names
        self.builder = builder
    }

    /// Called with each reading that the menu bar shows, so never while the display sleeps.
    /// The widgets get the same values, not a second reading that could differ.
    func show(_ items: [Item], _ readings: [Reading]) {
        latest = (items, readings, Date())
        if !busy, schedule.isDue(items, now: Date()) {
            busy = true
            Task {
                defer { busy = false }
                await readHistory(items)
            }
        }
        // Without any value, the snapshot before is worth more, and it shows its age.
        guard readings.contains(where: { if case .value = $0 { return true } else { return false } }) else { return }
        Task { await publish() }
    }

    private func readHistory(_ items: [Item]) async {
        let builder = builder, names = names
        let snapshot = await withCheckedContinuation { answer in queue.async { answer.resume(returning: builder.build(items, names: names)) } }
        guard let snapshot else {
            schedule.failed(items, now: Date())
            return log("widgets not updated: barograph has no recent measurements")
        }
        history = (items, snapshot)
        schedule.wrote(items, now: Date())
        await publish()
    }

    /// The last trends with the last readings, if they are of the same list: it can change while
    /// the trends are read.
    private func publish() async {
        guard let history, let latest, history.items == latest.items else { return }
        let snapshot = history.snapshot.with(latest.readings, at: latest.at)
        guard snapshot.isNews(after: published) else { return }
        published = snapshot
        let path = path
        let problem: String? = await withCheckedContinuation { answer in
            queue.async {
                do { try snapshot.write(path); answer.resume(returning: nil) } catch { answer.resume(returning: "\(error)") }
            }
        }
        if let problem { return log("widgets not updated: \(problem)") }   // again within a minute
        WidgetCenter.shared.reloadAllTimelines()
    }
}
