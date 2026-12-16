import AppKit

/// Team behaviour behind the Flow tab and the `agenthub` command.
extension AppState {
    /// Claude asks before every shell command; in a team, let it run `agenthub` without asking
    /// (it only talks to Agent Hub). Not saved: the agent's own settings stay as they are.
    func withTeamTools(_ a: Agent) -> Agent {
        guard a.provider == .claude, flows.isInTeam(a.id), !a.extraArgs.contains("agenthub") else { return a }
        var b = a
        b.extraArgs = [a.extraArgs, "--allowedTools 'Bash(agenthub:*)'"].filter { !$0.isEmpty }.joined(separator: " ")
        return b
    }

    func existingSession(_ id: UUID) -> TerminalSession? { sessions[id] }

    func statusWord(_ id: UUID) -> String {
        guard let s = sessions[id] else { return "stopped" }
        switch s.state {
        case .idle: return "stopped"
        case .exited: return "exited"
        case .running: return s.busy ? "working" : s.waiting ? "waiting" : "idle"
        }
    }

    /// Types a task into `sub`, starting it first if needed, once its screen has settled.
    func deliver(task: String, to sub: Agent, _ done: @escaping (String?) -> Void) {
        let s = session(sub.id)
        if !s.isRunning {
            guard isInstalled(sub) else { return done("\(sub.provider.displayName) is not installed") }
            start(sub)
        }
        s.whenSettled(quiet: 2.5, limit: 60, promptLimit: HubSocket.askTimeout - 5) { ok in
            guard ok else {
                return done(s.isRunning ? "\(sub.name) is waiting for an answer on its screen (e.g. a trust or permission question); open it in Agent Hub" : "\(sub.name) stopped running")
            }
            s.submit(task)
            done(nil)
        }
    }

    /// The note typed into a lead so it knows its team and how to reach it.
    func briefing(for lead: Agent) -> String? {
        let subs = flows.subagents(of: lead.id).compactMap { store.agent($0) }
        guard !subs.isEmpty else { return nil }
        let team = subs.map { "\($0.name) (\($0.provider.displayName), folder \(Shell.abbreviate($0.resolvedFolder)))" }.joined(separator: "; ")
        return """
        [Agent Hub] You are the lead of a team. Your subagents: \(team). \
        Delegate with these shell commands: `agenthub list` (team and status), \
        `agenthub ask <name> "<task>"` (sends the task, waits up to 5 minutes and prints the answer; give the command a long timeout), \
        `agenthub inbox` (answers that arrived later), `agenthub read <name>` (its current screen). \
        Each subagent only knows what you put in the task, so make tasks self-contained. \
        Don't start anything yet: just reply "ready" and wait for my instructions.
        """
    }

    /// Start from the Flow tab: leads get the briefing once they're ready.
    func startFromFlow(_ a: Agent) {
        let s = session(a.id)
        guard !s.isRunning else { return }
        start(a)
        guard let note = briefing(for: a) else { return }
        s.whenSettled(quiet: 3, limit: 45, promptLimit: 900) { ok in if ok { s.submit(note) } }
    }

    func startTeam(_ f: Flow) {
        var order = f.roots()
        for r in f.roots() { order += f.descendants(of: r) }
        var seen = Set<UUID>()
        for id in order where seen.insert(id).inserted {
            if let a = store.agent(id), isInstalled(a) { startFromFlow(a) }
        }
    }

    func stopTeam(_ f: Flow) { f.nodes.forEach { sessions[$0.agent]?.stop() } }

    func openFlow() { showFlow = true; if flowID == nil || flows.flow(flowID) == nil { flowID = flows.flows.first?.id } }

    func openTerminal(_ id: UUID) { select(id); pane = .terminal }
}
