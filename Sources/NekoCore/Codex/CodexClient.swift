import Foundation

public struct BrowserLogin: Sendable {
    public let url: URL
    public let completion: AsyncStream<Bool>
}

public actor CodexClient: AnswerProvider {
    private let executable: URL?
    private let profile: CodexProfile
    private let rpcTimeout: Duration
    private let turnTimeout: Duration
    private let loginTimeout: Duration
    private var connection: StdioTransport?
    private var startup: Task<StdioTransport, Error>?
    private var retiring: Task<Void, Never>?
    private var lines = JSONLines()
    private var nextID = 0
    private var pending = [Int: Call]()
    private var catalog = [String]()
    private var changingAccount = false
    private var login: (id: String, result: AsyncStream<Bool>.Continuation, timer: Task<Void, Never>)?
    private var hasSessionLogin = false
    private var subscriptions = [String: Bool]()
    private var requests = [UUID: LiveTurn]()
    private var threads = [String: LiveTurn]()

    public init(executable: URL?, home: URL, storage: CodexLoginStorage = .keyring) {
        self.init(executable: executable, home: home, storage: storage,
                  rpcTimeout: .seconds(30), turnTimeout: .seconds(180))
    }

    init(executable: URL?, home: URL, storage: CodexLoginStorage = .keyring,
         rpcTimeout: Duration, turnTimeout: Duration, loginTimeout: Duration = .seconds(660)) {
        self.executable = executable
        self.profile = CodexProfile(home: home, storage: storage)
        self.rpcTimeout = rpcTimeout
        self.turnTimeout = turnTimeout
        self.loginTimeout = loginTimeout
    }

    deinit {
        login?.timer.cancel()
        login?.result.finish()
        connection?.close()
    }

    public nonisolated var storage: CodexLoginStorage { profile.storage }
    public var isRunning: Bool { connection != nil }

    public func shutdownIfIdle() async {
        guard login == nil, !hasSessionLogin, requests.isEmpty, !changingAccount else { return }
        await shutdown()
    }

    public func shutdown() async {
        if let server = connection { disconnect(server, reason: .cancelled) }
        await retiring?.value
    }

    public func isSignedIn() async throws -> Bool {
        try await signedIn(on: ready())
    }

    public func startLogin() async throws -> BrowserLogin {
        guard requests.isEmpty, !changingAccount, login == nil else { throw ChatFailure.busy }
        changingAccount = true
        defer { changingAccount = false }
        let server = try await ready()
        let (events, continuation) = AsyncStream<Bool>.makeStream()
        let result = try await call("account/login/start", ["type": "chatgpt"], on: server,
                                    loginResult: continuation)
        guard result["type"] as? String == "chatgpt",
              let id = result["loginId"] as? String, !id.isEmpty,
              let value = result["authUrl"] as? String,
              let url = URL(string: value), url.scheme == "https",
              let host = url.host?.lowercased(), ["auth.openai.com", "chatgpt.com"].contains(host),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443
        else {
            disconnect(server, reason: .protocolError)
            throw ChatFailure.protocolError
        }
        catalog.removeAll()
        return BrowserLogin(url: url, completion: events)
    }

    public func cancelLogin() async {
        guard !Task.isCancelled, let login, let server = connection else { return }
        _ = try? await call("account/login/cancel", ["loginId": login.id], on: server)
        guard connection === server, self.login?.id == login.id else { return }
        if (try? await signedIn(on: server)) == true { return }
        if connection === server, self.login?.id == login.id {
            disconnect(server, reason: .cancelled)
        }
    }

    public func logout() async throws {
        guard requests.isEmpty, !changingAccount else { throw ChatFailure.busy }
        changingAccount = true
        defer { changingAccount = false }
        let server = try await ready()
        _ = try await call("account/logout", on: server)
        await shutdown()
    }

    public func models() async throws -> [String] {
        try await modelIDs(on: ready())
    }

    public func send(_ request: ChatRequest, emit: @escaping @Sendable (ChatEvent) async -> Void) async throws {
        guard !Task.isCancelled else { throw ChatFailure.cancelled }
        guard requests[request.id] == nil, !changingAccount, requests.count < 16 else { throw ChatFailure.busy }
        let live = LiveTurn(request)
        if let id = request.threadID {
            guard threads[id] == nil else { throw ChatFailure.busy }
            threads[id] = live
        }
        requests[request.id] = live
        defer {
            requests[request.id] = nil
            live.watchdog?.cancel()
            if let thread = live.threadID, threads[thread] === live {
                threads[thread] = nil
                if live.releaseWhenDone { Task { await self.forget(threadID: thread) } }
            }
        }
        try await withTaskCancellationHandler {
            try await run(request, emit: emit)
        } onCancel: {
            Task { await self.interrupt(request.id) }
        }
    }

    public func interrupt(_ id: UUID) async {
        guard let live = requests[id], live.terminal == nil, !live.cancelled else { return }
        live.cancelled = true
        if case .preparing = live.phase { return }
        guard let server = connection else { return }
        watch(live, on: server, timeout: .seconds(10))
        interruptIfReady(live, on: server)
    }

    public func forget(threadID: String) async {
        if let live = threads[threadID] {
            // A saved chat can reopen before its previous eviction reaches us.
            guard subscriptions[threadID] == true else { return }
            live.releaseWhenDone = true
            await interrupt(live.id)
            return
        }
        guard let server = connection, subscriptions.removeValue(forKey: threadID) != nil else { return }
        _ = try? await call("thread/unsubscribe", ["threadId": threadID], on: server)
    }
}

