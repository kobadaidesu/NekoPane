import AppKit

let app = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 180),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.title = "NekoPane context test"
window.isRestorable = false
window.center()

_ = Task { @MainActor in
    defer { app.terminate(nil) }
    let root = Bundle.main.bundleURL.deletingLastPathComponent()
    let close = root.appendingPathComponent("context-close")
    let deadline = ContinuousClock.now + .seconds(20)
    app.activate()
    window.makeKeyAndOrderFront(nil)
    var ready = false
    while !FileManager.default.fileExists(atPath: close.path) {
        guard ContinuousClock.now < deadline, FileManager.default.fileExists(atPath: root.path) else { return }
        if !ready, app.isActive, window.isKeyWindow, window.occlusionState.contains(.visible) {
            try Data().write(to: root.appendingPathComponent("context-ready"), options: .atomic)
            ready = true
        }
        try await Task.sleep(for: .milliseconds(20))
    }
    try Data().write(to: root.appendingPathComponent("context-closed"), options: .atomic)
}
app.run()
