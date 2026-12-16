import Foundation
import Network
import CryptoKit

/// Local-only channel for the `agenthub` command that agents run in their shells.
/// HTTP/1.1 over a Unix socket (mode 0600). Every call names its agent and that launch's key.
final class HubSocket {
    static var path: String {
        if let p = ProcessInfo.processInfo.environment["AGENTHUB_SOCK"], !p.isEmpty { return p }
        return AgentStore.defaultURL.deletingLastPathComponent().appendingPathComponent("hub.sock").path
    }
    /// Fallback for sandboxed CLIs (Codex) that may not open sockets but can write to the temp folder:
    /// `agenthub` drops `<id>.req` (a raw HTTP request) here and waits for `<id>.resp`.
    static var spoolPath: String {
        if let p = ProcessInfo.processInfo.environment["AGENTHUB_SPOOL"], !p.isEmpty { return p }
        let tag = SHA256.hash(data: Data(AgentStore.defaultURL.path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return (NSTemporaryDirectory() as NSString).appendingPathComponent("agenthub-spool-\(tag)")
    }
    private var spoolTimer: Timer?
    static let askTimeout: TimeInterval = ProcessInfo.processInfo.environment["AGENTHUB_ASK_TIMEOUT"].flatMap(Double.init) ?? 300

    private weak var app: AppState?
    private var listener: NWListener?
    private(set) var problem: String?

    init(app: AppState) { self.app = app }

    func start() {
        guard listener == nil else { return }
        let path = Self.path
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.unix(path: path)
        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] st in
                switch st {
                case .ready: chmod(path, 0o600); self?.problem = nil
                case .failed(let e): self?.problem = "\(e)"; NSLog("agenthub socket failed: \(e)")
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: .main)
            listener = l
        } catch {
            problem = error.localizedDescription
            NSLog("agenthub socket: \(error)")
        }
    }

    func stop() { listener?.cancel(); listener = nil; unlink(Self.path); spoolTimer?.invalidate(); spoolTimer = nil }

    // MARK: spool (file) transport

