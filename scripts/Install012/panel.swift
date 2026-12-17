import AppKit

let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "org.nekopane.NekoPane")
guard apps.count == 1, let app = apps.first, app.isFinishedLaunching,
      app.bundleURL?.path == NSHomeDirectory() + "/Applications/NekoPane.app" else {
    fatalError("Expected a single installed NekoPane")
}
let deadline = Date(timeIntervalSinceNow: 10)
while Date() < deadline {
    if let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
       rows.contains(where: { row in
          guard row[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier,
                row[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue,
                let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
          return rect.width >= 390 && rect.height >= 64
       }) {
        print("PASS NekoPane panel visible, pid", app.processIdentifier)
        exit(0)
    }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
}
fatalError("Panel did not open")
