# Security

## Report a problem privately

Keep vulnerability details out of public issues, pull requests, and build logs. If this repository shows **Security > Report a vulnerability**, use that form. Otherwise, open a public issue asking the maintainers for a confidential contact channel. Include no details until a private channel is available.

In private, include the NekoPane version or commit, macOS version, Codex CLI version, expected behavior, observed impact, and steps using synthetic data. Remove account details, credentials, login links, local paths, and conversation content. Avoid sending the app's data folder or a full process log.

## Before you run NekoPane

- Build from a trusted checkout. Development builds use an ad hoc signature. See the [release guide](docs/Release.md) for signing, notarization, and integrity checks.
- Install the [official Codex CLI](https://developers.openai.com/codex/cli). Keep its installation and executable search path under trusted control. NekoPane can launch the CLI as your macOS user when you open **Settings > ChatGPT**. Check the displayed path before signing in.
- Keep NekoPane's Codex profile free of custom configuration.
- Use a trusted [Claude Code](https://code.claude.com/docs/en/setup) executable. It runs with your account's permissions. NekoPane requests safe mode, an empty tool list, strict MCP configuration and no CLI session persistence. Managed policies may still apply.
- Check that your own Ollama server listens on port 11434 and that you selected a local model. Any service listening there can receive the full prompt.
- Grant Accessibility access only if you use selection capture. Revoke it in **System Settings > Privacy & Security > Accessibility**.
- Treat selected material, generated code, and links as untrusted. Review code before running it. Following a web link can send information to its destination.

## Limits of the safeguards

NekoPane requests text-only turns, disables shell and search tools, and rejects server requests for approval. The read-only policy applies to Codex tools. The CLI itself can access files and communicates with OpenAI.

NekoPane restricts access to its data folder through file permissions. Processes running as you may read local chat history. See [Privacy](PRIVACY.md) for storage and deletion details and [Architecture](docs/Architecture.md) for the checks at each step.