    func startSpool() {
        let dir = Self.spoolPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
        spoolTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.scanSpool() }
    }

    private func scanSpool() {
        let dir = Self.spoolPath, fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for n in names {
            let full = (dir as NSString).appendingPathComponent(n)
            if n.hasSuffix(".req") {
                let id = String(n.dropLast(4))
                guard let data = fm.contents(atPath: full) else { continue }
                try? fm.removeItem(atPath: full)
                let respond: (Data) -> Void = { d in
                    let tmp = (dir as NSString).appendingPathComponent(id + ".resp.tmp")
                    fm.createFile(atPath: tmp, contents: d, attributes: [.posixPermissions: 0o600])
                    try? fm.moveItem(atPath: tmp, toPath: (dir as NSString).appendingPathComponent(id + ".resp"))
                }
                switch HTTPRequest.parse(data) {
                case .complete(let req, _): handle(req, respond)
                default: respond(Self.text(400, "bad request"))
                }
            } else if n.hasSuffix(".resp") || n.hasSuffix(".tmp"),
                      let m = (try? fm.attributesOfItem(atPath: full))?[.modificationDate] as? Date, Date().timeIntervalSince(m) > 900 {
                try? fm.removeItem(atPath: full)      // nobody came back for it
            }
        }
    }

    // MARK: connections

    private func accept(_ conn: NWConnection) {
        var buffer = Data()
        func respond(_ d: Data) {
            conn.send(content: d, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
        }
        func receive() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, err in
                if let d = data { buffer.append(d) }
                switch HTTPRequest.parse(buffer) {
                case .complete(let req, _): self?.handle(req, respond); return
                case .invalid: respond(Self.text(400, "bad request")); return
                case .incomplete: break
                }
                if done || err != nil { conn.cancel(); return }
                receive()
            }
        }
        conn.start(queue: .main)
        receive()
    }

    static func text(_ status: Int, _ s: String) -> Data {
        HTTPResponse.make(status: status, contentType: "text/plain; charset=utf-8", body: Data((s.hasSuffix("\n") ? s : s + "\n").utf8))
    }

    // MARK: routes

    private func handle(_ req: HTTPRequest, _ respond: @escaping (Data) -> Void) {
        guard let app = app else { return respond(Self.text(503, "Agent Hub is shutting down")) }
        guard let me = req.header("x-agent").flatMap(UUID.init(uuidString:)),
              let key = req.header("x-key"), !key.isEmpty,
              let s = app.existingSession(me), s.isRunning, s.hubKey == key,
              let self_ = app.store.agent(me) else {
            return respond(Self.text(403, "agenthub only works inside an agent started by Agent Hub (or this agent was restarted: open a new shell)."))
        }
        let body = String(decoding: req.body, as: UTF8.self)
        let subs = app.flows.subagents(of: me).compactMap { app.store.agent($0) }

        func findSub(_ name: String?) -> Agent? {
            let n = (name ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            return subs.first { $0.name.lowercased() == n }
        }
        func notFound(_ name: String?) -> Data {
            let list = subs.isEmpty ? "you have no subagents (draw a line from this agent in the Flow tab)" : "yours are: " + subs.map(\.name).joined(separator: ", ")
            return Self.text(404, "no subagent named \"\(name ?? "")\"; \(list)")
        }

        switch (req.method, req.path) {
        case ("GET", "/list"):
            if subs.isEmpty { return respond(Self.text(200, "No subagents. Draw a line from \"\(self_.name)\" to another agent in Agent Hub's Flow tab.")) }
            let lines = subs.map { a -> String in
                "\(a.name)\t\(a.provider.tag)\t\(app.statusWord(a.id))\t\(Shell.abbreviate(a.resolvedFolder))"
            }
            respond(Self.text(200, (["NAME\tTOOL\tSTATUS\tFOLDER"] + lines).joined(separator: "\n")))

        case ("POST", "/ask"):
            guard let sub = findSub(req.header("x-to")) else { return respond(notFound(req.header("x-to"))) }
            let task = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty, task.utf8.count <= 64 * 1024 else { return respond(Self.text(400, "usage: agenthub ask <name> \"<task>\"")) }
            let ask = app.broker.ask(lead: me, sub: sub.id)
            app.broker.waitReply(ask: ask, timeout: Self.askTimeout) { reply in
                if let r = reply { respond(Self.text(200, r)) }
                else { respond(Self.text(504, "No reply from \(sub.name) after \(Self.askTimeout >= 120 ? "\(Int(Self.askTimeout / 60)) minutes" : "\(Int(Self.askTimeout)) seconds"); it may still be working. Its answer will show up in `agenthub inbox`. `agenthub read \(sub.name)` shows its screen.")) }
            }
            app.deliver(task: app.broker.taskText(task, from: self_.name), to: sub) { problem in
                if let p = problem { app.broker.reply(from: sub.id, text: "(Agent Hub) could not deliver the task: \(p)") }
            }

        case ("GET", "/inbox"):
            let items = app.broker.inbox(of: me)
            if items.isEmpty { return respond(Self.text(200, "(no new replies)")) }
            let out = items.map { "── from \(app.store.agent($0.from)?.name ?? "?") ──\n\($0.text)" }.joined(separator: "\n\n")
            respond(Self.text(200, out))

        case ("GET", "/read"):
            let rn = req.query["name"] ?? req.header("x-to")
            guard let sub = findSub(rn) else { return respond(notFound(rn)) }
            guard let ss = app.existingSession(sub.id), ss.view != nil else { return respond(Self.text(200, "(\(sub.name) has not been started)")) }
            let lines = ss.screenLines().map(ScreenText.clean)
            var trimmed = lines
            while let l = trimmed.last, l.trimmingCharacters(in: .whitespaces).isEmpty { trimmed.removeLast() }
            respond(Self.text(200, trimmed.joined(separator: "\n")))

        case ("POST", "/reply"):
            let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.utf8.count <= 64 * 1024 else { return respond(Self.text(400, "usage: agenthub reply \"<your answer>\"")) }
            if let lead = app.broker.reply(from: me, text: text) {
                respond(Self.text(200, "Sent to \(app.store.agent(lead)?.name ?? "your lead")."))
            } else {
                respond(Self.text(409, "Nobody has asked you anything through Agent Hub, so there is no one to reply to."))
            }

        default:
            respond(Self.text(404, "unknown command; run `agenthub help`"))
        }
    }
}
