import AppKit
import NekoCore
import SwiftUI
import UniformTypeIdentifiers

enum PreferencesTab { case general, account, shortcuts, pet }

@MainActor
final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private let options: Options
    var waitingForLogin: Bool { options.waitingForLogin }

    init(app: NekoDelegate) {
        options = Options(app: app)
        let content = NSHostingController(rootView: Preferences(options: options))
        // An accessory may still be inactive when the user leaves the quick panel for Settings.
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: content.view.fittingSize),
                             styleMask: [.titled, .closable, .miniaturizable, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.contentViewController = content
        window.becomesKeyOnlyIfNeeded = false
        window.hidesOnDeactivate = false
        window.isFloatingPanel = false
        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.title = localized("NekoPane Settings", "NekoPane 設定")
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func present(tab: PreferencesTab) {
        options.reload()
        options.tab = tab
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if tab == .account { options.refreshAccount() }
    }

    func checkLoginOnReturn() {
        if options.waitingForLogin { options.refreshAccount() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        checkLoginOnReturn()
    }

    func windowWillClose(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.options.app.scheduleShutdown() }
    }
}

@MainActor
private final class Options: ObservableObject {
    unowned let app: NekoDelegate
    @Published var tab = PreferencesTab.general
    @Published var mode = ChatMode.perApp
    @Published var currentModel = ""
    @Published var models: [String] = []
    @Published var petEnabled = true
    @Published var petWidth: CGFloat = 128
    @Published var petOnDesktop = false
    @Published var customPet = false
    @Published var petMessage = ""
    @Published var path = ""
    @Published var accountMessage = ""
    @Published var signedIn = false {
        didSet { app.loadedPanel?.accountChanged(signedIn: signedIn) }
    }
    @Published var busy = false
    @Published var waitingForLogin = false
    private var completion: Task<Void, Never>?
    private var loginIssue: String?
    private var refreshAfterOperation = false

    init(app: NekoDelegate) {
        self.app = app
        reload()
    }

    func reload() {
        mode = app.controller.mode
        currentModel = app.controller.model ?? ""
        petEnabled = app.pet.enabled
        petWidth = app.pet.width
        petOnDesktop = app.pet.onDesktop
        customPet = app.pet.custom
        path = app.executable?.path ?? ""
    }

    func setModel(_ model: String) {
        if currentModel != model { currentModel = model }
        app.controller.model = model.isEmpty ? nil : model
        app.defaults.set(app.controller.model, forKey: "model")
    }

    func updatePet() {
        app.pet.enabled = petEnabled
        app.pet.width = petWidth
        app.pet.onDesktop = petOnDesktop
        app.panelChanged()
    }

