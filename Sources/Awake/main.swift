import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// Matches LSUIElement, for runs outside the bundle.
app.setActivationPolicy(.accessory)
app.run()
