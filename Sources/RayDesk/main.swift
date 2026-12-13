import AppKit

let app = NSApplication.shared
if Bundle.main.bundleIdentifier == "local.raydesk.preview" {
    UserDefaults.standard.addSuite(named: "local.raydesk")
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
