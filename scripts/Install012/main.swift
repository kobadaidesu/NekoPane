import AppKit
import CryptoKit
import Darwin

let identifier = "org.nekopane.NekoPane"
let files = FileManager.default
let knownBuilds = [
    "0.1.0": "c60b7b364d8453f7e442b958ce71a61e02057024b6a8906d68e3cf9794928718",
    "0.1.1": "51b6485578a1342de33b2d26f31d0baff97cfb7c2db5e9f34ef06c1738c52302",
    "0.1.2": "9f4350b3d0879353dc00e57b8ef082f710c7ce17698b62a7ca04b816b55a33d1"
]
let resources = [
    "Info.plist": "f2c7740c2aff78bdaa8ff1f53985453158ab376e6d08848746843d2f25f70863",
    "_CodeSignature/CodeResources": "4f8385d97d33cbb7bd8441bcc6c5d47e429c14a2d9691c4df5f0304c2daa365a",
    "Resources/LICENSE": "56938afb9a487d2e29d7b0bbc043d5e230920baa40eebe76e167e789c216bd18",
    "Resources/NekoPane.icns": "215c14f5bd9adfbc12f73d98b90c71711862fa97dd5b24ab05f43d8d090d9f09"
]

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

func digest(_ url: URL) throws -> String {
    let data = try Data(contentsOf: url)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func version(_ bundle: URL) throws -> String {
    let base = bundle.appendingPathComponent("Contents")
    let binary = base.appendingPathComponent("MacOS/NekoPane")
    let plist = try Data(contentsOf: base.appendingPathComponent("Info.plist"))
    guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
          info["CFBundleIdentifier"] as? String == identifier,
          info["CFBundleExecutable"] as? String == "NekoPane",
          let value = info["CFBundleShortVersionString"] as? String,
          let expected = knownBuilds[value],
          files.isExecutableFile(atPath: binary.path),
          try digest(binary) == expected else {
        throw Problem("配布した NekoPane と一致しないため、更新を中止しました。")
    }
    if value == "0.1.2" {
        for (name, hash) in resources {
            guard try digest(base.appendingPathComponent(name)) == hash else {
                throw Problem("NekoPane 0.1.2 のファイルを検証できません。")
            }
        }
    }
    return value
}

@MainActor
func running() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { !$0.isTerminated }
}

@MainActor
func stopNekoPane() async throws {
    let apps = running()
    for app in apps {
        guard let url = app.bundleURL, app.executableURL?.lastPathComponent == "NekoPane" else {
            throw Problem("起動中の NekoPane を確認できません。")
        }
        _ = try version(url)
    }
    for app in apps { _ = app.terminate() }
    for _ in 0..<200 {
        if running().isEmpty && apps.allSatisfy(\.isTerminated) { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    throw Problem("NekoPane が終了しませんでした。作業中の回答を確認してから再度お試しください。")
}

func move(_ source: URL, to destination: URL, replacing: Bool) throws {
    let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
    if renamex_np(source.path, destination.path, flags) != 0 {
        let code = errno
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}

@MainActor
func install() async throws {
    let source = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NekoPane.app")
    guard try version(source) == "0.1.2" else { throw Problem("更新用のアプリを確認できません。") }
    let global = URL(fileURLWithPath: "/Applications", isDirectory: true)
    let local = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    let existing = [global, local].filter { files.fileExists(atPath: $0.appendingPathComponent("NekoPane.app").path) }
    guard existing.count <= 1 else {
        throw Problem("アプリケーションフォルダに NekoPane が 2 つあるため、更新を中止しました。")
    }
    let folder = existing.first ?? (files.isWritableFile(atPath: global.path) ? global : local)
    if folder == local { try files.createDirectory(at: local, withIntermediateDirectories: true) }
    let target = folder.appendingPathComponent("NekoPane.app")
    guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path,
          target.resolvingSymlinksInPath().path == target.standardizedFileURL.path else {
        throw Problem("リンク先のアプリは置き換えられません。")
    }
    let previous = existing.isEmpty ? nil : try version(target)
    let stage = folder.appendingPathComponent(".NekoPane-" + UUID().uuidString)
    let copy = stage.appendingPathComponent("NekoPane.app")
    let replace = previous != "0.1.2"
    if replace {
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try files.copyItem(at: source, to: copy)
        guard try version(copy) == "0.1.2" else { throw Problem("コピーの検証に失敗しました。") }
    }
    try await stopNekoPane()
    if replace {
        if let previous, try version(target) != previous { throw Problem("更新中にアプリが変更されました。") }
        try move(copy, to: target, replacing: previous != nil)
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    do {
        guard try version(target) == "0.1.2" else { throw Problem("バージョンを確認できません。") }
        let app = try await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
        for _ in 0..<150 {
            if app.isFinishedLaunching || app.isTerminated { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(750))
        guard app.bundleIdentifier == identifier, app.bundleURL?.standardizedFileURL.path == target.path,
              app.isFinishedLaunching, !app.isTerminated else { throw Problem("起動を確認できませんでした。") }
        _ = try? await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
    } catch {
        if replace && previous != nil && running().isEmpty {
            try move(copy, to: target, replacing: true)
            _ = try? await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
        }
        throw error
    }
    if replace {
        if let previous {
            let backup = stage.appendingPathComponent("NekoPane-" + previous + ".backup")
            try? files.moveItem(at: copy, to: backup)
        } else {
            _ = rmdir(stage.path)
        }
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
Task { @MainActor in
    do {
        try await install()
        print("NekoPane 0.1.2 started")
        exit(0)
    } catch {
        let message = error.localizedDescription
        print("Update failed", message)
        if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != "true" {
            let alert = NSAlert()
            alert.messageText = "NekoPane の更新を完了できませんでした"
            alert.informativeText = message
            application.activate()
            alert.runModal()
        }
        exit(1)
    }
}
application.run()
