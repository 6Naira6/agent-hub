import SwiftUI
import Combine

enum Pane: String, CaseIterable, Identifiable {
    case terminal, history, usage
    var id: String { rawValue }
    var key: String {
        switch self { case .terminal: return "t"; case .history: return "h"; case .usage: return "u" }
    }
}

/// Everything the window shows. One instance for the app.
final class AppState: ObservableObject {
    let store: AgentStore
    @Published var selectedID: UUID? { didSet { selectionChanged() } }
    @Published var pane: Pane = .terminal { didSet { selectionChanged() } }
    @Published var filter = ""
    @Published var renamingID: UUID?
    @Published var sheet: SheetKind?
    @Published var installed: Set<String> = []
    @Published var installedChecked = false

    @Published var usage: [ProviderUsage] = []
    @Published var usageUpdated: Date?
    @Published var usageLoading = false

    @Published var history: [UUID: [HistoryEntry]] = [:]
    @Published var historyAllFolders = false
    @Published var historyLoading = false

    @Published var now = Date()

    /// Main area: a selected agent, or the all-chats library.
    @Published var showLibrary = false { didSet { if showLibrary { showRemote = false; showFlow = false } } }
    @Published var showRemote = false { didSet { if showRemote { showLibrary = false; showFlow = false } } }
    @Published var showFlow = false { didSet { if showFlow { showLibrary = false; showRemote = false } } }
    @Published var flowID: UUID?
    let flows = FlowStore()
    let broker = Broker()
    lazy var hubSocket = HubSocket(app: self)
    @Published var libraryProvider: Provider? = nil
    /// Past sessions per provider across all folders, newest first.
    @Published var recent: [Provider: [HistoryEntry]] = [:]
    @Published var recentLoading = false
    private var recentUpdated = Date.distantPast
    static let recentPerProvider = 3
    /// Claude chats currently open in another program (session id → who has it).
    @Published var liveElsewhere: [String: LiveSessions.Info] = [:]
    /// A past chat waiting for the user to confirm (it's open elsewhere).
    @Published var pendingPast: HistoryEntry?
    /// A past chat that can't be resumed, with the reason.
    @Published var resumeProblem: String?

    private(set) var sessions: [UUID: TerminalSession] = [:]
    lazy var remote = RemoteServer(app: self)
    private var bag = Set<AnyCancellable>()
    private var timer: AnyCancellable?

    enum SheetKind: Identifiable {
        case new(Provider?)
        case edit(Agent)
        var id: String {
            switch self { case .new(let p): return "new-\(p?.rawValue ?? "")"; case .edit(let a): return "edit-\(a.id)" }
        }
    }

    init(store: AgentStore = AgentStore()) {
        self.store = store
        store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        flows.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        flows.prune(keeping: Set(store.agents.map(\.id)))
        flowID = flows.flows.first?.id
        selectedID = UserDefaults.standard.string(forKey: "selected").flatMap(UUID.init) ?? store.agents.first?.id
        if store.agent(selectedID) == nil { selectedID = store.agents.first?.id }

        timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] t in
            guard let self = self else { return }
            self.now = t
            self.sessions.values.forEach { $0.tick(now: t) }
            self.reclaimFromPhones()
            if let u = self.usageUpdated, t.timeIntervalSince(u) > 90, !self.usageLoading { self.refreshUsage() }
            if t.timeIntervalSince(self.recentUpdated) > 120, !self.recentLoading { self.refreshRecent() }
        }
        let env = ProcessInfo.processInfo.environment
        if let p = env["AGENTHUB_PANE"].flatMap(Pane.init(rawValue:)) { pane = p }
        if env["AGENTHUB_PANE"] == "library" { showLibrary = true }
        if env["AGENTHUB_PANE"] == "remote" { showRemote = true }
        if env["AGENTHUB_PANE"] == "flow" { showFlow = true }
        hubSocket.start()
        hubSocket.startSpool()
        checkInstalled()
        refreshUsage()
        refreshRecent()
        for a in store.agents where a.autoStart { start(a) }
        DispatchQueue.main.async { self.remote.restoreOnLaunch() }
    }

    // MARK: Agents

    var agents: [Agent] { store.agents }
    var selected: Agent? { store.agent(selectedID) }

    func agents(of p: Provider) -> [Agent] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return store.agents.filter { $0.provider == p && (q.isEmpty || $0.name.lowercased().contains(q) || $0.folder.lowercased().contains(q)) }
    }

    func session(_ id: UUID) -> TerminalSession {
        if let s = sessions[id] { return s }
        let s = TerminalSession(agentID: id)
        s.isVisible = { [weak self, weak s] in self?.selectedID == s?.agentID && self?.pane == .terminal && NSApp.isActive }
        s.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }.store(in: &bag)
        sessions[id] = s
        return s
    }

    var runningCount: Int { sessions.values.filter(\.isRunning).count }
    var busyCount: Int { sessions.values.filter(\.busy).count }

    func select(_ id: UUID?) {
        if id != nil { showLibrary = false; showRemote = false; showFlow = false }
        selectedID = id
        if let id = id { UserDefaults.standard.set(id.uuidString, forKey: "selected") }
    }

    func select(index: Int) {
        let ordered = Provider.allCases.flatMap { agents(of: $0) }
        if ordered.indices.contains(index) { select(ordered[index].id); pane = .terminal }
    }

    func selectNeighbor(_ offset: Int) {
        let ordered = Provider.allCases.flatMap { agents(of: $0) }
        guard !ordered.isEmpty else { return }
        let i = ordered.firstIndex { $0.id == selectedID } ?? 0
        select(ordered[(i + offset + ordered.count) % ordered.count].id)
    }

    /// This agent's terminal is what the Mac window is showing right now.
    func isOnMacScreen(_ id: UUID) -> Bool {
        guard selectedID == id, pane == .terminal, !showLibrary, !showRemote else { return false }
        return NSApp.windows.contains { ($0.identifier?.rawValue.hasPrefix("main") ?? false) && $0.isVisible && !$0.isMiniaturized }
    }

    /// When you use an agent on the Mac, it gets its full-size terminal back from a phone.
    func reclaimFromPhones() {
        guard NSApp.isActive else { return }
        for s in sessions.values where s.phoneSize != nil && isOnMacScreen(s.agentID) { s.restoreMacSize() }
    }

    private func selectionChanged() {
        DispatchQueue.main.async { self.reclaimFromPhones() }
        if let id = selectedID, pane == .terminal { sessions[id]?.unseen = false }
        if pane == .history, let a = selected { loadHistory(a) }
    }

    func start(_ a: Agent, resume: String? = nil, folder: String? = nil) {
        var a = a
        // The agent's folder was renamed (e.g. underscores → spaces): follow it.
        if !Resume.isDirectory(a.resolvedFolder), let renamed = Resume.renamedSibling(of: a.resolvedFolder) {
            a.folder = Shell.abbreviate(renamed)
            store.update(a)
        }
        session(a.id).start(withTeamTools(a), resume: resume, folder: folder)
        if a.id == selectedID { pane = .terminal }
    }

    func stop(_ a: Agent) { sessions[a.id]?.stop() }

    /// Restart repeats the last launch, so a resumed chat stays the same chat.
    func restart(_ a: Agent) {
        let s = session(a.id)
        if let l = s.lastLaunch, l.resume != nil, !l.fork {
            s.start(withTeamTools(a), resume: l.resume, folder: l.folder)
        } else {
            s.start(withTeamTools(a))
        }
        if a.id == selectedID { pane = .terminal }
    }

    func toggle(_ a: Agent) {
        if session(a.id).isRunning { stop(a) } else { start(a) }
    }

    func create(_ a: Agent, startNow: Bool) {
        store.add(a)
        select(a.id)
        pane = .terminal
        if startNow { start(a) }
    }

    func save(_ a: Agent) { store.update(a) }

    func delete(_ a: Agent) {
        sessions[a.id]?.stop()
        sessions[a.id] = nil
        history[a.id] = nil
        let ordered = Provider.allCases.flatMap { agents(of: $0) }
        let i = ordered.firstIndex { $0.id == a.id }
        store.remove(a.id)
        flows.prune(keeping: Set(store.agents.map(\.id)))
        broker.forget(a.id)
        if selectedID == a.id {
            let rest = Provider.allCases.flatMap { agents(of: $0) }
            select(rest.isEmpty ? nil : rest[min(i ?? 0, rest.count - 1)].id)
        }
    }

    func duplicate(_ a: Agent) {
        if let d = store.duplicate(a.id) { select(d.id) }
    }

    func stopAll() { sessions.values.forEach { $0.stop() } }

    // MARK: Installed CLIs

    func checkInstalled() {
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Shell.installedBinaries(Provider.allCases.map(\.binary))
            DispatchQueue.main.async { self.installed = found; self.installedChecked = true }
        }
    }

    func isInstalled(_ a: Agent) -> Bool {
        if a.provider == .custom {
            return true
        }
        return !installedChecked || installed.contains(a.provider.binary)
    }

    // MARK: Usage & history

    func refreshUsage() {
        guard !usageLoading else { return }
        usageLoading = true
        DispatchQueue.global(qos: .utility).async {
            let u = UsageReader().all()
            DispatchQueue.main.async {
                self.usage = u
                self.usageUpdated = Date()
                self.usageLoading = false
            }
        }
    }

    func usage(for p: Provider) -> ProviderUsage? { usage.first { $0.provider == p } }

    func loadHistory(_ a: Agent) {
        guard a.provider.supportsHistory else { history[a.id] = []; return }
        historyLoading = true
        let all = historyAllFolders
        DispatchQueue.global(qos: .userInitiated).async {
            let list = HistoryReader().entries(for: a.provider, folder: all ? nil : a.resolvedFolder)
            DispatchQueue.main.async {
                self.history[a.id] = list
                self.historyLoading = false
            }
        }
    }

    func refreshRecent() {
        recentLoading = true
        recentUpdated = Date()
        DispatchQueue.global(qos: .utility).async {
            var out: [Provider: [HistoryEntry]] = [:]
            let reader = HistoryReader(limit: 300)
            for p in Provider.allCases where p.supportsHistory {
                out[p] = reader.entries(for: p, folder: nil)
            }
            let live = LiveSessions().claude()
            DispatchQueue.main.async {
                self.recent = out
                self.liveElsewhere = live
                self.recentLoading = false
            }
        }
    }

    /// Recent past sessions shown dimmed under a provider in the sidebar.
    func pastSessions(of p: Provider) -> [HistoryEntry] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let open = Set(sessions.values.filter(\.isRunning).compactMap(\.resumedFrom))
        let list = (recent[p] ?? []).filter {
            !open.contains($0.id) && (q.isEmpty || $0.title.lowercased().contains(q) || $0.cwd.lowercased().contains(q))
        }
        return Array(list.prefix(Self.recentPerProvider))
    }

    func openRemote() { showRemote = true }

    func openLibrary(_ p: Provider? = nil) {
        libraryProvider = p
        showLibrary = true
        if recent.isEmpty { refreshRecent() }
    }

    /// The program (other than Agent Hub) that has this chat open right now, if any.
    func openElsewhere(_ e: HistoryEntry) -> String? {
        guard e.provider == .claude, let info = liveElsewhere[e.id] else { return nil }
        let ours = Set(sessions.values.compactMap(\.pid))
        if ours.contains(info.pid) { return nil }
        switch info.entrypoint {
        case "claude-desktop": return "the Claude app"
        case "cli": return "a terminal"
        default: return info.entrypoint
        }
    }

    /// Resume a past chat: reuse an idle agent for that tool + folder, else add one named after the chat.
    func openPast(_ e: HistoryEntry, fork: Bool = false) {
        switch openPastResult(e, fork: fork) {
        case .opened(let id): select(id); pane = .terminal
        case .openElsewhere: pendingPast = e
        case .problem(let p): resumeProblem = p
        }
    }

    enum OpenPastResult { case opened(UUID), openElsewhere(String), problem(String) }

    /// Shared by the Mac UI and remote devices: no alerts, no selection change.
    func openPastResult(_ e: HistoryEntry, fork: Bool) -> OpenPastResult {
        // Already open here (e.g. a double-click): just switch to it.
        if let (id, _) = sessions.first(where: { $0.value.isRunning && $0.value.resumedFrom == e.id }) {
            return .opened(id)
        }
        if !fork, let where_ = openElsewhere(e) { return .openElsewhere(where_) }
        let plan = Resume.plan(provider: e.provider, cwd: e.cwd, fallback: NSHomeDirectory())
        if let problem = plan.problem { return .problem(problem) }
        let match = store.agents.first {
            $0.provider == e.provider && $0.resolvedFolder == plan.folder && !session($0.id).isRunning
        }
        let agent = match ?? store.add(Agent(name: store.uniqueName(Resume.agentName(fromTitle: e.title)),
                                             provider: e.provider, folder: Shell.abbreviate(plan.folder)))
        launch(agent, e, plan: plan, fork: fork)
        return .opened(agent.id)
    }

    /// Resume a chat inside a specific agent (from that agent's History tab).
    func resume(_ a: Agent, _ e: HistoryEntry, fork: Bool = false) {
        if !fork && openElsewhere(e) != nil { pendingPast = e; return }
        let plan = Resume.plan(provider: e.provider, cwd: e.cwd, fallback: a.resolvedFolder)
        if let problem = plan.problem { resumeProblem = problem; return }
        launch(a, e, plan: plan, fork: fork)
    }

    private func launch(_ a: Agent, _ e: HistoryEntry, plan: Resume.Plan, fork: Bool) {
        session(a.id).start(withTeamTools(a), resume: e.id, folder: plan.folder, fork: fork)
        if a.id == selectedID { pane = .terminal }
        // Forking writes a new chat; pick it up in the lists soon.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.refreshRecent() }
    }
}
