#if NEKOPANE_DIAGNOSTICS
import AppKit
import Darwin
import NekoCore

@MainActor
enum DiagnosticRun {
    private static var stopSource: DispatchSourceSignal?

    static func recognizes(_ arguments: [String]) -> Bool {
        guard let mode = arguments.first else { return false }
        if mode == "--full-screen-probe" { return true }
        return ["--screenshots", "--profile-scroll", "--editor-probe", "--panel-performance",
                "--measure-idle", "--measure-with-codex", "--measure-after-stream", "--measure-leaks",
                "--measure-preloaded", "--measure-first-frame", "--measure-preloaded-frame", "--measure-combined"].contains(mode)
    }

    static func start(_ app: NekoDelegate, arguments: [String]) async {
        guard app.diagnostics, let root = app.directory, UUID(uuidString: root.lastPathComponent) != nil,
              root.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL
        else { exit(1) }
        do {
            guard arguments.count >= 2 else { throw Failure("Expected an output path") }
            let output = URL(fileURLWithPath: arguments[1])
            switch arguments[0] {
            case "--screenshots":
                let menu = NSMenu()
                app.menuNeedsUpdate(menu)
                guard menu.numberOfItems > 0, app.loadedPanel == nil else { throw Failure("Menu eagerly created panel") }
                try await ScreenRun.run(app.controller, output: output)
            case "--profile-scroll":
                guard arguments.count == 3, let variant = ScrollProfile.Variant(rawValue: arguments[2])
                else { throw Failure("Expected scroll variant") }
                try await PanelPerformance.profile(controller: app.controller, output: output, variant: variant)
            case "--editor-probe": try await EditorProbe.run(app, output: output)
            case "--full-screen-probe":
                try await FullScreenProbe().run(app, output: output, child: arguments.dropFirst(2).first == "--panel")
            case "--panel-performance": try await PanelPerformance.run(app.controller, output: output)
            default:
                try await measure(app, arguments: arguments, marker: output)
                return
            }
            await finish(app, status: 0)
        } catch {
            FileHandle.standardError.write(Data("Diagnostic failed. \(error.localizedDescription) (\(error))\n".utf8))
            await finish(app, status: 1)
        }
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static func measure(_ app: NekoDelegate, arguments: [String], marker: URL) async throws {
        signal(SIGTERM, SIG_IGN)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        stop.setEventHandler { Task { @MainActor in await finish(app, status: 0) } }
        stopSource = stop
        stop.resume()

        if arguments[0] != "--measure-leaks" { app.shortcuts.registerGlobal { _ in } }
        var characters = 0
        var firstFrame: Double?
        switch arguments[0] {
        case "--measure-idle":
            guard app.loadedPanel == nil else { throw Failure("Panel loaded before first use") }
        case "--measure-preloaded", "--measure-preloaded-frame":
            guard let panel = app.controller, !panel.visible else { throw Failure("Panel preloading failed") }
            if arguments[0] == "--measure-preloaded-frame" {
                firstFrame = try await PanelPerformance.firstInvocation(app)
            }
        case "--measure-first-frame":
            guard app.loadedPanel == nil else { throw Failure("Expected a cold panel") }
            firstFrame = try await PanelPerformance.firstInvocation(app)
        case "--measure-with-codex", "--measure-combined":
            guard arguments.count == 3 else { throw Failure("Missing native Codex path") }
            try await app.selectCLI(URL(fileURLWithPath: arguments[2]))
            guard try await !app.cli.isSignedIn(), try await !app.cli.models().isEmpty
            else { throw Failure("Expected an isolated, signed-out server with a model catalog") }
            if arguments[0] == "--measure-combined" {
                characters = try await PanelPerformance.renderAndHide(app.controller)
            }
        case "--measure-after-stream":
            characters = try await PanelPerformance.renderAndHide(app.controller)
        case "--measure-leaks":
            guard arguments.count == 3 else { throw Failure("Missing control") }
            let mode = arguments[2]
            let plain = mode == "textKit" || mode == "legacy" ? PanelPerformance.TextControl(modern: mode == "textKit") : nil
            PanelPerformance.TextControl.active = plain
            if mode == "noBackdrop" { ScrollProfile.active = ScrollProfile(.noBackdrop) }
            if mode == "noFollow" { app.controller.pane.transcript.skipFollowing = true }
            func trial() async throws -> Int {
                if let plain { return try await plain.run() }
                let checkEnd = mode != "noFollow" && mode != "noVerify"
                return try await PanelPerformance.renderAndHide(app.controller, checkEnd: checkEnd)
            }
            characters = try await trial()
            try writeMarker(marker.appendingPathExtension("warm"), characters: characters)
            let next = await Task.detached { FileHandle.standardInput.readData(ofLength: 1) }.value
            guard next == Data([1]) else { throw Failure("Missing allocation baseline") }
            for _ in 0..<10 {
                characters += try await trial()
            }
        default: throw Failure("Unknown measurement")
        }

        try writeMarker(marker, characters: characters, firstFrame: firstFrame)
    }

    private static func writeMarker(_ marker: URL, characters: Int, firstFrame: Double? = nil) throws {
        var state: [String: Any] = [
            "pid": getpid(), "ready": true, "footprintBytes": try PanelPerformance.footprint(),
            "streamedCharacters": characters
        ]
        if let firstFrame { state["firstFrameMs"] = firstFrame }
        try JSONSerialization.data(withJSONObject: state).write(to: marker, options: .atomic)
    }

    private static func finish(_ app: NekoDelegate, status: Int32) async {
        stopSource?.cancel()
        app.shortcuts.unregisterGlobal()
        app.loadedPanel?.hide(restore: false)
        await app.cli.shutdown()
        app.defaults.removePersistentDomain(forName: "NekoPane.Tests." + app.directory.lastPathComponent)
        try? FileManager.default.removeItem(at: app.directory)
        exit(status)
    }
}
#endif
