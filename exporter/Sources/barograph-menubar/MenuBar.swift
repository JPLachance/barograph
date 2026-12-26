import AppKit
import BarographCore
import MetricItems

/// The status item and its menu. It holds no settings of its own: the items file is
/// read again at every refresh, whoever changed it.
@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
    private let file: ItemsFile
    private let reader: MetricReader
    private let command: String
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let readingsQueue = DispatchQueue(label: "dev.barograph.menubar.readings")
    private let averagesQueue = DispatchQueue(label: "dev.barograph.menubar.averages")

    /// The last items that could be read, and why the file can't be now.
    private var items = ItemsFile.defaults
    private var problem: String?
    private var shown: [(metric: Metric, reading: Reading)] = []
    private var refreshing = 0

    init(file: ItemsFile, reader: MetricReader, command: String) {
        self.file = file
        self.reader = reader
        self.command = command
    }

    func start(every interval: TimeInterval) {
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        // Digits of one width: the items beside this one don't move with each value.
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        statusItem.button?.imagePosition = .imageLeading
        drawTitle()

        let timer = Timer(timeInterval: interval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = interval / 10   // lets macOS group wakeups
        RunLoop.main.add(timer, forMode: .common)   // also while the menu is open
        refresh()
    }

    // MARK: Readings

    /// Skipped while nobody can look, or while a slow VictoriaMetrics still answers.
    @objc private func tick() {
        if refreshing == 0, CGDisplayIsAsleep(CGMainDisplayID()) == 0 { refresh() }
    }

    private func refresh() {
        loadItems()
        let metrics = items.map(\.metric), reader = reader
        refreshing += 1
        Task {
            let readings = await onQueue(readingsQueue) { reader.current(metrics) }
            refreshing -= 1
            shown = zip(metrics, readings).map { ($0, $1) }
            drawTitle()
        }
    }

    /// Queries block, so they never run on the main thread.
    private func onQueue(_ queue: DispatchQueue, _ ask: @escaping @Sendable () -> [Reading]) async -> [Reading] {
        await withCheckedContinuation { answer in queue.async { answer.resume(returning: ask()) } }
    }

    private func loadItems() {
        do {
            items = try file.load()
            problem = nil
        } catch {
            problem = "\(error)"
        }
    }

    private func drawTitle() {
        statusItem.button?.title = MenuBarTitle.text(shown)
        // Something to click on when there is no text.
        statusItem.button?.image = shown.isEmpty
            ? NSImage(systemSymbolName: "barometer", accessibilityDescription: "barograph") : nil
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        loadItems()
        menu.removeAllItems()
        if let problem {
            menu.addItem(note("Items file: \(problem)"))
            menu.addItem(.separator())
        }
        addReadings(to: menu)
        menu.addItem(.separator())
        menu.addItem(picker())
        menu.addItem(action("Edit Items…", #selector(editItems)))
        menu.addItem(action("Open Dashboards", #selector(openDashboards)))
        menu.addItem(.separator())
        menu.addItem(action("Quit", #selector(quit)))
    }

    /// One line per metric. The averages take longer to compute, so they are asked for
    /// only now, and join their line when they arrive.
    private func addReadings(to menu: NSMenu) {
        let rows = shown, reader = reader
        let lines = rows.map { note($0.metric.detail($0.reading)) }
        lines.forEach(menu.addItem)
        Task {
            let metrics = rows.map(\.metric)
            let averages = await onQueue(averagesQueue) { reader.dayAverages(metrics) }
            for (line, (row, average)) in zip(lines, zip(rows, averages)) {
                write(row.metric.detail(row.reading, dayAverage: average), on: line)
            }
        }
    }

    private func picker() -> NSMenuItem {
        let choices = NSMenu()
        choices.autoenablesItems = false
        for builtIn in BuiltIn.allCases {
            let choice = action(builtIn.title, #selector(toggle))
            choice.representedObject = builtIn.rawValue
            choice.state = items.contains(.builtIn(builtIn)) ? .on : .off
            choice.isEnabled = problem == nil   // never write over a file that can't be read
            choices.addItem(choice)
        }
        let item = NSMenuItem(title: "Show in Menu Bar", action: nil, keyEquivalent: "")
        item.submenu = choices
        return item
    }

    private func note(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        write(text, on: item)
        return item
    }

    /// Text to read, not to click: without a colour of its own, macOS greys it out.
    private func write(_ text: String, on item: NSMenuItem) {
        item.attributedTitle = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor.labelColor, .font: NSFont.menuFont(ofSize: 0),
        ])
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    // MARK: Actions

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let builtIn = BuiltIn(rawValue: name) else { return }
        attempt { try file.toggle(builtIn) }
        refresh()
    }

    @objc private func editItems() {
        attempt {
            if !file.exists { try file.save(items) }
            try run("/usr/bin/open", "-t", file.path)
        }
    }

    @objc private func openDashboards() {
        attempt { try run(command, "open") }
    }

    /// A clean exit: launchd starts the menu bar again at the next login, not now.
    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func run(_ program: String, _ arguments: String...) throws {
        _ = try Process.run(URL(fileURLWithPath: program), arguments: arguments)
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { log("\(error)") }
    }
}
