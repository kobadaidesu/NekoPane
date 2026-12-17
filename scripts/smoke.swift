import AppKit

enum SmokeFailure: Error {
    case requiresCleanRunner, launchTimedOut, quitFailed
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

guard NSRunningApplication(processIdentifier: process.processIdentifier)?.terminate() == true,
      waitFor({ !process.isRunning }), process.terminationReason == .exit, process.terminationStatus == 0
else { throw SmokeFailure.quitFailed }
print("NekoPane launched as a menu bar app, opened its history store and quit cleanly.")
