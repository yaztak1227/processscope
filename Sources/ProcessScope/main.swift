import AppKit
import Darwin

let diagnosticResult = DiagnosticRunner.run(arguments: CommandLine.arguments)
switch diagnosticResult {
case let .launchGUI(appearance):
    let application = NSApplication.shared
    application.appearance = appearance.flatMap(NSAppearance.init(named:))
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
case let .exit(code):
    exit(code)
}
