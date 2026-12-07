// iMessage Wrapped: native Mac app.
// One window, one web view showing the story page that ships inside the app.
// The app is sandboxed with no network entitlement, so macOS itself blocks it from the internet.
import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
