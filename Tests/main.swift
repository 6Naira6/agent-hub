import Foundation

// Minimal test runner: `./build.sh test`. Builds a fake home with each CLI's on-disk format.

var failures = 0
func check(_ cond: Bool, _ msg: String, line: Int = #line) {
    if !cond { failures += 1; print("FAIL [line \(line)]: \(msg)") }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ msg: String, line: Int = #line) {
    check(a == b, "\(msg): got \(a), expected \(b)", line: line)
}

let fm = FileManager.default
let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agenthub-test-\(UUID().uuidString)")
func write(_ rel: String, _ text: String, mtime: Date? = nil) {
    let u = home.appendingPathComponent(rel)
    try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! text.write(to: u, atomically: true, encoding: .utf8)
    if let m = mtime { try! fm.setAttributes([.modificationDate: m], ofItemAtPath: u.path) }
}
defer { try? fm.removeItem(at: home) }

let proj = "/Users/me/Code/My App"
let now = Date()
let iso = ISO8601DateFormatter()

// --- Shell quoting & paths
eq(Shell.quote("plain"), "plain", "plain word unquoted")
eq(Shell.quote("/a b/it's"), "'/a b/it'\\''s'", "spaces and quote")
eq(Shell.quote(""), "''", "empty quoted")
eq(Shell.normalize("~/x/"), NSHomeDirectory() + "/x", "tilde + trailing slash")
check(Shell.isInside("/a/b/c", folder: "/a/b"), "subfolder inside")
check(!Shell.isInside("/a/bc", folder: "/a/b"), "sibling prefix not inside")

// --- Launch commands
var a = Agent(name: "t", provider: .codex, folder: proj, model: "gpt-5")
eq(a.command(), "codex -m gpt-5", "codex model flag")
eq(a.command(resume: "abc"), "codex resume abc -m gpt-5", "codex resume")
eq(a.command(resume: "abc", workdir: "/a b"), "codex resume abc -C '/a b' -m gpt-5", "codex resume pins folder")
a.provider = .claude; a.model = ""
eq(a.command(resume: "s1"), "claude --resume s1", "claude resume")
a.provider = .copilot
eq(a.command(resume: "s1"), "copilot --resume=s1", "copilot resume")
a.provider = .antigravity
eq(a.command(resume: "c1"), "agy --conversation c1", "agy resume")
a.provider = .custom; a.customCommand = "aider"; a.extraArgs = "--yes"
eq(a.command(), "aider --yes", "custom command")
check(a.launchScript().hasPrefix("cd '/Users/me/Code/My App' 2>/dev/null ||"), "launch script cds into quoted folder")
check(a.launchScript().hasSuffix("; aider --yes"), "custom command runs as shell snippet (no exec)")
a.provider = .claude
check(a.launchScript().hasSuffix("; exec claude --yes"), "known CLI is exec'd")
setenv("CLAUDE_CODE_CHILD_SESSION", "1", 1)
check(!Shell.childEnvironment().contains { $0.hasPrefix("CLAUDE_CODE_") }, "parent agent markers scrubbed")

