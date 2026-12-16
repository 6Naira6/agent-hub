# Agent Hub Remote API (v1)

What the phone page uses today and the iPhone app will use later. Served by Agent Hub on **port 7820**
while remote access is switched on (Agent Hub → remote).

## Reaching the Mac
- Over Tailscale: `http://<mac-tailscale-ip>:7820` or `http://<mac>.<tailnet>.ts.net:7820`.
  Tailscale encrypts the traffic, so plain HTTP is fine there.
- Connections from anything other than Tailscale (100.64.0.0/10, fd7a:115c:a1e0::/48) or localhost are
  dropped, unless "also allow this Wi-Fi network" is ticked on the Mac.

## Auth
1. On the Mac: remote → **pair a phone** shows an 8-character code (single use, 5 minutes) and a QR code
   for `http://<ip>:7820/#pair=<CODE>`.
2. `POST /api/pair` `{"code": "ABCD2345", "name": "My iPhone"}` → `{"token": "<64 hex>", "device": {"id", "name"}}`.
   Errors: 400 `wrong code` / `code expired…`, 429 after 10 attempts a minute.
3. Send the token on every other call: `Authorization: Bearer <token>`. For Server-Sent Events, where a
   header can't be set, use `?t=<token>`.
4. Store the token in the Keychain. The Mac stores only its SHA-256. Revoking on the Mac returns 401
   on every call and closes the device's open streams immediately.

All bodies are JSON. Errors are `{"error": "message"}` with a 4xx status.

## Endpoints
| Method | Path | Notes |
|---|---|---|
| GET | `/api/ping` | No auth. `{"app": "Agent Hub", "api": 1, "host": "MacBook Pro", "paired": bool}`. `paired` says whether the token sent is valid. |
| POST | `/api/pair` | See Auth. |
| GET | `/api/state` | `{"host", "running", "agents": [Agent], "usage": [Usage]}` |
| GET | `/api/events` | SSE. `event: state` with the same body as `/api/state`, sent whenever something changes (checked each second). |
| GET | `/api/agents/{id}/stream` | SSE terminal stream, see below. |
| POST | `/api/agents/{id}/start` · `/stop` · `/restart` | Returns the Agent. Restart re-resumes the same chat if it was a resumed one. |
| POST | `/api/agents/{id}/size` | `{"cols", "rows"}` sizes the agent's terminal for the phone (40–300 × 10–120). Returns `{"applied", "cols", "rows"}`. `applied: false` with a `reason` while the Mac app is active and showing that agent. The Mac takes the size back when it shows the agent again, or when no phone watches it. |
| POST | `/api/agents` | `{"provider", "folder", "name"?, "command"?}` creates the agent and starts it. Returns the Agent. 400: unknown tool, folder not found, custom without a command, or CLI not installed. |
| GET | `/api/folders` | `{"folders": ["~/…"]}`: project folders from agents and recent chats, newest first (no ~/Library, hidden or root folders), max 20. |
| POST | `/api/agents/{id}/input` | `{"text": "..."}`: bytes typed into the terminal (max 64 KB). 409 if not running. |
| GET | `/api/chats?provider=claude&q=text` | `{"chats": [Chat]}`, newest first, max 200. |
| POST | `/api/chats/open` | `{"id", "provider", "fork": false}` → `{"agent": "<id>"}`. 409 `{"openElsewhere": "the Claude app"}` if the chat is live in another app: retry with `fork: true` to open a copy. |
| POST | `/api/usage/refresh` | Re-read usage and chat lists. |
| POST | `/api/devices/forget-me` | Unpairs the calling device. |

### Agent
```json
{"id": "UUID", "name": "thesis-claude", "provider": "claude", "providerName": "Claude Code",
 "folder": "~/Documents/…", "model": "", "state": "idle|running|exited", "exitCode": null,
 "busy": false, "unseen": false, "startedAt": "ISO8601|null", "title": "terminal title",
 "resumedFrom": "chat id|null", "installed": true,
 "waiting": false, "phoneSized": false,
 "preview": "last meaningful screen line|null",
 "options": [{"key": "1", "label": "Yes"}, {"key": "2", "label": "No"}]}
```
`waiting` means it printed something after your last input, then was quiet for 3 s: it has finished and needs you.
`options` are the numbered choices of an approval prompt on screen. Send `key` as input to pick one.
`busy` means it printed something in the last ~1.5 s. `unseen` means it printed while not shown on the Mac.

### Usage
```json
{"provider": "codex", "providerName": "Codex", "available": true,
 "primary": {"usedPercent": 75, "windowMinutes": 300, "resetsAt": "ISO8601"} | null,
 "secondary": {...} | null, "rateAsOf": "ISO8601|null",
 "tokensToday": 0, "tokensWeek": 0, "sessionsWeek": 0, "unit": "tokens", "note": "",
 "days": [{"day": "ISO8601", "tokens": 0}]}
```

### Chat
```json
{"id": "…", "provider": "codex", "title": "…", "folder": "~/…", "date": "ISO8601",
 "openHere": "agent id|null", "openElsewhere": "the Claude app|null"}
```

## Terminal stream
`GET /api/agents/{id}/stream?t=<token>` sends these events:
- `hello`: `{"cols", "rows", "agent": Agent}`, sent first. Size the emulator to cols × rows: the PTY belongs to the Mac window, so the phone shows it at the Mac's width.
- `reset`: clear the screen. A new process started; data may carry `{"cols", "rows"}`.
- `out`: base64 of raw terminal bytes (UTF-8 + ANSI escapes). The first `out` events replay up to
  512 KB of recent output, so a phone joining mid-session sees the current screen.
- `size`: `{"cols", "rows"}` when the terminal is resized (by the Mac window or a phone).
- `: ping` comments every 15 s keep the connection alive.

Feed `out` into a VT emulator (the web page uses xterm.js; on iOS, SwiftTerm's iOS view works).
To send a message to a TUI agent (Claude Code, Codex), send the text, then `"\r"` in a separate call.
For multi-line text wrap it in bracketed paste: `"\u001b[200~…\u001b[201~"`.
Keys: Esc `\u001b`, Tab `\t`, arrows `\u001b[A/B/C/D`, Ctrl-C `\u0003`.

A phone that can't keep up (more than 8 MB unsent) is disconnected. Reconnect, and the replay catches it up.

## Notes for the iPhone app
- Discover the Mac by asking for its Tailscale name once (scan the QR), then remember it.
- Reconnect SSE on `scenePhase == .active`. iOS drops sockets in the background.
- Push notifications (agent finished or waiting for input) would need a relay or APNs from the Mac. Not part of v1.
