import BarographCore
import Foundation

struct Options {
    var port: UInt16 = 18428
    var passwordFile = ""
    var itemsFile = ""
    var command = ""
    var interval: Double = 10
    var widgetsFolder: String?
    var widgetNames = false

    static let usage = """
    barograph-menubar: chosen metrics in the menu bar

      --items-file <path>       the metrics to show, in order (JSON)
      --password-file <path>    VictoriaMetrics' password
      --port <port>             VictoriaMetrics' port on 127.0.0.1 (default 18428)
      --interval <seconds>      time between two readings (default 10)
      --barograph <path>        the barograph command, to open the dashboards
      --widgets-folder <path>   keep the desktop widgets' data in this folder
      --widget-names <yes|no>   offer lists with the names of apps too (default no)
    """

    /// The options, or nil when an argument is unknown, invalid or missing.
    init?(_ arguments: [String]) {
        var rest = arguments.dropFirst()
        while let flag = rest.popFirst() {
            guard let value = rest.popFirst() else { return nil }
            switch flag {
            case "--items-file": itemsFile = value
            case "--password-file": passwordFile = value
            case "--barograph": command = value
            case "--widgets-folder": widgetsFolder = value
            case "--widget-names":
                guard ["yes", "no"].contains(value) else { return nil }
                widgetNames = value == "yes"
            case "--port":
                guard let port = UInt16(value) else { return nil }
                self.port = port
            case "--interval":
                guard let interval = Double(value), (1...3600).contains(interval) else { return nil }
                self.interval = interval
            default: return nil
            }
        }
        guard ![passwordFile, itemsFile, command].contains("") else { return nil }
    }

    /// Seconds after which a value is stale: three samples, and at least a minute.
    var lookback: Int { max(60, Int((interval * 3).rounded(.up))) }
}
