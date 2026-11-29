import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
if !Diagnostics.runIfRequested() { app.delegate = delegate }
app.setActivationPolicy(.accessory) // no Dock icon, never steals the menu bar
app.run()
