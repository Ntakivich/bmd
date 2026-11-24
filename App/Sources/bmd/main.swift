import SwiftUI

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    Snapshots.render(to: arguments[index + 1])
} else if let index = arguments.firstIndex(of: "--icon"), index + 1 < arguments.count {
    AppIcon.render(to: arguments[index + 1], preview: arguments.contains("--preview"))
} else if arguments.contains("--selftest") {
    SelfTest.run()
} else {
    BMDApp.main()
}
