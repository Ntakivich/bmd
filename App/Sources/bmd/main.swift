import SwiftUI

let arguments = CommandLine.arguments
// The developer modes work on sample data or start sessions of their own: never in a person's history.
if ["--snapshot", "--windowtest", "--selftest"].contains(where: arguments.contains),
   ProcessInfo.processInfo.environment["BMD_DATA"] == nil {
    setenv("BMD_DATA", NSTemporaryDirectory() + "bmd-\(arguments.contains("--selftest") ? "selftest" : "dev")-\(getpid())", 1)
}
if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    Snapshots.render(to: arguments[index + 1])
} else if let index = arguments.firstIndex(of: "--icon"), index + 1 < arguments.count {
    AppIcon.render(to: arguments[index + 1], preview: arguments.contains("--preview"))
} else if arguments.contains("--selftest") {
    SelfTest.run()
} else {
    BMDApp.main()
}
