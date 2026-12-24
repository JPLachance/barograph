import AppKit
import BarographCore
import MetricItems

// barograph-menubar: chosen metrics in the menu bar, read from VictoriaMetrics.
// A client only: it listens on nothing and can do nothing but query.

logName = "barograph-menubar"

guard geteuid() != 0 else { log("refusing to run as root"); exit(2) }
guard let options = Options(CommandLine.arguments) else { print(Options.usage); exit(2) }

let password: String
switch readSecretFile(options.passwordFile) {
case .success(let secret): password = secret
case .failure(let error): log("\(error)"); exit(2)
}

// Always this Mac, whatever the options say.
let server = VictoriaMetrics(url: URL(string: "http://127.0.0.1:\(options.port)")!,
                             user: "barograph", password: password, timeout: 3)

MainActor.assumeIsolated {   // top-level code runs on the main thread
    NSApplication.shared.setActivationPolicy(.accessory)   // no Dock icon; before the status item, which needs it
    let menuBar = MenuBar(file: ItemsFile(path: options.itemsFile),
                          reader: MetricReader { server.query($0, lookback: options.lookback) },
                          command: options.command)
    menuBar.start(every: options.interval)
    NSApplication.shared.run()
}
