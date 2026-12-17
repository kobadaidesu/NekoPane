import AppKit
import NekoCore

@MainActor
public enum NekoPaneApplication {
    public static func run() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.count == 2, arguments.first == "--export-icon-set" {
            do { try IconSet.write(to: URL(fileURLWithPath: arguments[1], isDirectory: true)) }
            catch { FileHandle.standardError.write(Data("Could not create icon set.\n".utf8)); exit(1) }
            return
        }

        let app = NSApplication.shared
        #if NEKOPANE_DIAGNOSTICS
        let document = arguments.first == "--full-screen-probe" && arguments.count == 2
        app.setActivationPolicy(document ? .regular : .accessory)
        #else
        app.setActivationPolicy(.accessory)
        #endif
        let delegate = NekoDelegate(arguments: arguments)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class NekoDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let arguments: [String]
    let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private(set) var settings: SettingsWindow?
    private var idleShutdown: Task<Void, Never>?
    private var quitting = false
    private var library: ChatLibrary!
    private(set) var shortcuts: Shortcuts!
    private(set) var loadedPanel: PanelController?
    var controller: PanelController! {
        if let loadedPanel { return loadedPanel }
        guard let library, let cli, let shortcuts else { return nil }
        let panel = PanelController(library: library, provider: cli, shortcuts: shortcuts, defaults: defaults)
        loadedPanel = panel
        pet = PetHost(defaults: defaults, directory: directory)
        panel.petHeight = pet.heightAbovePanel
        panel.frameChanged = { [weak self] in
            guard let self, let window = self.loadedPanel?.panel else { return }
            self.pet.position(on: window)
        }
        panel.showSettings = { [weak self] tab in self?.preferences(tab: tab) }
        panel.signIn = { [weak self] in self?.preferences(tab: .account, login: true) }
        panel.didChange = { [weak self] in self?.panelChanged() }
        if pet.onDesktop { pet.update(panel: panel.panel, state: .idle) }
        pet.restore()
        return panel
    }
    private(set) var pet: PetHost!
    private(set) var cli: CodexClient!
    private(set) var executable: URL?
    private(set) var directory: URL!
    private(set) var defaults = UserDefaults.standard
    private(set) var diagnostics = false

    init(arguments: [String]) {
        self.arguments = arguments
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        directory = support?.appendingPathComponent("NekoPane", isDirectory: true)
        #if NEKOPANE_DIAGNOSTICS
        if DiagnosticRun.recognizes(arguments) {
            diagnostics = true
            directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defaults = UserDefaults(suiteName: "NekoPane.Tests." + directory.lastPathComponent)!
            if arguments.first == "--screenshots" { defaults.set("", forKey: "codexPath") }
        }
        #endif
        guard let directory else { fatalLaunch(); return }
        let folder = directory
        Task {
            let store: HistoryStore?
            do {
                store = try await Task.detached(priority: .userInitiated) {
                    try Self.prepare(folder)
                    return try HistoryStore(url: folder.appendingPathComponent("history.sqlite"))
                }.value
            } catch {
                guard (try? Self.prepare(folder)) != nil else { fatalLaunch(); return }
                store = nil
            }
            start(with: store)
        }
    }

    private nonisolated static func prepare(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attributes = try fm.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0
        else { throw CocoaError(.fileWriteNoPermission) }
    }

    private func fatalLaunch() {
        if diagnostics { exit(1) }
        let alert = NSAlert()
        alert.messageText = localized("NekoPane couldn’t open its private folder.", "NekoPane の保存先を開けません。")
        alert.informativeText = localized("Check permissions for NekoPane in your Application Support folder.",
                                          "Application Support 内の NekoPane フォルダのアクセス権を確認してください。")
        alert.runModal()
        NSApp.terminate(nil)
    }

    private func start(with store: HistoryStore?) {
        shortcuts = Shortcuts(defaults: defaults)
        library = ChatLibrary(store: store)
        executable = Self.locateCLI(defaults: defaults)
        cli = makeClient(executable)
        installMenu()
        if !diagnostics {
            shortcuts.registerGlobal { [weak self] action in self?.controller.perform(action) }
            shortcuts.onChange = { [weak self] in self?.updateStatus() }
            if !shortcuts.conflicts.isEmpty { preferences(tab: .shortcuts) }
        }
        updateStatus()
        if defaults.bool(forKey: "petOnDesktop"), defaults.object(forKey: "pet") as? Bool != false {
            _ = controller
        }
        #if NEKOPANE_DIAGNOSTICS
        if diagnostics {
            Task { await DiagnosticRun.start(self, arguments: arguments) }
        }
        #endif
    }

    private func makeClient(_ path: URL?, storage: CodexLoginStorage = .keyring) -> CodexClient {
        CodexClient(executable: path, home: directory.appendingPathComponent("Codex"), storage: storage)
    }

    private static func isExecutable(_ path: String) -> Bool {
        var directory: ObjCBool = false
        let fm = FileManager.default
        return path.hasPrefix("/") && fm.fileExists(atPath: path, isDirectory: &directory)
            && !directory.boolValue && fm.isExecutableFile(atPath: path)
    }

