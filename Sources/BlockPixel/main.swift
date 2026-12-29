import AppKit

if let code = CommandLineTool.run(CommandLine.arguments) { exit(code) }
Language.matchSystemPanels()
let application = NSApplication.shared
application.setActivationPolicy(.regular)
application.delegate = AppDelegate.shared
application.run()
