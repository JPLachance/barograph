import AppKit
import BarographCore
import MetricItems

// barograph-menubar: chosen metrics in the menu bar, read from VictoriaMetrics.
// A client only: it listens on nothing and can do nothing but query.

logName = "barograph-menubar"

guard geteuid() != 0 else { log("refusing to run as root"); exit(2) }
// A click on a widget after Quit: macOS starts the app, but only launchd knows its options.
// Let launchd start it, with the job that install.sh wrote.
if CommandLine.arguments.count == 1, Bundle.main.bundleIdentifier != nil {
    _ = try? Process.run(URL(fileURLWithPath: "/bin/launchctl"), arguments: ["kickstart", "gui/\(getuid())/dev.barograph.menubar"])
    exit(0)
}
guard let options = Options(CommandLine.arguments) else { print(Options.usage); exit(2) }

let password: String
switch readSecretFile(options.passwordFile) {
case .success(let secret): password = secret
case .failure(let error): log("\(error)"); exit(2)
}

umask(0o077)   // the widgets' snapshot is a copy of the history

// Always this Mac, whatever the options say.
let server = VictoriaMetrics(url: URL(string: "http://127.0.0.1:\(options.port)")!,
                             user: "barograph", password: password, timeout: 3)
let reader = MetricReader { server.query($0, lookback: options.lookback) }

MainActor.assumeIsolated {   // top-level code runs on the main thread
    NSApplication.shared.setActivationPolicy(.accessory)   // no Dock icon; before the status item, which needs it
    let widgets = options.widgetsFolder.map { folder in
        WidgetFeeder(folder: folder, names: options.widgetNames, builder: SnapshotBuilder(
            // More patience than the menu bar: nobody waits for this one.
            reader: MetricReader(patience: 30) { server.query($0, lookback: options.lookback) }, lookback: options.lookback,
            query: { server.series($0) },
            rangeQuery: { server.series($0, from: $1, to: $2, step: $3) }))
    }
    let menuBar = MenuBar(file: ItemsFile(path: options.itemsFile), reader: reader,
                          command: options.command, widgets: widgets)
    NSApplication.shared.delegate = menuBar   // for clicks on a widget
    menuBar.start(every: options.interval)
    NSApplication.shared.run()
}
