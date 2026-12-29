import MetricWidgets
import SwiftUI

// barograph-widget: the desktop widgets, an extension of the menu bar app. macOS starts
// it, in a sandbox without network. It reads the snapshot and nothing else.
@main
enum Main {
    static func main() {
        if #available(macOS 14, *) { Widgets.main() }   // Info.plist keeps it off macOS 13
    }
}