private extension CodexClient {
    func finishLogin(_ success: Bool? = nil) {
        guard let login else { return }
        self.login = nil
        login.timer.cancel()
        if let success {
            hasSessionLogin = storage == .ephemeral && success
            login.result.yield(success)
        }
        login.result.finish()
    }

    func signedIn(on server: StdioTransport) async throws -> Bool {
        let hadSession = hasSessionLogin
        let reply = try await call("account/read", ["refreshToken": false], on: server)
        guard connection === server else { throw ChatFailure.processExited }
        let signedIn = (reply["account"] as? RPCObject)?["type"] as? String == "chatgpt"
        if signedIn { finishLogin(true) }
        if signedIn || hadSession { hasSessionLogin = storage == .ephemeral && signedIn }
        return signedIn
    }

    func modelIDs(on server: StdioTransport) async throws -> [String] {
        if !catalog.isEmpty { return catalog }
        var ids = [String]()
        var params: RPCObject = ["limit": 100]
        var cursors = Set<String>()
        while true {
            let page = try await call("model/list", params, on: server)
            guard let models = page["data"] as? [RPCObject] else { throw ChatFailure.protocolError }
            for model in models where model["hidden"] as? Bool != true {
                guard let name = model["model"] as? String, !name.isEmpty, !ids.contains(name) else { continue }
                if let modes = model["inputModalities"] as? [String], !modes.contains("text") { continue }
                if model["isDefault"] as? Bool == true { ids.insert(name, at: 0) } else { ids.append(name) }
            }
            guard let next = page["nextCursor"] as? String else { break }
            guard cursors.count < 32, cursors.insert(next).inserted else { throw ChatFailure.protocolError }
            params["cursor"] = next
        }
        guard connection === server else { throw ChatFailure.processExited }
        guard !ids.isEmpty else { throw ChatFailure.unavailable }
        try profile.writeCatalog(models: ids)
        catalog = ids
        return ids
    }

    func run(_ request: ChatRequest, emit: @Sendable (ChatEvent) async -> Void) async throws {
        guard let live = requests[request.id] else { throw ChatFailure.cancelled }
        let server = try await ready()
        try live.checkActive()
        guard try await signedIn(on: server) else { throw ChatFailure.authentication }
        try live.checkActive()
        let choices = try await modelIDs(on: server)
        guard let model = request.model ?? choices.first, choices.contains(model) else { throw ChatFailure.unavailable }
        try live.checkActive()
        try profile.verifyInstructions()
        let thread = try await openThread(request, model: model, on: server)
        if let other = threads[thread], other !== live { throw ChatFailure.busy }
        threads[thread] = live
        live.threadID = thread
        if request.threadID == nil, live.cancelled || Task.isCancelled {
            live.releaseWhenDone = true
        }
        try live.checkActive()
        await emit(.thread(thread))
        try live.checkActive()

        try profile.verifyInstructions()
        live.phase = .starting
        _ = try await call("turn/start", [
            "threadId": thread, "model": model, "clientUserMessageId": request.id.uuidString,
            "input": [["type": "text", "text": request.text]], "environments": [],
            "approvalPolicy": "never", "sandboxPolicy": ["type": "readOnly", "networkAccess": false]
        ], on: server, starting: live)

        if live.terminal == nil, !live.cancelled { watch(live, on: server, timeout: turnTimeout) }
        while true {
            if let event = live.output.take() {
                await emit(event)
            } else if let terminal = live.terminal {
                return try terminal.get()
            } else {
                await withCheckedContinuation { live.waiter = $0 }
            }
        }
    }

