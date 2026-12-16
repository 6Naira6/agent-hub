import AppKit
import Combine
import SwiftTerm

/// Terminal view that reports when the CLI prints something, so the UI can show activity.
final class HubTerminalView: LocalProcessTerminalView {
    var onOutput: ((ArraySlice<UInt8>) -> Void)?
    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        onOutput?(slice)
    }
    /// Keystrokes typed into the Mac terminal.
    var onInput: (() -> Void)?
    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        super.send(source: source, data: data)
        onInput?()
    }
}

/// One live (or finished) CLI process for an agent. Survives switching between agents.
final class TerminalSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    enum State: Equatable { case idle, running, exited(Int32?) }

    let agentID: UUID
    @Published private(set) var state: State = .idle
    @Published private(set) var title: String = ""
    @Published private(set) var startedAt: Date?
    @Published private(set) var generation = 0          // bumps when a new view replaces the old one
    @Published var busy = false                          // printed something in the last ~1.5 s
    @Published var unseen = false                        // printed while not on screen
    @Published private(set) var resumedFrom: String?
    /// How the current process was launched, so Restart can repeat it.
    private(set) var lastLaunch: (resume: String?, folder: String?, fork: Bool)?

    /// What remote viewers receive: raw terminal bytes, or "start over" when a new process launches.
    enum Output { case data(Data), reset, size(cols: Int, rows: Int) }
    private(set) var ring = ByteRing(capacity: 512 * 1024)
    private var listeners: [UUID: (Output) -> Void] = [:]

    /// Subscribe to live output (called on the main thread). Returns a key for `removeListener`.
    func addListener(_ f: @escaping (Output) -> Void) -> UUID { let k = UUID(); listeners[k] = f; return k }
    func removeListener(_ k: UUID) { listeners[k] = nil }

    /// Terminal size in cells, for remote viewers that render at the same width.
    var size: (cols: Int, rows: Int) {
        guard let t = view?.getTerminal() else { return (120, 36) }
        return (t.cols, t.rows)
    }

    private func broadcast(_ o: Output) {
        if case .data(let d) = o { ring.append(d) }
        if case .reset = o { ring = ByteRing(capacity: ring.capacity) }
        listeners.values.forEach { $0(o) }
    }

    /// Show a line of our own in the terminal (and to remote viewers).
    private func note(_ text: String) {
        view?.feed(text: text)
        broadcast(.data(Data(text.utf8)))
    }

    /// Waiting for the user: it printed something after the last input, then went quiet.
    @Published private(set) var waiting = false
    private(set) var lastInput: Date = .distantPast

    /// Set while a phone has the terminal sized to its screen.
    private(set) var phoneSize: (cols: Int, rows: Int)?

    /// The visible screen as plain text, top to bottom.
    func screenLines() -> [String] {
        guard let t = view?.getTerminal() else { return [] }
        // Cells the CLI skipped over (cursor moves) come back as NUL; they look like spaces.
        return (0..<t.rows).compactMap { t.getLine(row: $0)?.translateToString(trimRight: true).replacingOccurrences(of: "\u{0}", with: " ") }
    }

    /// Size the terminal (and the CLI's PTY) for a phone. The CLI redraws at the new size.
    func setPhoneSize(cols: Int, rows: Int) {
        guard let v = view, isRunning else { return }
        let c = min(300, max(40, cols)), r = min(120, max(10, rows))
        phoneSize = (c, r)
        let t = v.getTerminal()
        guard t.cols != c || t.rows != r else { return }
        t.resize(cols: c, rows: r)
        v.sizeChanged(source: t)
        v.needsDisplay = true
        broadcast(.size(cols: c, rows: r))
    }

    /// Give the terminal back its Mac window size.
    func restoreMacSize() {
        guard phoneSize != nil else { return }
        phoneSize = nil
        guard let v = view else { return }
        let f = v.frame
        v.frame = f                       // recomputes cols/rows from the view's frame
        v.needsDisplay = true
        let t = v.getTerminal()
        broadcast(.size(cols: t.cols, rows: t.rows))
    }

    private(set) var view: HubTerminalView?
    private(set) var lastOutput: Date = .distantPast
    var isVisible: () -> Bool = { false }

    init(agentID: UUID) { self.agentID = agentID }

    /// Secret handed to this launch's shell, so `agenthub` calls can prove which agent they come from.
    private(set) var hubKey = ""

    var isRunning: Bool { state == .running }

    func start(_ agent: Agent, resume: String? = nil, folder: String? = nil, fork: Bool = false) {
        stop()
        lastLaunch = (resume, folder, fork)
        let v = HubTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        TerminalSession.style(v, accentHex: Theme.accentHex(agent.provider))
        v.processDelegate = self
        v.onOutput = { [weak self] slice in
            self?.noteOutput()
            self?.broadcast(.data(Data(slice)))
        }
        v.onInput = { [weak self] in self?.lastInput = Date() }
        lastInput = .distantPast
        phoneSize = nil
        view = v
        title = ""
        resumedFrom = resume
        startedAt = Date()
        generation += 1
        state = .running
        broadcast(.reset)
        v.startProcess(executable: "/bin/zsh",
                       args: ["-lic", agent.launchScript(resume: resume, folder: folder, fork: fork)],
                       environment: Shell.childEnvironment(extra: hubEnvironment()),
                       execName: "zsh")
        if !v.process.running {
            note("\r\n\u{1b}[31magent-hub: could not start the process.\u{1b}[0m\r\n")
            state = .exited(nil)
        }
    }

    private func hubEnvironment() -> [String: String] {
        var b = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        hubKey = b.map { String(format: "%02x", $0) }.joined()
        var env = ["AGENTHUB_AGENT": agentID.uuidString, "AGENTHUB_KEY": hubKey, "AGENTHUB_SOCK": HubSocket.path, "AGENTHUB_SPOOL": HubSocket.spoolPath]
        if let bin = Bundle.main.resourceURL?.appendingPathComponent("bin").path {
            env["AGENTHUB_BIN"] = bin
        }
        return env
    }

    /// Type a message and press Enter, the way a person would (pasted, then Return a moment later).
    func submit(_ text: String) {
        guard isRunning, let v = view else { return }
        lastInput = Date()
        let body = text.replacingOccurrences(of: "\r\n", with: "\n")
        if v.getTerminal().bracketedPasteMode {
            v.send(txt: "\u{1b}[200~" + body + "\u{1b}[201~")
        } else {
            v.send(txt: body.replacingOccurrences(of: "\n", with: " "))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self = self, self.isRunning, self.view === v else { return }
            self.lastInput = Date()
            v.send(txt: "\r")
        }
    }

    /// Calls `ready` once the CLI has printed something and then been quiet for `quiet` seconds
    /// (or after `limit` seconds anyway). `ready(false)` if it stops running first.
    /// Never while the screen shows a numbered question (folder trust, permission): typing would answer it.
    /// `promptLimit` is how long to wait for the person to answer such a question.
    func whenSettled(quiet: TimeInterval = 3, limit: TimeInterval = 60, promptLimit: TimeInterval = 600, _ ready: @escaping (Bool) -> Void) {
        let start = Date()
        func check() {
            guard isRunning else { return ready(false) }
            let now = Date()
            let settled = (lastOutput != .distantPast && now.timeIntervalSince(lastOutput) >= quiet) || now.timeIntervalSince(start) > limit
            if settled {
                if !showsQuestion { return ready(true) }
                if now.timeIntervalSince(start) > promptLimit { return ready(false) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: check)
        }
        check()
    }

    /// The CLI is asking a numbered question right now.
    var showsQuestion: Bool { ScreenText.isAsking(screenLines()) }

    /// Ask the CLI to quit (SIGTERM; the shell exec'd into it, so this hits the CLI itself).
    func stop() {
        guard let v = view, v.process?.running == true else { return }
        v.process.terminate()
        let pid = v.process.shellPid
        // Escalate if it ignores SIGTERM.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if v.process?.running == true, v.process.shellPid == pid { kill(pid, SIGKILL) }
        }
    }

    /// PID of the running CLI (the shell exec'd into it), if any.
    var pid: Int32? { view?.process?.running == true ? view?.process.shellPid : nil }

    /// Send text as if typed (used by the quick-command bar).
    func send(_ text: String) {
        guard isRunning, let v = view else { return }
        lastInput = Date()
        v.send(txt: text)
    }

    private func noteOutput() {
        lastOutput = Date()
        DispatchQueue.main.async {
            if !self.busy { self.busy = true }
            if !self.isVisible() && !self.unseen { self.unseen = true }
        }
    }

    /// Called about once a second by the app to settle the busy flag.
    func tick(now: Date) {
        let b = isRunning && now.timeIntervalSince(lastOutput) < 1.5
        if b != busy { busy = b }
        let w = isRunning && !b && lastInput != .distantPast && lastOutput > lastInput && now.timeIntervalSince(lastOutput) > 3
        if w != waiting { waiting = w }
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        DispatchQueue.main.async { self.title = title }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        // SwiftTerm reports the raw wait() status; decode it to the familiar exit code.
        let decoded: Int32? = exitCode.map { st in (st & 0x7F) == 0 ? (st >> 8) & 0xFF : 128 + (st & 0x7F) }
        DispatchQueue.main.async {
            guard source === self.view else { return }   // an old view from before a restart
            let exitCode = decoded
            self.state = .exited(exitCode)
            self.busy = false
            self.waiting = false
            self.phoneSize = nil
            let code = exitCode.map { "\($0)" } ?? "signal"
            self.note("\r\n\u{1b}[2m── process exited (\(code)) · ⌘R to restart ──\u{1b}[0m\r\n")
        }
    }

    // MARK: Styling

    static func style(_ v: TerminalView, accentHex: UInt32) {
        v.font = Theme.terminalFont
        v.nativeBackgroundColor = NSColor(hex: Theme.bgHex)
        v.nativeForegroundColor = NSColor(hex: 0xD7DEE8)
        v.caretColor = NSColor(hex: accentHex)
        v.selectedTextBackgroundColor = NSColor(hex: accentHex, alpha: 0.28)
        v.optionAsMetaKey = false
        v.installColors(Theme.ansi.map {
            SwiftTerm.Color(red: UInt16(($0 >> 16) & 0xFF) * 257,
                            green: UInt16(($0 >> 8) & 0xFF) * 257,
                            blue: UInt16($0 & 0xFF) * 257)
        })
    }
}
