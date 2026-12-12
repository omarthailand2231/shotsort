import AppKit

let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--selftest"), i + 1 < arguments.count {
    exit(SelfTest.run(root: URL(fileURLWithPath: arguments[i + 1])) ? 0 : 1)
}

let app = NSApplication.shared
app.setActivationPolicy(arguments.contains("--test") ? .accessory : .regular)
let controller = AppController()
app.delegate = controller
app.run()