    func openThread(_ request: ChatRequest, model: String, on server: StdioTransport) async throws -> String {
        var params: RPCObject = [
            "cwd": profile.workspace.path, "approvalPolicy": "never", "sandbox": "read-only",
            "model": model, "config": ["model_catalog_json": profile.catalog.path]
        ]
        let result: RPCObject
        if let id = request.threadID {
            if let temporary = subscriptions[id] {
                guard temporary == request.temporary else { throw ChatFailure.resumeFailed }
                return id
            }
            guard !request.temporary else { throw ChatFailure.resumeFailed }
            params["threadId"] = id
            params["excludeTurns"] = true
            do {
                result = try await call("thread/resume", params, on: server)
            } catch ChatFailure.unknown {
                throw ChatFailure.resumeFailed
            }
        } else {
            params["ephemeral"] = request.temporary
            params["environments"] = []
            result = try await call("thread/start", params, on: server)
        }
        guard connection === server else { throw ChatFailure.processExited }
        guard let thread = result["thread"] as? RPCObject,
              let id = thread["id"] as? String, !id.isEmpty,
              thread["ephemeral"] as? Bool == request.temporary,
              request.threadID == nil || request.threadID == id,
              request.threadID != nil || (thread["environments"] as? [Any])?.isEmpty == true,
              result["approvalPolicy"] as? String == "never",
              let sandbox = result["sandbox"] as? RPCObject, sandbox["type"] as? String == "readOnly",
              sandbox["networkAccess"] as? Bool == false
        else { throw ChatFailure.protocolError }
        subscriptions[id] = request.temporary
        return id
    }
}

private extension CodexClient {
    struct Call {
        let reply: CheckedContinuation<RPCObject, Error>
        let timeout: Task<Void, Never>
        let starting: LiveTurn?
        let loginResult: AsyncStream<Bool>.Continuation?
    }

    func ready() async throws -> StdioTransport {
        await retiring?.value
        if let startup { return try await startup.value }
        if let connection { return connection }
        guard let executable else { throw ChatFailure.unavailable }
        let server = try StdioTransport(executable: executable, profile: profile)
        connection = server
        Task.detached { [weak self] in
            do {
                while true {
                    let bytes = try await server.readBatch()
                    guard let self else { return }
                    try await self.receive(bytes, on: server)
                }
            } catch {
                await self?.disconnect(server, reason: error as? ChatFailure ?? .protocolError)
            }
        }
        let setup = Task {
            _ = try await call("initialize", [
                "clientInfo": ["name": "nekopane", "title": "NekoPane", "version": "0.1"],
                "capabilities": ["experimentalApi": true]
            ], on: server)
            try write(encode(["method": "initialized"]), on: server)
            let config = try await call("config/read", ["includeLayers": false], on: server)
            try profile.validate(config["config"] as? RPCObject ?? [:])
            return server
        }
        startup = setup
        do {
            let connected = try await setup.value
            guard connection === server else { throw ChatFailure.processExited }
            startup = nil
            return connected
        } catch {
            disconnect(server, reason: error as? ChatFailure ?? .protocolError)
            throw error
        }
    }

    func disconnect(_ server: StdioTransport, reason: ChatFailure) {
        guard connection === server else { return }
        connection = nil
        finishLogin()
        hasSessionLogin = false
        startup = nil
        lines = JSONLines()
        subscriptions.removeAll()
        catalog.removeAll()
        server.close()
        retiring = Task { await server.waitForExit() }
        for call in pending.values {
            call.timeout.cancel()
            call.reply.resume(throwing: reason)
        }
        pending.removeAll()
        for live in requests.values { live.finish(.failure(live.cancelled ? .cancelled : reason)) }
    }