    func chooseSheet() {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.png]
        dialog.canChooseDirectories = false
        guard dialog.runModal() == .OK, let file = dialog.url else { return }
        importSheet(file)
    }

    func importSheet(_ url: URL?) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await app.pet.importSheet(url)
                reload()
                petMessage = ""
                app.panelChanged()
            } catch let failure as SpriteSheet.Failure {
                petMessage = failure.localizedDescription
            } catch {
                petMessage = localized("Couldn’t read or save the image. Check file permissions.",
                                       "画像を読み込めないか、保存できません。ファイルのアクセス権を確認してください。")
            }
        }
    }

    func chooseCLI() {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = false
        dialog.showsHiddenFiles = true
        dialog.prompt = localized("Use executable", "実行ファイルを選択")
        dialog.message = localized("Choose a trusted Codex CLI executable. NekoPane will run it as your user.",
                                   "信頼できる Codex CLI を選択してください。現在のユーザー権限で実行します。")
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        useCLI(url)
    }

    func useCLI(_ url: URL?) {
        run {
            try await self.app.selectCLI(url)
            self.endLogin()
            self.signedIn = false
            self.models = []
            self.reload()
            try await self.readAccount()
        }
    }

    private func endLogin(issue: String? = nil) {
        waitingForLogin = false
        completion?.cancel()
        completion = nil
        loginIssue = issue
        if let issue { accountMessage = issue }
    }

    func login(storage: CodexLoginStorage = .keyring) {
        guard !signedIn, !waitingForLogin else { return }
        run {
            self.endLogin()
            let login = try await self.app.beginLogin(storage: storage)
            guard self.app.diagnostics, login.url.absoluteString == "https://auth.openai.com/test" else {
                await self.app.cli.cancelLogin()
                self.accountMessage = localized("Couldn’t open the sign-in page. Check your default browser.",
                                                "ログイン画面を開けません。既定のブラウザを確認してください。")
                return
            }
            self.waitingForLogin = true
            self.accountMessage = localized("Finish signing in with your browser, then return here.",
                                            "ブラウザでログインを完了してから、この画面に戻ってください。")
            self.completion = Task { [weak self] in
                var events = login.completion.makeAsyncIterator()
                let success = await events.next()
                guard !Task.isCancelled, let self else { return }
                if success == true {
                    self.endLogin()
                    if self.busy { self.refreshAfterOperation = true }
                    else { self.refreshAccount() }
                } else if success == nil {
                    self.endLogin(issue: localized("Sign-in ended. Try again.",
                                                   "ログインの待ち受けが終了しました。もう一度お試しください。"))
                    self.app.scheduleShutdown()
                } else {
                    let issue = storage == .keyring
                        ? localized("Sign-in failed. If Keychain is unavailable, try Sign in for this session.",
                                    "ログインできませんでした。キーチェーンが使えない場合は「今回だけログイン」をお試しください。")
                        : localized("Sign-in failed. Check the browser message and your workspace’s access to Codex.",
                                    "ログインできませんでした。ブラウザの表示と組織の Codex 利用設定を確認してください。")
                    self.endLogin(issue: issue)
                    self.app.scheduleShutdown()
                }
            }
        }
    }

    func cancelLogin() {
        run {
            self.endLogin()
            await self.app.cli.cancelLogin()
            try await self.readAccount()
        }
    }

    func logout() {
        run {
            try await self.app.signOut()
            self.endLogin()
            self.signedIn = false
            self.models = []
            self.setModel("")
            self.accountMessage = localized("Signed out. Local history is still on this Mac.",
                                            "ログアウトしました。履歴はこの Mac に残ります。")
        }
    }

    func refreshAccount() {
        guard !path.isEmpty else {
            accountMessage = localized("Install the Codex CLI or choose its location.",
                                       "Codex CLI をインストールするか、場所を指定してください。")
            return
        }
        run { try await self.readAccount() }
    }

    private func readAccount() async throws {
        guard !path.isEmpty else { throw ChatFailure.unavailable }
        signedIn = try await app.cli.isSignedIn()
        if signedIn {
            endLogin()
            accountMessage = app.cli.storage == .ephemeral
                ? localized("Signed in for this session", "ChatGPT にログイン済み（今回のみ）")
                : localized("Signed in with ChatGPT", "ChatGPT にログイン済み")
            models = try await app.cli.models()
            if !models.contains(currentModel) { setModel("") }
        } else if !waitingForLogin {
            models = []
            accountMessage = loginIssue ?? localized("Sign in to use your ChatGPT plan.", "ChatGPT にログインしてください。")
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer {
                busy = false
                if refreshAfterOperation {
                    refreshAfterOperation = false
                    refreshAccount()
                }
                app.scheduleShutdown()
            }
            do { try await operation() }
            catch ChatFailure.busy {
                accountMessage = localized("Finish generating and start a new chat to end your temporary session first.",
                                           "生成を終了してください。一時チャットは新規会話を開始すると終了します。")
            } catch ChatFailure.protocolError {
                accountMessage = localized("Check your Codex version and whether your organization allows these sign-in settings.",
                                           "Codex のバージョンと、組織で許可されているログイン設定を確認してください。")
            } catch {
                accountMessage = localized("Couldn’t connect to Codex. Check the executable and try again.",
                                           "Codex に接続できません。実行ファイルを確認して再試行してください。")
            }
        }
    }
}

private struct KeyboardPane: NSViewRepresentable {
    let shortcuts: Shortcuts
    func makeNSView(context: Context) -> ShortcutSettingsView { ShortcutSettingsView(shortcuts: shortcuts) }
    func updateNSView(_ nsView: ShortcutSettingsView, context: Context) {}
}

private struct Preferences: View {
    @ObservedObject var options: Options

