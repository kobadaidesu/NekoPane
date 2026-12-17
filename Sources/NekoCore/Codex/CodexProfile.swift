import Foundation

public enum CodexLoginStorage: String, Sendable {
    case keyring, ephemeral
}

struct CodexProfile: Sendable {
    let home: URL
    let storage: CodexLoginStorage

    init(home: URL, storage: CodexLoginStorage = .keyring) {
        self.home = home
        self.storage = storage
    }

    var workspace: URL { home.appendingPathComponent("empty", isDirectory: true) }
    var catalog: URL { home.appendingPathComponent("chat-models.json") }

    private static let disabled = [
        "apps", "browser_use", "computer_use", "goals", "hooks", "image_generation",
        "memories", "plugins", "remote_control", "remote_plugin", "shell_snapshot",
        "shell_tool", "tool_suggest", "unified_exec", "view_image"
    ]

    var arguments: [String] {
        let overrides = [
            "cli_auth_credentials_store=\"\(storage.rawValue)\"", "model_provider=\"openai\"",
            "approval_policy=\"never\"", "sandbox_mode=\"read-only\"", "web_search=\"disabled\"",
            "history.persistence=\"none\"", "thread_unload_delay_secs=2", "check_for_update_on_startup=false", "project_doc_max_bytes=0",
            "include_environment_context=false", "include_permissions_instructions=false",
            "include_apps_instructions=false", "include_collaboration_mode_instructions=false",
            "allow_login_shell=false", "agents.enabled=false", "analytics.enabled=false",
            "feedback.enabled=false", "features.skip_host_skill_discovery=true",
            "tools.experimental_request_user_input.enabled=false", "tools.update_plan.enabled=false",
            "skills.bundled.enabled=false", "skills.include_instructions=false"
        ] + Self.disabled.map { "features.\($0)=false" }
        return ["app-server", "--stdio", "--strict-config"] + overrides.flatMap { ["-c", $0] }
    }

    func prepare() throws {
        let fm = FileManager.default
        let user = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let destination = home.resolvingSymlinksInPath()
        guard home.isFileURL, destination.path != "/", destination.path != user.path,
              destination.path != user.appendingPathComponent(".codex").path else {
            throw ChatFailure.unavailable
        }
        do {
            for folder in [home, workspace] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let attributes = try fm.attributesOfItem(atPath: folder.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory,
                      let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0 else {
                    throw ChatFailure.unavailable
                }
            }
        } catch {
            throw ChatFailure.unavailable
        }
        try verifyInstructions()
    }

    func verifyInstructions() throws {
        for directory in [home, workspace] {
            for name in ["AGENTS.md", "AGENTS.override.md"] {
                if FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
                    throw ChatFailure.protocolError
                }
            }
        }
    }

    func environment(for executable: URL) -> [String: String] {
        let path = executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        // Keychain resolves the login keychain under HOME. Codex scopes its own items by CODEX_HOME.
        return ["CODEX_HOME": home.path, "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                "PATH": path, "LANG": "en_US.UTF-8"]
    }

    func validate(_ config: RPCObject) throws {
        let disallowed = ["notify", "hooks", "openai_base_url", "experimental_thread_store_endpoint",
                          "instructions", "developer_instructions", "model_instructions_file"]
        guard config["model_provider"] as? String == "openai",
              config["cli_auth_credentials_store"] as? String == storage.rawValue,
              config["approval_policy"] as? String == "never",
              config["sandbox_mode"] as? String == "read-only",
              config["web_search"] as? String == "disabled",
              config["include_environment_context"] as? Bool == false,
              (config["mcp_servers"] as? RPCObject)?.isEmpty == true,
              config["chatgpt_base_url"] as? String == "https://chatgpt.com/backend-api/",
              disallowed.allSatisfy({ config[$0] == nil || config[$0] is NSNull }),
              let flags = config["features"] as? RPCObject,
              Self.disabled.allSatisfy({ flags[$0] as? Bool == false })
        else { throw ChatFailure.protocolError }
    }

    func writeCatalog(models: [String]) throws {
        // The server's built-in model metadata can enable tools even when feature flags are off.
        let entries = models.map { model -> RPCObject in
            [
                "slug": model, "display_name": model, "priority": 1, "visibility": "list",
                "supported_in_api": true, "supported_reasoning_levels": [], "support_verbosity": false,
                "input_modalities": ["text"], "truncation_policy": ["mode": "tokens", "limit": 10_000],
                "base_instructions": "Answer the user's question directly. Use Markdown when helpful. Do not use tools.",
                "experimental_supported_tools": [], "shell_type": "disabled", "tool_mode": "direct",
                "node_repl_disabled": true, "use_responses_lite": false
            ]
        }
        do {
            try JSONSerialization.data(withJSONObject: ["models": entries]).write(to: catalog, options: .atomic)
        } catch {
            throw ChatFailure.unavailable
        }
    }
}
