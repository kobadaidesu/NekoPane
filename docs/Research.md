# What we learned from other clients

We reviewed five projects on 2026-12-17. Each source link points to the revision we inspected. These notes explain design choices and the checks to repeat when upgrading.

## Preserve typing focus

[PopChat's NSPanel][panel] can become key without activating the app. It reserves a drag strip so that dragging over an answer selects text. Its [controller][host] disables automatic SwiftUI host sizing and prewarms the panel. That trades some startup work for less layout work when typing. Use [registered shortcuts][hotkey] for global actions so ordinary invocation needs no Accessibility permission. Ask for that permission only when the user requests selected text.

The [composer][ime] checks marked text in two places. It lets the input method handle Return and avoids replacing the editor string while the user composes. Test both cases by streaming an answer while composing the next Japanese question. A key handler alone misses the second failure.

PopChat [starts ephemeral threads and injects prior messages][ephemeral]. This simplifies recovery after a crash. Replaying the transcript costs more as the conversation grows. Keep the open panel independent of the active turn. Escape can then hide it while a reply continues.

## Replies can arrive out of order

[CodexSessionBar's Swift actor][rpc] pairs a request ID with a continuation and timeout. It [declines command and file requests][deny] and [fails pending calls on disconnect][disconnect]. Its [window model][delta] filters deltas by thread, then appends to one draft. A second turn on that thread makes thread identity alone ambiguous. Match each event to its thread, turn, and message. Drop late events after reconnect. Let the user decide whether to resend the prompt.

## Keep the whole answer visible

Codex Pet Sidecar [maps state to animation sequences][animation] independently of [the frame scheduler][scheduler]. A short reaction returns to slow idle. Reduced motion selects a still frame. Its [speech bubble opens a transcript drawer][bubble] for overflow. In NekoPane the full answer belongs in the panel, even with the pet disabled. Stop the pet's animations when the pet is hidden.

CodePet separates [pet discovery][pets] from [sprite geometry][geometry]. It handles two sheet heights and skips empty cells. For user imports, validate dimensions and file size before decoding. Prefer a file the user selects over scanning another app's directories. CodePet also [probes each provider separately][providers] and [reuses pending usage requests][usage]. Its periodic refresh suits a quota monitor. A hidden chat panel can wait for a user action or a server event.

## Codex transport and access

We checked the [App Server guide][app-server] against Codex CLI `0.172.0-alpha.2` and its [request definitions][methods] and [notifications][events]. Recheck the installed CLI with `codex app-server generate-json-schema --out <directory>` before upgrading. Add `--experimental` to inspect opt-in fields.

- [Standard I/O][stdio] uses newline-delimited JSON with bounded channels. Swift's `Process` lets the app manage the child and both pipes together. Drain stderr separately. The [Unix socket][socket] supports reconnection but adds a WebSocket upgrade, framing, socket permissions, and daemon ownership.
- A read-only sandbox still permits reads. The [deserializer][policy] rejects the older `readOnly.access` restriction shown in the guide. In this version, the experimental [empty environment list][environment] disables turn environment access. Deny approval requests independently.
- Launch in a private working directory with a dedicated `CODEX_HOME`. The [config merger][merge] combines tables recursively. We configured a test MCP server to create a marker file. With `-c mcp_servers={}`, `config/read` still listed it and starting a thread created the file. A separate home prevented both. Check effective settings before starting any chat thread.
- Codex [sets tool choice to auto][choice]. [Model metadata][tool-mode] can override feature flags. In a loopback test with a synthetic Responses server, the bundled `gpt-6.2-sol` profile advertised tools in `input` even though the top-level tool list was absent. A [static catalog][catalog] in direct mode removed both forms when we disabled the shell, patching, and optional tools. Recheck both on upgrades. With this catalog, `model/list` returns local entries. Only a completed inference can confirm access to a model.

## Two distinct sign-in paths

With managed ChatGPT sign-in, Codex owns the browser flow, credentials, and refresh. Use `account/read` for account state, without reading token files. Set the same home and [credential store][store] for login and subsequent requests. The [Keychain key][key] depends on the home path. Offer a clear sign-in action if that home has no session. Never switch to metered API access without consent.

[Sign in with ChatGPT for open-source apps][siwc] is a separate option for eligible Responses API calls. It grants no access to ChatGPT conversations or memory. Its preview covers open-source, locally hosted use. OpenAI directs paid or remotely hosted apps to its interest form. Direct integration requires a stable opaque host ID and [dynamic client registration][signin]. The app must handle consent, PKCE, identity and scope checks, rotating credentials, and [usage controls][ux]. With its [App Server provider][provider], the app owns token renewal and restarts the child before resuming. Check [preview limits][limits] before adopting it.

## Redistribution

Keep the CLI as a user-installed dependency. Ship only original or explicitly licensed pet art. The four client repositories carry MIT licenses. Preserve applicable copyright and license notices if reusing substantial code. Check [Sidecar's asset notices][notices] and [CodePet's third-party notices][third-party] separately. Redistributing Codex would require compliance with the [Apache 2.0 license][apache], including applicable [NOTICE][notice] attributions and notices of changes. Section 6 limits trademark use to describing the origin of the work and reproducing the notices.

[panel]: https://github.com/lec77/PopChat/blob/3930979724e124fb1059f4a34d541eb5bfbf9f12/Sources/PopChat/FloatingPanel.swift#L4-L48
[host]: https://github.com/lec77/PopChat/blob/3930979724e124fb1059f4a34d541eb5bfbf9f12/Sources/PopChat/PanelController.swift#L88-L164
[hotkey]: https://github.com/lec77/PopChat/blob/3930979724e124fb1059f4a34d541eb5bfbf9f12/Sources/PopChat/Shortcuts.swift#L3-L7
[ime]: https://github.com/lec77/PopChat/blob/3930979724e124fb1059f4a34d541eb5bfbf9f12/Sources/PopChat/ComposerView.swift#L172-L295
[ephemeral]: https://github.com/lec77/PopChat/blob/3930979724e124fb1059f4a34d541eb5bfbf9f12/Sources/PopChat/Chat/CodexAppServerClient.swift#L425-L466
[rpc]: https://github.com/lkuczborski/CodexSessionBar/blob/0de3cae6ddd98983be265e157c2b28604814c105/Sources/CodexSessionBar/CodexAppServerClient.swift#L486-L526
[deny]: https://github.com/lkuczborski/CodexSessionBar/blob/0de3cae6ddd98983be265e157c2b28604814c105/Sources/CodexSessionBar/CodexAppServerClient.swift#L630-L655
[disconnect]: https://github.com/lkuczborski/CodexSessionBar/blob/0de3cae6ddd98983be265e157c2b28604814c105/Sources/CodexSessionBar/CodexAppServerClient.swift#L722-L754
[delta]: https://github.com/lkuczborski/CodexSessionBar/blob/0de3cae6ddd98983be265e157c2b28604814c105/Sources/CodexSessionBar/ChatWindowModel.swift#L198-L226
[animation]: https://github.com/treygoff24/codex-pet-sidecar/blob/748dbd796f10e775dc193c5621384bfd089a8166/src/domain/petAnimation.ts#L85-L113
[scheduler]: https://github.com/treygoff24/codex-pet-sidecar/blob/748dbd796f10e775dc193c5621384bfd089a8166/src/hooks/usePetAnimation.ts#L33-L74
[bubble]: https://github.com/treygoff24/codex-pet-sidecar/blob/748dbd796f10e775dc193c5621384bfd089a8166/src/ui/PetWindow.tsx#L176-L216
[notices]: https://github.com/treygoff24/codex-pet-sidecar/blob/748dbd796f10e775dc193c5621384bfd089a8166/NOTICE
[pets]: https://github.com/nokryong/CodePet/blob/4598271b092a49b76fc296cda6f515e91181539f/src/pet-assets.js#L5-L27
[geometry]: https://github.com/nokryong/CodePet/blob/4598271b092a49b76fc296cda6f515e91181539f/src/sprite-layout.js#L6-L109
[providers]: https://github.com/nokryong/CodePet/blob/4598271b092a49b76fc296cda6f515e91181539f/src/providers/provider-capabilities.js#L369-L388
[usage]: https://github.com/nokryong/CodePet/blob/4598271b092a49b76fc296cda6f515e91181539f/src/usage-monitor.js#L58-L123
[third-party]: https://github.com/nokryong/CodePet/blob/4598271b092a49b76fc296cda6f515e91181539f/THIRD_PARTY_NOTICES.md
[methods]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server-protocol/src/protocol/common.rs#L1136-L1158
[events]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server-protocol/src/protocol/common.rs#L2111-L2129
[stdio]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server-transport/src/transport/stdio.rs#L28-L117
[socket]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server-transport/src/transport/unix_socket.rs#L184-L244
[policy]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server-protocol/src/protocol/v2/permissions.rs#L609-L626
[environment]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server-protocol/src/protocol/v2/turn.rs#L231-L238
[merge]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/config/src/merge.rs#L106-L160
[choice]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/core/src/client.rs#L1376-L1386
[tool-mode]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/core/src/tools/mod.rs#L69-L80
[catalog]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/model-provider/src/provider.rs#L725-L746
[store]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/config/src/types.rs#L139-L149
[key]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/login/src/auth/storage.rs#L307-L321
[apache]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/LICENSE#L89-L144
[notice]: https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/NOTICE
[app-server]: https://learn.chatgpt.com/docs/app-server
[siwc]: https://developers.openai.com/siwc/token-sharing-open-source
[signin]: https://developers.openai.com/siwc/token-sharing-open-source/sign-in
[ux]: https://developers.openai.com/siwc/ui-ux-guidelines
[provider]: https://developers.openai.com/siwc/token-sharing-open-source/codex-app-server
[limits]: https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations
