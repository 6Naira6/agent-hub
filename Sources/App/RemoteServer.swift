import AppKit
import Network
import Combine

/// Lets paired phones see and command agents over HTTP + Server-Sent Events.
/// Meant to be reached over Tailscale; everything runs on the main queue.
final class RemoteServer: ObservableObject {
    static let port: UInt16 = ProcessInfo.processInfo.environment["AGENTHUB_REMOTE_PORT"].flatMap(UInt16.init) ?? 7820
    static let apiVersion = 1

    enum Status: Equatable { case off, starting, listening, failed(String) }

    @Published private(set) var status: Status = .off
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "remoteEnabled")
    @Published var allowOtherNetworks = UserDefaults.standard.bool(forKey: "remoteAllowLAN") {
        didSet {
            UserDefaults.standard.set(allowOtherNetworks, forKey: "remoteAllowLAN")
            if !allowOtherNetworks { dropDisallowed() }
        }
    }
    @Published private(set) var devices: [RemoteAuth.Device] = []
    @Published private(set) var pairCode: (code: String, expires: Date)?
    @Published private(set) var connectedDevices: Set<String> = []
    @Published private(set) var tailscale = TailscaleInfo.detect()

    let auth: RemoteAuth
    private weak var app: AppState?
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var stateTimer: AnyCancellable?

    init(app: AppState) {
        self.app = app
        let dir = AgentStore.defaultURL.deletingLastPathComponent()
        let url = ProcessInfo.processInfo.environment["AGENTHUB_REMOTE_STORE"].map { URL(fileURLWithPath: $0) }
            ?? dir.appendingPathComponent("remote.json")
        auth = RemoteAuth(fileURL: url)
        auth.onChange = { [weak self] in DispatchQueue.main.async { self?.syncAuth() } }
        syncAuth()
    }

    func restoreOnLaunch() {
        if ProcessInfo.processInfo.environment["AGENTHUB_REMOTE"] == "1" { enabled = true }
        if enabled { startListening() }
    }

    // MARK: On / off

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "remoteEnabled")
        if on { startListening() } else { stopListening() }
    }

    private func startListening() {
        guard listener == nil else { return }
        status = .starting
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
            l.stateUpdateHandler = { [weak self, weak l] st in
                guard let self = self, let l = l, self.listener === l else { return }
                switch st {
                case .ready: self.status = .listening
                case .failed(let e):
                    self.status = .failed(Self.describe(e))
                    l.cancel(); self.listener = nil
                case .cancelled: break
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: .main)
            listener = l
        } catch {
            status = .failed(error.localizedDescription)
        }
        stateTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            self?.tick()
        }
        refreshTailscale()
    }

    private func stopListening() {
        listener?.cancel(); listener = nil
        clients.values.forEach { $0.close() }
        clients.removeAll()
        stateTimer = nil
        connectedDevices = []
        status = .off
        auth.cancelPairCode()
    }

    static func describe(_ e: NWError) -> String {
        if case .posix(let code) = e, code == .EADDRINUSE { return "port \(port) is already in use" }
        return e.localizedDescription
    }

    func refreshTailscale() {
        DispatchQueue.global(qos: .utility).async {
            let t = TailscaleInfo.detect(queryCLI: true)
            DispatchQueue.main.async { self.tailscale = t }
        }
    }

    // MARK: Pairing & devices

    func newPairCode() { auth.newPairCode() }
    func cancelPairCode() { auth.cancelPairCode() }

    func revoke(_ d: RemoteAuth.Device) {
        auth.revoke(id: d.id)
        clients.values.filter { $0.deviceID == d.id }.forEach { drop($0) }
    }

    /// Address a phone should open, best first.
    var addresses: [String] {
        var out: [String] = []
        if let n = tailscale.dnsName { out.append("http://\(n):\(Self.port)") }
        if let ip = tailscale.ip { out.append("http://\(ip):\(Self.port)") }
        if allowOtherNetworks, let lan = NetPolicy.lanAddress() { out.append("http://\(lan):\(Self.port)") }
        return out
    }

    var pairURL: String? {
        // The Tailscale IP works even when MagicDNS is off on the phone.
        guard let code = pairCode?.code,
              let base = tailscale.ip.map({ "http://\($0):\(Self.port)" }) ?? addresses.first else { return nil }
        return "\(base)/#pair=\(code)"
    }

    private func syncAuth() {
        devices = auth.devices
        let c = auth.currentCode
        if c?.code != pairCode?.code { pairCode = c }
    }

    private func tick() {
        if let c = pairCode, c.expires < Date() { auth.cancelPairCode() }
        guard let app = app else { return }
        let watchers = clients.values.filter { $0.wantsState }
        guard !watchers.isEmpty else { return }
        let snap = stateJSON(app)
        guard let data = try? JSONSerialization.data(withJSONObject: snap, options: [.sortedKeys]) else { return }
        let text = String(decoding: data, as: UTF8.self)
        for c in watchers where c.lastState != text {
            c.lastState = text
            c.send(HTTPResponse.event("state", text))
        }
        let now = Date()
        for c in clients.values where c.isStream && now.timeIntervalSince(c.lastWrite) > 15 { c.send(Data(": ping\n\n".utf8)) }
    }

    // MARK: Connections

    private func accept(_ conn: NWConnection) {
        guard case .hostPort(let host, _) = conn.endpoint,
              NetPolicy.allows(Self.hostString(host), allowOther: allowOtherNetworks) else {
            conn.start(queue: .main); conn.forceCancel(); return
        }
        let c = Client(conn, remote: Self.hostString(host))
        let key = ObjectIdentifier(c)
        clients[key] = c
        c.onRequest = { [weak self, weak c] req in
            guard let self = self, let c = c else { return }
            self.handle(req, c)
        }
        c.onClose = { [weak self, weak c] in
            guard let self = self, let c = c else { return }
            let watched = c.watchedSession
            c.cleanup()
            self.clients[key] = nil
            self.updateConnected()
            if let s = watched, !self.clients.values.contains(where: { $0.watchedSession === s }) { s.restoreMacSize() }
        }
        c.start()
    }

    static func hostString(_ h: NWEndpoint.Host) -> String {
        switch h {
        case .ipv4(let a): return "\(a)"
        case .ipv6(let a): return "\(a)"
        case .name(let n, _): return n
        @unknown default: return ""
        }
    }

    private func drop(_ c: Client) { c.close() }

    private func dropDisallowed() {
        clients.values.filter { !NetPolicy.allows($0.remote, allowOther: false) }.forEach { drop($0) }
    }

    private func updateConnected() {
        connectedDevices = Set(clients.values.compactMap { $0.isStream ? $0.deviceID : nil })
    }

    // MARK: Routing

    private func handle(_ req: HTTPRequest, _ c: Client) {
        let parts = req.path.split(separator: "/").map(String.init)

        // Public: the phone page and its assets, ping, pairing.
        if !req.path.hasPrefix("/api/") {
            return c.reply(Self.staticFile(req.path), close: true)
        }
        if req.path == "/api/ping" {
            let ok = auth.device(forToken: req.token) != nil
            return c.reply(HTTPResponse.json(["app": "Agent Hub", "api": Self.apiVersion, "paired": ok, "host": Host.current().localizedName ?? "Mac"]))
        }
        if req.path == "/api/pair" && req.method == "POST" {
            let body = req.json() ?? [:]
            let name = body["name"] as? String ?? "Phone"
            switch auth.pair(code: body["code"] as? String ?? "", deviceName: name) {
            case .success(let token):
                let d = auth.device(forToken: token)
                return c.reply(HTTPResponse.json(["token": token, "device": ["id": d?.id ?? "", "name": d?.name ?? name]]))
            case .failure(.rateLimited): return c.reply(HTTPResponse.error(429, "too many attempts, wait a minute"))
            case .failure(.expired): return c.reply(HTTPResponse.error(400, "code expired, make a new one on the Mac"))
            case .failure(.badCode): return c.reply(HTTPResponse.error(400, "wrong code"))
            }
        }

        // Everything else needs a paired device.
        guard let device = auth.device(forToken: req.token) else {
            return c.reply(HTTPResponse.error(401, "not paired"))
        }
        c.deviceID = device.id
        guard let app = app else { return c.reply(HTTPResponse.error(500, "app not ready")) }

        switch (req.method, parts.dropFirst().first ?? "") {
        case ("GET", "state"):
            c.reply(HTTPResponse.json(stateJSON(app)))
        case ("GET", "events"):
            c.openStream()
            c.wantsState = true
            updateConnected()
            tick()
        case ("GET", "chats"):
            c.reply(HTTPResponse.json(chatsJSON(app, provider: req.query["provider"], query: req.query["q"])))
        case ("POST", "chats") where parts.count == 3 && parts[2] == "open":
            openChat(req, c, app)
        case ("POST", "usage") where parts.count == 3 && parts[2] == "refresh":
            app.refreshUsage(); app.refreshRecent()
            c.reply(HTTPResponse.json(["ok": true]))
        case ("POST", "agents") where parts.count == 2:
            createAgent(req, c, app)
        case ("GET", "folders"):
            c.reply(HTTPResponse.json(["folders": folders(app)]))
        case (_, "agents") where parts.count >= 4:
            agentRoute(req, c, app, id: parts[2], action: parts[3])
        case ("POST", "devices") where parts.count == 3 && parts[2] == "forget-me":
            c.reply(HTTPResponse.json(["ok": true]))
            revoke(device)
        default:
            c.reply(HTTPResponse.error(404, "no such route"))
        }
    }

    private func agentRoute(_ req: HTTPRequest, _ c: Client, _ app: AppState, id: String, action: String) {
        guard let uuid = UUID(uuidString: id), let agent = app.store.agent(uuid) else {
            return c.reply(HTTPResponse.error(404, "no such agent"))
        }
        switch (req.method, action) {
        case ("GET", "stream"):
            let s = app.session(uuid)
            c.openStream()
            c.send(HTTPResponse.event("hello", jsonString(["cols": s.size.cols, "rows": s.size.rows, "agent": agentJSON(app, agent)])))
            c.send(HTTPResponse.event("reset", ""))
            let snap = s.ring.snapshot()
            stride(from: 0, to: snap.count, by: 48 * 1024).forEach { i in
                let part = snap[(snap.startIndex + i)..<min(snap.endIndex, snap.startIndex + i + 48 * 1024)]
                c.send(HTTPResponse.event("out", Data(part).base64EncodedString()))
            }
            var lastSize = s.size
            c.watch(session: s) { [weak c, weak s] out in
                guard let c = c else { return }
                switch out {
                case .reset:
                    let sz = s?.size ?? lastSize
                    c.send(HTTPResponse.event("reset", self.jsonString(["cols": sz.cols, "rows": sz.rows])))
                case .size(let cols, let rows):
                    lastSize = (cols, rows)
                    c.send(HTTPResponse.event("size", self.jsonString(["cols": cols, "rows": rows])))
                case .data(let d):
                    if let sz = s?.size, sz != lastSize {
                        lastSize = sz
                        c.send(HTTPResponse.event("size", self.jsonString(["cols": sz.cols, "rows": sz.rows])))
                    }
                    c.queueOutput(d)
                }
            }
            updateConnected()
        case ("POST", "start"):
            if !app.session(uuid).isRunning { app.start(agent) }
            c.reply(HTTPResponse.json(agentJSON(app, agent)))
        case ("POST", "stop"):
            app.stop(agent)
            c.reply(HTTPResponse.json(agentJSON(app, agent)))
        case ("POST", "restart"):
            app.restart(agent)
            c.reply(HTTPResponse.json(agentJSON(app, agent)))
        case ("POST", "size"):
            let s = app.session(uuid)
            let body = req.json() ?? [:]
            guard let cols = body["cols"] as? Int, let rows = body["rows"] as? Int else {
                return c.reply(HTTPResponse.error(400, "send {\"cols\": n, \"rows\": n}"))
            }
            if NSApp.isActive && app.isOnMacScreen(uuid) {
                return c.reply(HTTPResponse.json(["applied": false, "reason": "in use on the Mac", "cols": s.size.cols, "rows": s.size.rows]))
            }
            s.setPhoneSize(cols: cols, rows: rows)
            c.reply(HTTPResponse.json(["applied": s.phoneSize != nil, "cols": s.size.cols, "rows": s.size.rows]))
        case ("POST", "input"):
            let s = app.session(uuid)
            guard s.isRunning else { return c.reply(HTTPResponse.error(409, "agent is not running")) }
            guard let text = req.json()?["text"] as? String, !text.isEmpty, text.utf8.count <= 64 * 1024 else {
                return c.reply(HTTPResponse.error(400, "send {\"text\": \"...\"}"))
            }
            s.send(text)
            c.reply(HTTPResponse.json(["ok": true]))
        default:
            c.reply(HTTPResponse.error(404, "no such route"))
        }
    }

    private func createAgent(_ req: HTTPRequest, _ c: Client, _ app: AppState) {
        let body = req.json() ?? [:]
        guard let p = (body["provider"] as? String).flatMap(Provider.init(rawValue:)) else {
            return c.reply(HTTPResponse.error(400, "pick a tool"))
        }
        let folderIn = (body["folder"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let folder = Shell.normalize(folderIn.isEmpty ? "~" : folderIn)
        guard Resume.isDirectory(folder) else { return c.reply(HTTPResponse.error(400, "folder not found: \(Shell.abbreviate(folder))")) }
        let command = (body["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if p == .custom && command.isEmpty { return c.reply(HTTPResponse.error(400, "a custom agent needs a command")) }
        var name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "\((folder as NSString).lastPathComponent.lowercased())-\(p.tag)" }
        var a = Agent(name: app.store.uniqueName(String(name.prefix(40))), provider: p, folder: Shell.abbreviate(folder))
        a.customCommand = command
        guard app.isInstalled(a) else { return c.reply(HTTPResponse.error(400, "\(p.displayName) isn't installed on the Mac")) }
        let added = app.store.add(a)
        app.start(added)
        c.reply(HTTPResponse.json(agentJSON(app, added)))
    }

    /// Folders worth offering for a new agent: agents' folders, then recent chats', newest first.
    private func folders(_ app: AppState) -> [String] {
        var seen = Set<String>(), out: [String] = []
        let recent = Provider.allCases.flatMap { app.recent[$0] ?? [] }.sorted { $0.date > $1.date }.map(\.cwd)
        for f in app.agents.sorted(by: { $0.createdAt > $1.createdAt }).map(\.resolvedFolder) + recent {
            let n = Shell.normalize(f)
            guard !seen.contains(n), Resume.isDirectory(n), Self.isProjectFolder(n) else { continue }
            seen.insert(n); out.append(Shell.abbreviate(n))
            if out.count == 20 { break }
        }
        return out
    }

    /// Leave out the root, ~/Library, and hidden folders (tool caches like ~/.copilot/…).
    static func isProjectFolder(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        if path == "/" || path.hasPrefix(home + "/Library") { return false }
        let rel = path.hasPrefix(home) ? String(path.dropFirst(home.count)) : path
        return !rel.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    private func openChat(_ req: HTTPRequest, _ c: Client, _ app: AppState) {
        let body = req.json() ?? [:]
        guard let id = body["id"] as? String, let p = (body["provider"] as? String).flatMap(Provider.init(rawValue:)),
              let e = app.recent[p]?.first(where: { $0.id == id }) else {
            return c.reply(HTTPResponse.error(404, "no such chat"))
        }
        switch app.openPastResult(e, fork: body["fork"] as? Bool ?? false) {
        case .opened(let aid):
            c.reply(HTTPResponse.json(["agent": aid.uuidString]))
        case .openElsewhere(let w):
            c.reply(HTTPResponse.json(["error": "This chat is open in \(w). Open a copy instead?", "openElsewhere": w], status: 409))
        case .problem(let p):
            c.reply(HTTPResponse.error(409, p))
        }
    }

    // MARK: JSON

    func jsonString(_ o: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static let iso: ISO8601DateFormatter = ISO8601DateFormatter()
    private func date(_ d: Date?) -> Any { d.map { Self.iso.string(from: $0) } ?? NSNull() }

    func agentJSON(_ app: AppState, _ a: Agent) -> [String: Any] {
        let s = app.sessions[a.id]
        var state = "idle"; var exit: Any = NSNull()
        switch s?.state ?? .idle {
        case .idle: state = "idle"
        case .running: state = "running"
        case .exited(let c): state = "exited"; exit = c.map { Int($0) } ?? NSNull()
        }
        return ["id": a.id.uuidString, "name": a.name, "provider": a.provider.rawValue,
                "providerName": a.provider.displayName, "folder": a.folder, "model": a.model,
                "state": state, "exitCode": exit, "busy": s?.busy ?? false, "unseen": s?.unseen ?? false,
                "startedAt": date(s?.startedAt), "title": s?.title ?? "", "resumedFrom": s?.resumedFrom ?? NSNull(),
                "installed": app.isInstalled(a), "waiting": s?.waiting ?? false,
                "phoneSized": s?.phoneSize != nil] .merging(screenJSON(s)) { a, _ in a }
    }

    /// Preview line and approval choices read from the agent's screen.
    private func screenJSON(_ s: TerminalSession?) -> [String: Any] {
        guard let s = s, s.isRunning else { return ["preview": NSNull(), "options": []] }
        let lines = s.screenLines()
        return ["preview": ScreenText.preview(lines) ?? NSNull(),
                "options": ScreenText.options(lines).map { ["key": $0.key, "label": $0.label] }]
    }

    private func windowJSON(_ w: RateWindow?) -> Any {
        guard let w = w else { return NSNull() }
        return ["usedPercent": w.didReset ? 0 : w.usedPercent, "windowMinutes": w.windowMinutes, "resetsAt": date(w.resetsAt)]
    }

    func stateJSON(_ app: AppState) -> [String: Any] {
        let order = Provider.allCases
        let agents = app.agents.sorted { (order.firstIndex(of: $0.provider)!, $0.createdAt) < (order.firstIndex(of: $1.provider)!, $1.createdAt) }
        let usage: [[String: Any]] = app.usage.map { u in
            ["provider": u.provider.rawValue, "providerName": u.provider.displayName, "available": u.available,
             "primary": windowJSON(u.primary), "secondary": windowJSON(u.secondary), "rateAsOf": date(u.rateAsOf),
             "tokensToday": u.tokensToday, "tokensWeek": u.tokensWeek, "sessionsWeek": u.sessionsWeek,
             "unit": u.unit, "note": u.note,
             "days": u.days.map { ["day": Self.iso.string(from: $0.day), "tokens": $0.tokens] }]
        }
        return ["host": Host.current().localizedName ?? "Mac", "agents": agents.map { agentJSON(app, $0) },
                "usage": usage, "running": app.runningCount]
    }

    func chatsJSON(_ app: AppState, provider: String?, query: String?) -> [String: Any] {
        let q = (query ?? "").lowercased()
        let open = Dictionary(app.sessions.compactMap { (k, s) in s.isRunning ? s.resumedFrom.map { ($0, k.uuidString) } : nil },
                              uniquingKeysWith: { a, _ in a })
        var list = Provider.allCases.filter { provider == nil || $0.rawValue == provider }.flatMap { app.recent[$0] ?? [] }
        if !q.isEmpty { list = list.filter { $0.title.lowercased().contains(q) || $0.cwd.lowercased().contains(q) } }
        list.sort { $0.date > $1.date }
        return ["chats": list.prefix(200).map { e -> [String: Any] in
            ["id": e.id, "provider": e.provider.rawValue, "title": e.title, "folder": Shell.abbreviate(e.cwd),
             "date": Self.iso.string(from: e.date), "openHere": open[e.id] ?? NSNull(),
             "openElsewhere": app.openElsewhere(e) ?? NSNull()]
        }]
    }

    // MARK: Static files (the phone page)

    static func staticFile(_ path: String) -> Data {
        let name = path == "/" ? "index.html" : String(path.dropFirst())
        let types = ["html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8",
                     "png": "image/png", "json": "application/manifest+json", "svg": "image/svg+xml"]
        guard !name.contains(".."), !name.contains("/"),
              let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "web"),
              let data = try? Data(contentsOf: url) else {
            return HTTPResponse.make(status: 404, contentType: "text/plain", body: Data("not found".utf8))
        }
        let ext = (name as NSString).pathExtension
        return HTTPResponse.make(contentType: types[ext] ?? "application/octet-stream", body: data,
                                 headers: ["Content-Security-Policy": "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'",
                                           "Referrer-Policy": "no-referrer"])
    }
}

/// One phone connection: plain request/response, or a long-lived event stream.
final class Client {
    let conn: NWConnection
    let remote: String
    var deviceID: String?
    var onRequest: ((HTTPRequest) -> Void)?
    var onClose: (() -> Void)?
    private(set) var isStream = false
    var wantsState = false
    var lastState = ""
    private(set) var lastWrite = Date()
    private var buffer = Data()
    private var closed = false
    private var inFlight = 0
    private var pendingOut = Data()
    private var watching: (TerminalSession, UUID)?
    var watchedSession: TerminalSession? { watching?.0 }

    static let maxInFlight = 8 * 1024 * 1024

    init(_ conn: NWConnection, remote: String) { self.conn = conn; self.remote = remote }

    func start() {
        conn.stateUpdateHandler = { [weak self] st in
            switch st {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        conn.start(queue: .main)
        receive()
        // Don't let half-open request connections linger.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            if let s = self, !s.isStream { s.close() }
        }
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, err in
            guard let self = self, !self.closed else { return }
            if let d = data { self.buffer.append(d) }
            if !self.isStream {
                switch HTTPRequest.parse(self.buffer) {
                case .complete(let req, _):
                    self.buffer.removeAll()
                    self.onRequest?(req)
                case .invalid:
                    self.reply(HTTPResponse.error(400, "bad request"))
                    return
                case .incomplete: break
                }
            }
            if done || err != nil { self.finish(); return }
            self.receive()
        }
    }

    func reply(_ d: Data, close: Bool = true) {
        send(d)
        if close {
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                self?.close()
            })
        }
    }

    func openStream() {
        isStream = true
        send(HTTPResponse.eventStreamHead)
        send(Data("retry: 2000\n\n".utf8))
    }

    func send(_ d: Data) {
        guard !closed else { return }
        if inFlight > Self.maxInFlight { close(); return }   // phone isn't keeping up
        inFlight += d.count
        lastWrite = Date()
        conn.send(content: d, completion: .contentProcessed { [weak self] err in
            guard let self = self else { return }
            self.inFlight -= d.count
            if err != nil { self.close() }
        })
    }

    func watch(session s: TerminalSession, _ f: @escaping (TerminalSession.Output) -> Void) {
        cleanup()
        watching = (s, s.addListener(f))
    }

    /// Coalesce terminal output into ~30 ms batches.
    func queueOutput(_ d: Data) {
        let first = pendingOut.isEmpty
        pendingOut.append(d)
        guard first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self = self, !self.pendingOut.isEmpty else { return }
            let out = self.pendingOut; self.pendingOut = Data()
            self.send(HTTPResponse.event("out", out.base64EncodedString()))
        }
    }

    func cleanup() {
        if let (s, k) = watching { s.removeListener(k) }
        watching = nil
    }

    func close() {
        guard !closed else { return }
        conn.cancel()
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        onClose?()          // first: it needs to know which agent this connection watched
        cleanup()
    }
}

/// Is Tailscale on this Mac, and what is the Mac called on it?
struct TailscaleInfo: Equatable {
    var installed: Bool
    var ip: String?
    var dnsName: String?

    var connected: Bool { ip != nil }

    static let appPath = "/Applications/Tailscale.app"

    static func detect(queryCLI: Bool = false) -> TailscaleInfo {
        let installed = FileManager.default.fileExists(atPath: appPath)
        var info = TailscaleInfo(installed: installed, ip: NetPolicy.tailscaleAddress(), dnsName: nil)
        if queryCLI, installed, info.ip != nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: appPath + "/Contents/MacOS/Tailscale")
            p.arguments = ["status", "--self", "--json"]
            let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
            if (try? p.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let me = j["Self"] as? [String: Any], let dns = me["DNSName"] as? String, !dns.isEmpty {
                    info.dnsName = dns.hasSuffix(".") ? String(dns.dropLast()) : dns
                }
            }
        }
        return info
    }
}