// --- Codex fixtures
write(".codex/session_index.jsonl", #"{"id":"cx1","thread_name":"Fix the parser","updated_at":"2026-12-01T10:00:00Z"}"# + "\n")
write(".codex/sessions/2026/12/01/rollout-2026-12-01T10-00-00-cx1.jsonl", [
    #"{"timestamp":"2026-12-01T10:00:00.000Z","type":"session_meta","payload":{"id":"cx1","cwd":"\#(proj)","timestamp":"2026-12-01T10:00:00.000Z","source":"cli","originator":"codex_cli"}}"#,
    #"{"timestamp":"2026-12-01T10:01:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":1500,"output_tokens":200}},"rate_limits":{"primary":{"used_percent":42.5,"window_minutes":300,"resets_at":\#(Int(now.timeIntervalSince1970) + 3600)},"secondary":{"used_percent":9.0,"window_minutes":10080,"resets_at":\#(Int(now.timeIntervalSince1970) + 86400 * 3)}}}}"#,
].joined(separator: "\n") + "\n", mtime: now)
write(".codex/sessions/2026/12/01/rollout-2026-12-01T11-00-00-cx2.jsonl", [
    #"{"type":"session_meta","payload":{"id":"cx2","cwd":"/elsewhere","timestamp":"2026-12-01T11:00:00Z"}}"#,
    #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>x</environment_context>"},{"type":"input_text","text":"Write the README"}]}}"#,
].joined(separator: "\n") + "\n", mtime: now)
write(".codex/sessions/2026/12/01/rollout-2026-12-01T12-00-00-sub.jsonl",
      #"{"type":"session_meta","payload":{"id":"sub","cwd":"\#(proj)","source":{"subagent":{"other":"guardian"}}}}"# + "\n")

let hr = HistoryReader(home: home)
let cx = hr.entries(for: .codex, folder: proj)
eq(cx.map(\.id), ["cx1"], "codex filtered by folder, subagent skipped")
eq(cx.first?.title, "Fix the parser", "codex title from session_index")
let cxAll = hr.entries(for: .codex, folder: nil)
eq(cxAll.count, 2, "codex all folders")
eq(cxAll.first(where: { $0.id == "cx2" })?.title, "Write the README", "codex title falls back to first real prompt")

let ur = UsageReader(home: home, now: now)
let cu = ur.codex()
eq(cu.primary?.usedPercent, 42.5, "codex 5h %")
eq(cu.primary?.windowMinutes, 300, "codex window")
eq(cu.secondary?.usedPercent, 9.0, "codex weekly %")
eq(cu.tokensWeek, 1500, "codex week tokens")
let later = UsageReader(home: home, now: now.addingTimeInterval(7200))
eq(later.codex().primary?.usedPercent, 0, "codex window that already reset shows 0%")
check(later.codex().primary?.didReset == true, "codex reset flagged")
eq(cu.tokensToday, 1500, "codex today tokens")

// --- Claude fixtures
let cdir = ".claude/projects/" + HistoryReader.claudeProjectDirName(proj)
eq(HistoryReader.claudeProjectDirName(proj), "-Users-me-Code-My-App", "claude dir encoding")
let ts = iso.string(from: now)
write(cdir + "/s1.jsonl", [
    #"{"type":"user","cwd":"\#(proj)","isMeta":true,"message":{"role":"user","content":"<command-name>/init</command-name>"}}"#,
    #"{"type":"user","cwd":"\#(proj)","message":{"role":"user","content":[{"type":"text","text":"Add dark mode please"}]}}"#,
    #"{"type":"assistant","timestamp":"\#(ts)","requestId":"r1","message":{"id":"m1","usage":{"input_tokens":100,"cache_creation_input_tokens":50,"cache_read_input_tokens":9999,"output_tokens":25}}}"#,
    #"{"type":"assistant","timestamp":"\#(ts)","requestId":"r1","message":{"id":"m1","usage":{"input_tokens":100,"cache_creation_input_tokens":50,"cache_read_input_tokens":9999,"output_tokens":25}}}"#,
].joined(separator: "\n") + "\n", mtime: now)
write(cdir + "/empty.jsonl", #"{"type":"assistant","message":{"id":"x"}}"# + "\n", mtime: now)
write(".claude/projects/-Users-me-Code-My-App-Old/s2.jsonl",
      #"{"type":"user","cwd":"/Users/me/Code/My-App-Old","message":{"role":"user","content":"other project"}}"# + "\n")

let cl = hr.entries(for: .claude, folder: proj)
eq(cl.map(\.id), ["s1"], "claude: right folder, empty session skipped, look-alike sibling excluded")
eq(cl.first?.title, "Add dark mode please", "claude title skips meta command")
let clu = ur.claude()
eq(clu.tokensWeek, 175, "claude tokens deduped, cache reads excluded")
eq(clu.outputTokensWeek, 25, "claude output tokens")

// --- Copilot fixtures
write(".copilot/session-state/cp1/workspace.yaml", "id: cp1\ncwd: \(proj)/sub\nsummary: Refactor auth\nupdated_at: \(ts)\n")
write(".copilot/session-state/cp2/workspace.yaml", "id: cp2\ncwd: /other\nsummary_count: 0\nupdated_at: 2026-01-01T00:00:00Z\n")
let cp = hr.entries(for: .copilot, folder: proj)
eq(cp.map(\.id), ["cp1"], "copilot subfolder counts as inside project")
eq(cp.first?.title, "Refactor auth", "copilot summary title")
eq(hr.entries(for: .copilot, folder: "/other").first?.title, "Copilot session cp2", "copilot fallback title ignores summary_count")
eq(ur.copilot().sessionsWeek, 1, "copilot sessions this week")

// --- Antigravity URIs
eq(HistoryReader.paths(fromWorkspaceURIs: #"["file:///Users/me/Code/My%20App","file:///x"]"#), ["/Users/me/Code/My App", "/x"], "agy uri list")
eq(HistoryReader.paths(fromWorkspaceURIs: ""), [], "agy empty uris")
check(ur.antigravity().available == false, "agy missing db → unavailable, no crash")

// --- Store
let storeURL = home.appendingPathComponent("store/agents.json")
let s = AgentStore(fileURL: storeURL)
let x = s.add(Agent(name: "alpha", provider: .claude, folder: proj))
s.duplicate(x.id)
eq(s.agents.map(\.name), ["alpha", "alpha copy"], "duplicate names")
s.rename(x.id, to: "  ")
eq(s.agents.first?.name, "alpha", "blank rename ignored")
eq(AgentStore(fileURL: storeURL).agents.count, 2, "persisted across reloads")
write("store/agents.json", "{not json")
eq(AgentStore(fileURL: storeURL).agents.count, 0, "corrupt file → empty list")
check(((try? fm.contentsOfDirectory(atPath: home.appendingPathComponent("store").path)) ?? []).contains { $0.contains("corrupt") }, "corrupt file backed up")

// --- Resume planning
let existing = Set(["/real", "/Users/me"])
let ex: (String) -> Bool = { existing.contains($0) }
var plan = Resume.plan(provider: .codex, cwd: "/gone/old_name", fallback: "/real", exists: ex)
eq(plan.folder, "/real", "codex: missing recorded folder falls back")
check(plan.problem == nil, "codex fallback is not an error")
plan = Resume.plan(provider: .claude, cwd: "/gone/x", fallback: "/real", exists: ex)
check(plan.problem != nil, "claude: missing folder is reported, not silently swapped")
let renamedDir = home.appendingPathComponent("proj/Star Map Tool")
try! fm.createDirectory(at: renamedDir, withIntermediateDirectories: true)
plan = Resume.plan(provider: .codex, cwd: home.appendingPathComponent("proj/Star_Map_Tool").path, fallback: "/Users/me")
eq(plan.folder, renamedDir.path, "renamed folder (spaces vs underscores) is found")
plan = Resume.plan(provider: .claude, cwd: home.appendingPathComponent("proj/star-map-tool").path, fallback: "/Users/me")
check(plan.problem == nil && plan.folder == renamedDir.path, "claude also follows a rename")
plan = Resume.plan(provider: .claude, cwd: "/real", fallback: "/Users/me", exists: ex)
eq(plan.folder, "/real", "existing recorded folder is used")
plan = Resume.plan(provider: .antigravity, cwd: "", fallback: "/Users/me", exists: ex)
eq(plan.folder, "/Users/me", "no recorded folder → fallback")

// --- Agent names from chat titles
eq(Resume.agentName(fromTitle: "Fix VS Code cluster connection"), "fix-vs-code-cluster-connection", "title → name")
eq(Resume.agentName(fromTitle: "@\"/Users/sam/Downloads/CV.pdf\" on download folder, make it better please now"), "users-sam-downloads-cv-pdf-on", "symbols stripped, capped")
eq(Resume.agentName(fromTitle: "   "), "chat", "empty title")

// --- Claude fork flag
var f = Agent(name: "x", provider: .claude, folder: "/r")
eq(f.command(resume: "id1", fork: true), "claude --resume id1 --fork-session", "claude fork")
f.provider = .codex
eq(f.command(resume: "id1", fork: true), "codex resume id1", "fork ignored for codex")

// --- Live Claude sessions
write(".claude/sessions/\(getpid()).json", #"{"pid":\#(getpid()),"sessionId":"live-1","entrypoint":"claude-desktop"}"#)
write(".claude/sessions/999999.json", #"{"pid":999999,"sessionId":"dead-1","entrypoint":"cli"}"#)
let live = LiveSessions(home: home).claude()
eq(live["live-1"]?.entrypoint, "claude-desktop", "running session detected")
check(live["dead-1"] == nil, "dead pid ignored")

// --- HTTP parsing
func req(_ s: String) -> HTTPRequest.Parse { HTTPRequest.parse(Data(s.utf8)) }
let getRaw = "GET /api/agents/abc/stream?t=tok%201&x=2 HTTP/1.1\r\nHost: h\r\nAuthorization: Bearer zzz\r\n\r\n"
if case .complete(let r, let n) = req(getRaw + "NEXT") {
    eq(r.method, "GET", "method"); eq(r.path, "/api/agents/abc/stream", "path"); eq(r.query["t"], "tok 1", "query decoded")
    eq(r.header("authorization"), "Bearer zzz", "header case-insensitive"); eq(r.token, "zzz", "bearer preferred over query")
    eq(n, getRaw.utf8.count, "consumed bytes stop at end of request")
} else { check(false, "simple GET parses") }
if case .incomplete = req("POST /x HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc") {} else { check(false, "waits for full body") }
if case .complete(let r, _) = req("POST /x HTTP/1.1\r\nContent-Length: 3\r\n\r\nabc") { eq(String(decoding: r.body, as: UTF8.self), "abc", "body") } else { check(false, "POST parses") }
if case .invalid = req("garbage\r\n\r\n") {} else { check(false, "garbage rejected") }
if case .invalid = req("POST /x HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n") {} else { check(false, "huge body rejected") }
if case .complete(let r, _) = req("GET /p?t=qtok HTTP/1.1\r\n\r\n") { eq(r.token, "qtok", "token from query for SSE") } else { check(false, "query token") }
let resp = String(decoding: HTTPResponse.json(["ok": true]), as: UTF8.self)
check(resp.hasPrefix("HTTP/1.1 200 OK\r\n") && resp.contains("Content-Type: application/json") && resp.hasSuffix("{\"ok\":true}"), "json response")

// --- Pairing & tokens
var clock = Date(timeIntervalSince1970: 1_000_000)
let authURL = home.appendingPathComponent("remote/remote.json")
let auth = RemoteAuth(fileURL: authURL, now: { clock })
let code = auth.newPairCode()
eq(code.count, 8, "pair code length")
if case .failure(.badCode) = auth.pair(code: "WRONG000", deviceName: "x") {} else { check(false, "wrong code rejected") }
guard case .success(let token) = auth.pair(code: code.lowercased(), deviceName: "My iPhone") else { fatalError("pair failed") }
check(token.count >= 40, "token is long")
eq(auth.device(forToken: token)?.name, "My iPhone", "token authenticates")
check(auth.device(forToken: token + "x") == nil, "wrong token rejected")
if case .failure(.badCode) = auth.pair(code: code, deviceName: "y") {} else { check(false, "code is single-use") }
check(!((try? String(contentsOf: authURL)) ?? "").contains(token), "raw token never stored")
let reloaded = RemoteAuth(fileURL: authURL, now: { clock })
eq(reloaded.device(forToken: token)?.name, "My iPhone", "devices persist")
let code2 = auth.newPairCode(); clock = clock.addingTimeInterval(301)
if case .failure(.expired) = auth.pair(code: code2, deviceName: "late") {} else { check(false, "expired code rejected") }
_ = auth.newPairCode()
var limited = false
for _ in 0..<12 { if case .failure(.rateLimited) = auth.pair(code: "BADBADBA", deviceName: "z") { limited = true } }
check(limited, "pairing attempts rate-limited")
auth.revoke(id: auth.devices[0].id)
check(auth.device(forToken: token) == nil, "revoked token rejected")

// --- Network policy
check(NetPolicy.allows("100.101.2.3", allowOther: false), "tailscale allowed")
check(NetPolicy.allows("::ffff:100.64.0.1", allowOther: false), "mapped tailscale allowed")
check(NetPolicy.allows("fd7a:115c:a1e0::1", allowOther: false), "tailscale ipv6 allowed")
check(NetPolicy.allows("127.0.0.1", allowOther: false) && NetPolicy.allows("::1", allowOther: false), "loopback allowed")
check(!NetPolicy.allows("145.126.9.9", allowOther: false), "other network blocked by default")
check(!NetPolicy.allows("100.128.0.1", allowOther: false), "outside 100.64/10 blocked")
check(NetPolicy.allows("192.168.1.5", allowOther: true), "other networks when allowed")

// --- Output ring
var ring = ByteRing(capacity: 10)
ring.append(Data("abc\n".utf8)); ring.append(Data("defgh\nijklmnop".utf8))
check(ring.snapshot().count <= 15, "ring trims")
eq(String(decoding: ring.snapshot(), as: UTF8.self), "ijklmnop", "ring trims at a line start")

// --- Screen text: approval options & previews
let claudeScreen = [
  "╭──────────────────────────────────────────╮",
  "│ Bash command                             │",
  "│   npm test                               │",
  "│ Do you want to proceed?                  │",
  "│ ❯ 1. Yes                                 │",
  "│   2. Yes, and don't ask again this session (shift+tab) │",
  "│   3. No, and tell Claude what to do differently (esc) │",
  "╰──────────────────────────────────────────╯",
  "",
]
let co = ScreenText.options(claudeScreen)
eq(co.map(\.key), ["1", "2", "3"], "claude options keys")
eq(co.first?.label, "Yes", "claude option label")
eq(co.last?.label, "No, and tell Claude what to do differently (esc)", "claude option label trimmed of border")
let codexScreen = ["  Allow command?", "", "› 1. Yes, proceed (y)", "  2. Yes, and don't ask again for this command (a)", "  3. No, and tell Codex what to do differently (esc)", "", "  Press enter to confirm or esc to cancel"]
eq(ScreenText.options(codexScreen).count, 3, "codex options")
eq(ScreenText.options(["Plan:", "1. Install deps", "2. Run tests", "", "> "]).count, 0, "plain numbered list is not a prompt")
eq(ScreenText.options(["› 1. Yes", "  2. No"] + Array(repeating: "output line", count: 16)).count, 0, "old prompt scrolled away")
eq(ScreenText.options(["› 2. Yes", "  3. No"]).count, 0, "must start at 1")
eq(ScreenText.options(claudeScreen + Array(repeating: "", count: 25)).count, 3, "blank rows below the prompt don't hide it")
eq(ScreenText.preview(["⏺ working on: fix tests"] + claudeScreen + ["", ""]), "⏺ working on: fix tests", "preview skips boxed prompts")
let pv = ["⏺ Running the test suite…", "  ⎿  42 passed", "", "╭────────────╮", "│ >          │", "╰────────────╯", "  ? for shortcuts"]
eq(ScreenText.preview(pv), "⎿  42 passed", "preview skips prompt box and hints")
eq(ScreenText.preview(["", "  "]), nil, "empty screen no preview")
eq(ScreenText.preview([String(repeating: "x", count: 300)])?.count, 120, "preview trimmed")
eq(ScreenText.preview(["working", "esc to interrupt"]), "working", "skip interrupt hint")

// --- Screen text: is the CLI asking something?
let trustScreen = ["Accessing workspace:", "", " /private/tmp/x", "", " Quick safety check: Is this a project you created or one you trust?", "",
                   " ❯ No, exit", "   Yes, I trust this folder", "", " Enter to confirm · Esc to cancel", "", ""]
check(ScreenText.isAsking(trustScreen), "unnumbered trust question counts as asking")
check(ScreenText.isAsking(claudeScreen), "numbered approval counts as asking")
check(ScreenText.isAsking(["Overwrite file? (y/n)"]), "y/n question counts")
check(!ScreenText.isAsking(pv), "idle Claude prompt is not asking")
check(!ScreenText.isAsking(["Enter to confirm"] + Array(repeating: "later output", count: 20)), "old question scrolled away")

// --- Flows: links, cycles, permissions
let fa = UUID(), fb = UUID(), fc = UUID(), fd = UUID()
var fl = Flow(name: "team")
for (i, id) in [fa, fb, fc].enumerated() { fl.nodes.append(FlowNode(agent: id, x: Double(i) * 100, y: 0)) }
check(fl.link(fa, fb), "A→B linked")
check(!fl.link(fb, fa), "B→A refused (cycle)")
check(!fl.link(fa, fa), "self link refused")
check(!fl.link(fa, fb), "duplicate refused")
check(!fl.link(fa, fd), "link to agent not on canvas refused")
check(fl.link(fb, fc), "B→C linked")
check(fl.wouldCycle(fc, fa), "C→A would cycle")
check(!fl.link(fc, fa), "C→A refused")
eq(fl.children(of: fa), [fb], "children of A")
eq(fl.roots(), [fa], "A is the only root")
eq(fl.descendants(of: fa), [fb, fc], "descendants of A")
var fl2 = fl
fl2.remove(agent: fb)
eq(fl2.links.count, 0, "removing B drops its links")
eq(fl2.nodes.count, 2, "removing B drops its node")
let flowFile = home.appendingPathComponent("flows.json")
let fstore = FlowStore(fileURL: flowFile)
fstore.add(fl)
check(fstore.canDelegate(fa, fb), "lead can delegate to sub")
check(!fstore.canDelegate(fb, fa), "sub cannot command lead")
check(!fstore.canDelegate(fa, fc), "grandchild is not a direct sub")
eq(FlowStore(fileURL: flowFile).flows, [fl], "flows round-trip")
fstore.prune(keeping: [fa, fc])
eq(fstore.flows[0].nodes.map(\.agent), [fa, fc], "prune drops deleted agents")
check(!fstore.canDelegate(fa, fb), "pruned link gone")

// --- Broker: ask / reply routing
let br = Broker()
check(br.taskText("fix tests", from: "lead").contains("agenthub reply"), "task text tells sub how to reply")
check(br.reply(from: fb, text: "x") == nil, "reply with no ask goes nowhere")
var got: String?? = .none
let ask1 = br.ask(lead: fa, sub: fb)
br.waitReply(ask: ask1, timeout: 5) { got = .some($0) }
eq(br.reply(from: fb, text: "done!"), fa, "reply routed to asker")
eq(got, .some("done!"), "waiter receives reply")
// two leads ask the same sub: the latest wins
let ask2 = br.ask(lead: fa, sub: fc)
let ask3 = br.ask(lead: fd, sub: fc)
_ = ask2; _ = ask3
eq(br.reply(from: fc, text: "r"), fd, "latest asker gets the reply")
eq(br.inbox(of: fd).map(\.text), ["r"], "unwaited reply lands in inbox")
eq(br.inbox(of: fd).count, 0, "inbox drains")
// timeout then late reply
let ask4 = br.ask(lead: fa, sub: fb)
var timedOut = false
br.waitReply(ask: ask4, timeout: 0.05) { if $0 == nil { timedOut = true } }
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
check(timedOut, "waiter times out")
eq(br.reply(from: fb, text: "late"), fa, "late reply still routed")
eq(br.inbox(of: fa).map(\.from), [fb], "late reply in inbox")

if failures == 0 { print("ALL PASS") } else { print("\(failures) FAILURE(S)"); exit(1) }
