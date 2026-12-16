<p align="center"><img src="docs/assets/icon.png" width="128" alt="Agent Hub icon"></p>

<h1 align="center">Agent Hub</h1>

<p align="center">One window for all your coding agents.<br>
A native macOS app that runs Codex, Claude Code, Antigravity, Copilot and any other CLI agent side by side.</p>

<p align="center"><a href="https://6naira6.github.io/agent-hub/">Website</a> · <a href="https://github.com/6Naira6/agent-hub/releases/latest">Download</a> · <a href="docs/agenthub-command.md">agenthub command</a> · <a href="docs/remote-api.md">Remote API</a></p>

---

## Features

- **Real terminals.** Each agent runs its own CLI in a native terminal. Switch between agents from the sidebar.
- **Chat history.** Finds your past Codex, Claude Code, Antigravity and Copilot chats and reopens them in their original folder.
- **Usage meters.** How much of each tool's plan limits you've used, at the bottom of the sidebar.
- **Flow (agent teams).** Drag agents onto a canvas and draw lines from a lead to its subagents. The lead delegates with the `agenthub` command ([reference](docs/agenthub-command.md)).
- **Phone remote.** A web page served by the app: see every agent, read its screen, answer its questions and send instructions. Works from anywhere over Tailscale; each phone pairs once with a code.
- **Stays on your Mac.** No account, analytics or update check.

## Install

1. Download `Agent-Hub.zip` from the [latest release](https://github.com/6Naira6/agent-hub/releases/latest).
2. Unzip it and drag **Agent Hub** into **Applications**.
3. Open it. The app isn't signed with a paid Apple developer ID, so the first time macOS blocks it: go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. Or, in Terminal:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/Agent Hub.app"
   ```

You also need at least one agent CLI installed and signed in (`codex`, `claude`, `agy` or `copilot`).

**Requirements:** macOS 13 or later, Apple silicon.

## Build from source

Only Apple's Command Line Tools are needed (no Xcode, no Swift Package Manager):

```bash
xcode-select --install   # once
./build.sh               # → build/Agent Hub.app
./build.sh test          # run the core tests
./build.sh run           # build and open
```

## Project layout

| Path | What's there |
|---|---|
| `Sources/Core/` | Models, history and usage readers, flows, broker, HTTP and pairing (no UI) |
| `Sources/App/` | The SwiftUI app: sidebar, terminals, Flow canvas, remote server, team socket |
| `Resources/web/` | The phone remote page |
| `Resources/bin/agenthub` | The team command agents use |
| `Tests/main.swift` | Core tests (`./build.sh test`) |
| `vendor/SwiftTerm/` | Pinned SwiftTerm 1.2.5 source ([upstream](https://github.com/migueldeicaza/SwiftTerm/tree/1.2.5), MIT) |
| `docs/` | This project's website (GitHub Pages) and reference docs |

## Where it keeps data

`~/Library/Application Support/Agent Hub/`: `agents.json`, `flows.json`, paired phones and the team socket. Delete the folder to reset.

## License

MIT, see [LICENSE](LICENSE). Bundles SwiftTerm (MIT) and xterm.js (MIT; `Resources/web/xterm-LICENSE.txt`).

Agent Hub is an independent project, not affiliated with OpenAI, Anthropic, Google or GitHub.