    var body: some View {
        TabView(selection: $options.tab) {
            general.tabItem { Label(localized("General", "一般"), systemImage: "gearshape") }.tag(PreferencesTab.general)
            account.tabItem { Label("ChatGPT", systemImage: "person.crop.circle") }.tag(PreferencesTab.account)
            KeyboardPane(shortcuts: options.app.controller.shortcuts)
                .tabItem { Label(localized("Shortcuts", "ショートカット"), systemImage: "keyboard") }
                .tag(PreferencesTab.shortcuts)
            pet.tabItem { Label(localized("Pet", "ペット"), systemImage: "cat") }.tag(PreferencesTab.pet)
        }
        .frame(width: 510, height: 510)
        .onChange(of: options.mode) { _, mode in options.app.controller.switchMode(mode) }
        .onChange(of: options.currentModel) { _, model in options.setModel(model) }
        .onChange(of: options.tab) { _, tab in
            if tab == .account { options.refreshAccount() }
        }
    }

    private var general: some View {
        Form {
            Section {
                Picker(localized("Conversation", "会話"), selection: $options.mode) {
                    ForEach(ChatMode.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
                }
                Text(localized("Per-app context uses the app identifier to find your last chat. NekoPane never sends the app identifier or reads your screen.",
                               "アプリの識別子で会話を切り替えます。識別子の送信や画面の読み取りは行いません。"))
                    .foregroundStyle(.secondary)
                Text(localized("Temporary chats stay in memory until you start a new chat, switch modes or quit. Provider retention policies still apply.",
                               "一時チャットは新規会話の開始、モードの切り替え、または終了までメモリに残ります。提供元の保持方針は別途適用されます。"))
                    .foregroundStyle(.secondary)
            }
            Section(localized("Selected text", "選択テキスト")) {
                Text(localized("NekoPane reads selected text only when you ask to attach it. Review or remove the attachment before sending.",
                               "添付を選んだときだけ、選択範囲を読み取ります。送信前に内容を確認、削除できます。"))
                Button(localized("Open Accessibility Settings", "アクセシビリティ設定を開く")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Button(localized("Show Local History Folder", "履歴の保存先を表示")) {
                NSWorkspace.shared.open(options.app.directory)
            }
        }.formStyle(.grouped)
    }

    private var account: some View {
        Form {
            Section(localized("ChatGPT account", "ChatGPT アカウント")) {
                HStack {
                    Text(options.accountMessage)
                    Spacer()
                    if options.busy {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(Text(localized("Working…", "処理中…")))
                    }
                }
                HStack {
                    if options.signedIn {
                        Button(localized("Sign out", "ログアウト"), action: options.logout)
                    } else if options.waitingForLogin {
                        Button(localized("Cancel sign-in", "ログインをキャンセル"), action: options.cancelLogin)
                    } else {
                        Button(localized("Sign in with ChatGPT", "ChatGPT でログイン")) { options.login() }
                            .disabled(options.path.isEmpty)
                        Button(localized("Sign in for this session", "今回だけログイン")) {
                            options.login(storage: .ephemeral)
                        }.disabled(options.path.isEmpty)
                    }
                    Button(localized("Refresh", "再確認"), action: options.refreshAccount)
                }
                if !options.models.isEmpty {
                    Picker(localized("Model", "モデル"), selection: $options.currentModel) {
                        Text(localized("Codex default", "Codex の既定値")).tag("")
                        ForEach(options.models, id: \.self) { Text($0).tag($0) }
                    }
                }
                Text(localized("The default saves your login in Keychain. A session login stays in memory and keeps Codex running until logout or quit. Your plan’s limits apply.",
                               "通常はキーチェーンに保存します。「今回だけ」はログアウトか終了まで Codex を起動したままにし、認証情報をメモリに保持します。プランの利用上限が適用されます。"))
                    .foregroundStyle(.secondary)
            }
            Section("Codex CLI") {
                Text(options.path.isEmpty ? localized("Not found", "未検出") : options.path)
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Button(localized("Choose…", "選択…"), action: options.chooseCLI)
                    Button(localized("Auto-detect", "自動検出")) { options.useCLI(nil) }
                    Link(localized("Installation guide", "導入手順"), destination: URL(string: "https://developers.openai.com/codex/cli")!)
                }
            }
        }.formStyle(.grouped).disabled(options.busy)
    }

    private var pet: some View {
        Form {
            Section {
                Toggle(localized("Show the pet", "ペットを表示"), isOn: $options.petEnabled)
                Toggle(localized("Keep a sleeping pet on the desktop", "非表示時も眠っている猫を表示"),
                       isOn: $options.petOnDesktop).disabled(!options.petEnabled)
                Picker(localized("Size", "サイズ"), selection: $options.petWidth) {
                    Text(localized("Small", "小")).tag(CGFloat(96))
                    Text(localized("Medium", "中")).tag(CGFloat(128))
                    Text(localized("Large", "大")).tag(CGFloat(160))
                }.pickerStyle(.segmented).disabled(!options.petEnabled)
            }
            Section(localized("Artwork", "画像")) {
                Text(options.customPet ? localized("Custom sprite sheet", "カスタム画像") : localized("Calico", "三毛猫"))
                HStack {
                    Button(localized("Import PNG…", "PNG を読み込む…"), action: options.chooseSheet)
                    Button(localized("Restore Calico", "三毛猫に戻す")) { options.importSheet(nil) }.disabled(!options.customPet)
                }.disabled(options.busy)
                if !options.petMessage.isEmpty { Text(options.petMessage).foregroundStyle(.secondary) }
                Link(localized("Sprite sheet format", "画像の形式"), destination: URL(string: "https://github.com/kobadaidesu/NekoPane/blob/main/docs/Pets.md")!)
            }
        }
        .formStyle(.grouped)
        .disabled(options.busy)
        .onChange(of: options.petEnabled) { options.updatePet() }
        .onChange(of: options.petOnDesktop) { options.updatePet() }
        .onChange(of: options.petWidth) { options.updatePet() }
    }
}

extension SettingsWindow {
    func verifyBrowserCallback(_ fixture: URL) async throws {
        let app = options.app
        struct Failed: Error { let message: String }
        func wait(_ note: String, _ check: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !check() {
                guard ContinuousClock.now < deadline else { throw Failed(message: note) }
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        func mode(_ value: String) throws {
            try Data(value.utf8).write(to: app.directory.appendingPathComponent("mode"))
        }
        guard app.diagnostics, let window, app.executable == nil else { throw Failed(message:"Isolation") }
        try mode("persist-failed")
        options.useCLI(fixture)
        try await wait("Read account") { !options.busy && app.executable == fixture && !options.path.isEmpty }
        guard !options.signedIn else { throw Failed(message: "Initial signed-out state") }
        let persistent = app.cli!
        options.login()
        try await wait("Keychain failure") {
            !options.busy && !options.waitingForLogin && options.accountMessage.contains("今回だけログイン")
        }
        guard !options.signedIn, persistent.storage == .keyring else { throw Failed(message:"Expected failed login") }
        options.refreshAccount()
        try await wait("Recheck failure") { !options.busy }
        guard options.accountMessage.contains("今回だけログイン") else { throw Failed(message: "Failure disappeared") }
        print("PASS Keychain login failure ended the wait and offered session login")
        try mode("session")
        options.login(storage: .ephemeral)
        try await wait("Session login") { options.signedIn && !options.busy && !options.waitingForLogin }
        let session = app.cli!
        guard session.storage == .ephemeral, session !== persistent, await !persistent.isRunning,
              options.accountMessage.contains("今回のみ"), !options.models.isEmpty,
              (app.controller.provider as? CodexClient) === session else { throw Failed(message:"Session routing") }
        print("PASS Settings replaced the provider, ended the previous process and confirmed session sign-in")
        window.close()
        try await Task.sleep(for: .seconds(33))
        guard !window.isVisible, !app.controller.visible, await session.isRunning, try await session.isSignedIn()
            else { throw Failed(message:"Signed-in child did not survive the idle deadline") }
        print("PASS Signed-in child survived 33 seconds with settings and panel hidden")
        app.preferences(tab:.account)
        try await wait("Reopen") { options.signedIn && !options.busy }
        options.logout()
        try await wait("Logout") { !options.signedIn && !options.busy && options.models.isEmpty }
        guard await !session.isRunning else { throw Failed(message: "Child running after logout") }
        print("PASS Sign-out stopped the child")
        for scenario in ["pending", "callback-on-cancel"] {
            try mode(scenario)
            options.login(storage: .ephemeral)
            try await wait("Browser in progress") { !options.busy && options.waitingForLogin }
            options.cancelLogin()
            try await wait("Canceled") { !options.busy && !options.waitingForLogin }
            let expected = scenario == "callback-on-cancel"
            guard options.signedIn == expected, try await session.isSignedIn() == expected
                else { throw Failed(message: "UI disagreed with server on cancellation") }
            if expected {
                options.logout()
                try await wait("Logout after callback race") { !options.signedIn && !options.busy }
                print("PASS A simultaneous sign-in won the race with cancellation and the UI showed the session")
            } else {
                await session.shutdown()
                print("PASS Cancel stopped browser sign-in and returned to signed-out choices")
            }
        }
    }
}
