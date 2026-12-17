import AppKit

enum SmokeFailure: Error {
    case requiresCleanRunner, launchTimedOut, quitFailed, hotKeyFailed, escapeFailed
}

@MainActor
func waitFor(_ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: 20)
    while !condition() {
        guard Date() < deadline else { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    return true
}

@MainActor
func panelOnScreen(_ pid: pid_t) -> Bool? {
    let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    guard let windows = entries as? [[String: Any]], !windows.isEmpty else { return nil }
    return windows.contains { entry in
        guard entry[kCGWindowOwnerPID as String] as? Int32 == pid,
              entry[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue,
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { return false }
        return rect.width >= 390 && rect.height >= 64
    }
}

func press(_ key: CGKeyCode, flags: CGEventFlags, process: pid_t? = nil) throws {
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
        else { throw SmokeFailure.hotKeyFailed }
        event.flags = flags
        if let process { event.postToPid(process) }
        else { event.post(tap: .cghidEventTap) }
    }
}

let files = FileManager.default
let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
    .appendingPathComponent("NekoPane")
guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
      !files.fileExists(atPath: support.path) else { throw SmokeFailure.requiresCleanRunner }

let process = Process()
process.executableURL = URL(fileURLWithPath: "dist/NekoPane.app/Contents/MacOS/NekoPane")
try process.run()
defer { if process.isRunning { process.terminate() } }

let database = support.appendingPathComponent("history.sqlite")
guard waitFor({
    guard let app = NSRunningApplication(processIdentifier: process.processIdentifier) else { return false }
    let size = try? database.resourceValues(forKeys: [.fileSizeKey]).fileSize
    return app.isFinishedLaunching && app.bundleIdentifier == "org.nekopane.NekoPane"
        && app.activationPolicy == .accessory && (size ?? 0) > 0
}) else { throw SmokeFailure.launchTimedOut }

if CGPreflightPostEventAccess() {
    // The history store opens before the main thread registers global shortcuts.
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
    let pid = process.processIdentifier
    guard process.isRunning, panelOnScreen(pid) == false else { throw SmokeFailure.hotKeyFailed }
    try press(49, flags: .maskAlternate)
    guard waitFor({ panelOnScreen(pid) == true }) else { throw SmokeFailure.hotKeyFailed }
    try press(53, flags: [], process: pid)
    guard waitFor({ panelOnScreen(pid) == false }), process.isRunning else { throw SmokeFailure.escapeFailed }
    print("The packaged app appeared on Option-Space and hid on Escape.")
} else {
    print("Event posting unavailable. Packaged hotkey check skipped.")
}

guard NSRunningApplication(processIdentifier: process.processIdentifier)?.terminate() == true,
      waitFor({ !process.isRunning }), process.terminationReason == .exit, process.terminationStatus == 0
else { throw SmokeFailure.quitFailed }
print("NekoPane launched as a menu bar app, opened its history store and quit cleanly.")
