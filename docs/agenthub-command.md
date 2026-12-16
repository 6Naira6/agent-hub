# `agenthub` — the team command

Every agent Agent Hub starts can run `agenthub` in its shell. Who is whose subagent comes from
the lines drawn in the **Flow** tab (lead → subagent). A lead can only reach its own subagents.

| command | what it does |
|---|---|
| `agenthub list` | your subagents: name, tool, status (stopped / idle / working / waiting), folder |
| `agenthub ask <name> "<task>"` | types the task into the subagent (starting it if needed, waiting if it is busy or showing a question), then waits up to 5 min for its answer and prints it. Exit 1 on timeout; the answer then lands in the inbox |
| `agenthub inbox` | answers that arrived after an `ask` timed out (reading empties it) |
| `agenthub read <name>` | the subagent's current screen as text |
| `agenthub reply "<answer>"` | for subagents: sends the answer to whoever asked last |

Long text: `... | agenthub ask <name> -`.

## How it works
- Each launch gets `AGENTHUB_AGENT`, a fresh secret `AGENTHUB_KEY`, `AGENTHUB_SOCK` and `AGENTHUB_SPOOL`,
  and Agent Hub's `bin/` first on `PATH`.
- Calls go over a Unix socket (`hub.sock`, mode 0600, next to `agents.json`). Sandboxed CLIs that may
  not open sockets (Codex) fall back to request/response files in a private temp folder (0700).
- Tasks end with a line telling the subagent to answer with `agenthub reply`.
- Agent Hub never types while an agent's screen shows a question (folder trust, permission, y/n).
- Starting a lead from the Flow tab types a short briefing once it is ready.
- Claude agents that are part of a team are started with `--allowedTools 'Bash(agenthub:*)'`
  (not saved to the agent's settings), so they don't stop to ask before each `agenthub` call.