    static func locateCLI(defaults: UserDefaults) -> URL? {
        if let saved = defaults.string(forKey: "codexPath") {
            return isExecutable(saved) ? URL(fileURLWithPath: saved) : nil
        }
        let standard = [
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex"
        ]
        let environment = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":") ?? []
        let fromPath = environment.filter { $0.hasPrefix("/") }.map { String($0) + "/codex" }
        return (standard + fromPath).first(where: { isExecutable($0) })
            .map { URL(fileURLWithPath: $0) }
    }

    func signOut() async throws {
        try library.checkServerChange()
        try await cli.logout()
    }

    func selectCLI(_ url: URL?) async throws {
        try library.checkServerChange()
        if let url, !Self.isExecutable(url.path) { throw ChatFailure.unavailable }
        defaults.set(url?.path, forKey: "codexPath")
        executable = Self.locateCLI(defaults: defaults)
        await replaceClient(storage: .keyring)
    }

    func beginLogin(storage: CodexLoginStorage) async throws -> BrowserLogin {
        if cli.storage != storage {
            try library.checkServerChange()
            await replaceClient(storage: storage)
        }
        return try await cli.startLogin()
    }

    private func replaceClient(storage: CodexLoginStorage) async {
        idleShutdown?.cancel()
        idleShutdown = nil
        let oldClient = cli
        cli = makeClient(executable, storage: storage)
        loadedPanel?.provider = cli
        await oldClient?.shutdown()
    }

    func panelChanged() {
        let pose: PetState
        switch controller.session?.phase {
        case .waiting, .stopping: pose = .thinking
        case .streaming: pose = .responding
        case .failed: pose = .error
        case .ready:
            pose = controller.session?.exchanges.last?.outcome == .complete ? .completed : .listening
        case nil: pose = .idle
        }
        pet.update(panel: controller.panel, state: pose)
        controller.petHeight = pet.heightAbovePanel
        scheduleShutdown()
    }

    func scheduleShutdown() {
        #if NEKOPANE_DIAGNOSTICS
        guard !diagnostics || arguments.first == "--editor-probe" else { return }
        #endif
        if loadedPanel?.visible == true || library.hasActiveTurns || library.hasTemporaryThread
            || settings?.window?.isVisible == true || settings?.waitingForLogin == true {
            idleShutdown?.cancel()
            idleShutdown = nil
        } else if idleShutdown == nil {
            idleShutdown = Task { [weak self, client = cli] in
                let running = await client?.isRunning == true
                guard !Task.isCancelled else { return }
                guard running else { self?.idleShutdown = nil; return }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard let self else { return }
                self.idleShutdown = nil
                await client?.shutdownIfIdle()
            }
        }
    }

    func preferences(tab: PreferencesTab = .general, login: Bool = false) {
        controller.hide(restore: false)
        if settings == nil { settings = SettingsWindow(app: self) }
        settings?.present(tab: tab, login: login)
        scheduleShutdown()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        settings?.checkLoginOnReturn()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let controller, !controller.visible { controller.invoke() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let cli, !quitting else { return .terminateNow }
        quitting = true
        shortcuts?.unregisterGlobal()
        idleShutdown?.cancel()
        Task {
            await cli.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func updateStatus() {
        let conflict = !shortcuts.conflicts.isEmpty
        let name = conflict ? "exclamationmark.circle" : "cat"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "NekoPane")
        image?.isTemplate = true
        status.button?.image = image
        status.button?.title = image == nil ? "NekoPane" : ""
        status.button?.toolTip = "NekoPane  " + shortcuts.label(.toggle)
    }

    private func installMenu() {
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        let main = NSMenu()
        let app = NSMenuItem()
        main.addItem(app)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: localized("Quit NekoPane", "NekoPane を終了"),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.setSubmenu(appMenu, for: app)
        let edit = NSMenuItem()
        main.addItem(edit)
        let items = NSMenu(title: localized("Edit", "編集"))
        for (title, action, key) in [
            (localized("Undo", "取り消す"), Selector(("undo:")), "z"),
            (localized("Cut", "カット"), #selector(NSText.cut(_:)), "x"),
            (localized("Copy", "コピー"), #selector(NSText.copy(_:)), "c"),
            (localized("Paste", "ペースト"), #selector(NSText.paste(_:)), "v"),
            (localized("Select All", "すべてを選択"), #selector(NSText.selectAll(_:)), "a")
        ] {
            items.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        main.setSubmenu(items, for: edit)
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let appVersion {
            menu.addItem(withTitle: "NekoPane \(appVersion)", action: nil, keyEquivalent: "")
        }
        func action(_ text: String, _ command: Command) {
            let item = menu.addItem(withTitle: text, action: #selector(performMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command.rawValue
            if !shortcuts.conflicts.contains(command) { shortcuts.apply(command, to: item) }
        }
        let toggle = loadedPanel?.visible == true ? localized("Hide NekoPane", "隠す") : localized("Ask NekoPane", "質問する")
        action(toggle, .toggle)
        action(localized("Ask about selected text", "選択したテキストを添付"), .attach)
        if !shortcuts.conflicts.isEmpty {
            action(localized("Resolve shortcut conflict…", "ショートカットの競合を解消…"), .settings)
        }
        if loadedPanel?.session?.busy == true { action(localized("Stop generating", "生成を停止"), .stop) }
        menu.addItem(.separator())
        let selected = loadedPanel?.mode ?? defaults.string(forKey: "context").flatMap(ChatMode.init(rawValue:)) ?? .perApp
        for mode in ChatMode.allCases {
            let item = menu.addItem(withTitle: mode.label, action: #selector(contextChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = selected == mode ? .on : .off
        }
        menu.addItem(.separator())
        action(localized("Settings…", "設定…"), .settings)
        menu.addItem(withTitle: localized("Quit NekoPane", "NekoPane を終了"),
                     action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func performMenuItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let command = Command(rawValue: raw) else { return }
        if command == .settings, !shortcuts.conflicts.isEmpty { preferences(tab: .shortcuts) }
        else { controller.perform(command) }
    }

    @objc private func contextChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = ChatMode(rawValue: raw) else { return }
        controller.switchMode(mode)
    }
}