    func call(_ method: String, _ params: RPCObject? = nil, on server: StdioTransport,
              starting: LiveTurn? = nil, loginResult: AsyncStream<Bool>.Continuation? = nil) async throws -> RPCObject {
        guard connection === server else { throw ChatFailure.processExited }
        guard pending.count < 64 else { throw ChatFailure.busy }
        nextID += 1
        let id = nextID
        var packet: RPCObject = ["method": method, "id": id]
        packet["params"] = params
        let bytes = try encode(packet)
        return try await withCheckedThrowingContinuation { reply in
            do {
                try write(bytes, on: server)
            } catch {
                reply.resume(throwing: error)
                return
            }
            let timeout = Task { [rpcTimeout] in
                do { try await Task.sleep(for: rpcTimeout) } catch { return }
                if pending[id] != nil { disconnect(server, reason: .timeout) }
            }
            pending[id] = Call(reply: reply, timeout: timeout, starting: starting, loginResult: loginResult)
        }
    }

    func encode(_ packet: RPCObject) throws -> Data {
        guard var bytes = try? JSONSerialization.data(withJSONObject: packet) else {
            throw ChatFailure.protocolError
        }
        bytes.append(10)
        return bytes
    }

    func write(_ bytes: Data, on server: StdioTransport) throws {
        guard connection === server else { throw ChatFailure.processExited }
        server.write(bytes) { [weak self] in
            Task { await self?.disconnect(server, reason: .processExited) }
        }
    }

    func receive(_ batch: Data, on server: StdioTransport) throws {
        guard connection === server else { return }
        try lines.consume(batch) { packet in
            if let method = packet["method"] as? String {
                if let id = packet["id"] {
                    let error: RPCObject = ["code": -32601, "message": "Unsupported server request"]
                    try write(encode(["id": id, "error": error]), on: server)
                    return
                }
                if method == "account/updated" || method == "account/login/completed" {
                    catalog.removeAll()
                    if method == "account/login/completed", let login,
                       let params = packet["params"] as? RPCObject,
                       params["loginId"] as? String == login.id, let success = params["success"] as? Bool {
                        finishLogin(success)
                    }
                    return
                }
                guard let params = packet["params"] as? RPCObject, let id = params["threadId"] as? String else {
                    return
                }
                if method == "thread/closed" {
                    if subscriptions.removeValue(forKey: id) != nil {
                        threads[id]?.finish(.failure(.resumeFailed))
                    }
                    return
                }
                guard let live = threads[id] else { return }
                try live.receive(method, params: params)
                interruptIfReady(live, on: server)
                return
            }
            guard let id = packet["id"] as? Int, let call = pending.removeValue(forKey: id) else { return }
            call.timeout.cancel()
            if let error = packet["error"] as? RPCObject {
                call.reply.resume(throwing: ChatFailure(server: error))
                return
            }
            guard let result = packet["result"] as? RPCObject else {
                call.reply.resume(throwing: ChatFailure.protocolError)
                return
            }
            // Completion can share this read with the start reply, before the caller resumes.
            if let continuation = call.loginResult, let id = result["loginId"] as? String, !id.isEmpty {
                // Let Codex's ten-minute browser deadline fire first. Never abandon a live callback.
                let timer = Task { [weak self, loginTimeout] in
                    do { try await Task.sleep(for: loginTimeout) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    await self.cancelLogin()
                }
                login = (id, continuation, timer)
            }
            if let live = call.starting {
                guard let turn = result["turn"] as? RPCObject, let turnID = turn["id"] as? String, !turnID.isEmpty else {
                    call.reply.resume(throwing: ChatFailure.protocolError)
                    throw ChatFailure.protocolError
                }
                do {
                    try live.acknowledge(turnID)
                } catch {
                    call.reply.resume(throwing: error)
                    throw error
                }
                interruptIfReady(live, on: server)
            }
            call.reply.resume(returning: result)
        }
    }

    func interruptIfReady(_ live: LiveTurn, on server: StdioTransport) {
        guard live.cancelled, case .active(let turn) = live.phase, let thread = live.threadID else { return }
        live.phase = .interrupting(turn)
        Task {
            do {
                _ = try await call("turn/interrupt", ["threadId": thread, "turnId": turn], on: server)
            } catch {
                if live.terminal == nil { disconnect(server, reason: .processExited) }
            }
        }
    }

    func watch(_ live: LiveTurn, on server: StdioTransport, timeout: Duration) {
        live.watchdog?.cancel()
        live.lastActivity = .now
        live.watchdog = Task {
            while !Task.isCancelled, live.terminal == nil {
                let deadline = live.lastActivity.advanced(by: timeout)
                if deadline <= .now {
                    disconnect(server, reason: .timeout)
                    return
                }
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            }
        }
    }
}
