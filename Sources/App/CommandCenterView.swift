import SwiftUI
import AppKit

struct CommandCenterView: View {
    @EnvironmentObject var state: AppState
    let agent: Agent

    var body: some View {
        let session = state.session(agent.id)
        VStack(spacing: 0) {
            AgentHeader(agent: agent, session: session)
            PaneTabs(agent: agent, session: session)
            Rectangle().fill(Theme.line).frame(height: 1)
            ZStack {
                switch state.pane {
                case .terminal: TerminalPane(agent: agent, session: session)
                case .history: HistoryView(agent: agent)
                case .usage: UsageView(focus: agent.provider)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: Header

struct AgentHeader: View {
    @EnvironmentObject var state: AppState
    let agent: Agent
    @ObservedObject var session: TerminalSession

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.accent(agent.provider)).frame(width: 4, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(agent.name).font(Theme.mono(16, .semibold)).foregroundColor(Theme.text)
                    StatusPill(session: session, provider: agent.provider, now: state.now)
                }
                HStack(spacing: 0) {
                    Text(agent.provider.tag).foregroundColor(Theme.accent(agent.provider))
                    Text("  ·  ").foregroundColor(Theme.faint)
                    Text(Shell.abbreviate(agent.resolvedFolder)).foregroundColor(Theme.dim)
                        .lineLimit(1).truncationMode(.middle)
                    Text("  ·  ").foregroundColor(Theme.faint)
                    Text(agent.model.isEmpty ? "default model" : agent.model).foregroundColor(Theme.dim)
                }
                .font(Theme.mono(11))
            }
            Spacer()
            HStack(spacing: 6) {
                if session.isRunning {
                    IconButton(symbol: "arrow.clockwise", help: "Restart  ⌘R") { state.restart(agent) }
                    IconButton(symbol: "stop.fill", help: "Stop  ⌘.", tint: Theme.red) { state.stop(agent) }
                } else {
                    IconButton(symbol: "play.fill", help: "Start  ⌘R", tint: Theme.green) { state.start(agent) }
                }
                IconButton(symbol: "folder", help: "Reveal folder in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: agent.resolvedFolder)])
                }
                IconButton(symbol: "slider.horizontal.3", help: "Edit agent  ⌥⌘,") { state.sheet = .edit(agent) }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 34)  // clear of the window's title-bar strip
        .padding(.bottom, 14)
        .background(Theme.bg)
    }
}

struct StatusPill: View {
    @ObservedObject var session: TerminalSession
    let provider: Provider
    let now: Date

    var body: some View {
        let (label, color): (String, Color) = {
            switch session.state {
            case .idle: return ("IDLE", Theme.faint)
            case .running:
                let up = session.startedAt.map { " " + Fmt.duration(now.timeIntervalSince($0)) } ?? ""
                return (session.busy ? "WORKING\(up)" : "READY\(up)", session.busy ? Theme.accent(provider) : Theme.green)
            case .exited(let c): return ("EXITED \(c.map(String.init) ?? "sig")", c == 0 ? Theme.dim : Theme.red)
            }
        }()
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(Theme.mono(9.5, .bold)).kerning(0.8).foregroundColor(color)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var tint: Color = Theme.text
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(hover ? tint : tint.opacity(0.75))
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Theme.hover : Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

// MARK: Tabs

struct PaneTabs: View {
    @EnvironmentObject var state: AppState
    let agent: Agent
    @ObservedObject var session: TerminalSession

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(Pane.allCases.enumerated()), id: \.element) { i, p in
                let on = state.pane == p
                Button { state.pane = p } label: {
                    HStack(spacing: 6) {
                        Text("\(i + 1)").foregroundColor(on ? Theme.accent(agent.provider) : Theme.faint)
                        Text(p.rawValue).foregroundColor(on ? Theme.text : Theme.dim)
                        if p == .history, let n = state.history[agent.id]?.count, n > 0 {
                            Text("\(n)").foregroundColor(Theme.faint)
                        }
                    }
                    .font(Theme.mono(11.5, on ? .semibold : .regular))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(on ? Theme.raised : Color.clear)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(on ? Theme.accent(agent.provider) : .clear).frame(height: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("⇧⌘\(p.key.uppercased())")
            }
            Spacer()
            if !session.title.isEmpty {
                Text(session.title).font(Theme.mono(11)).foregroundColor(Theme.faint).lineLimit(1).truncationMode(.tail)
                    .padding(.trailing, 16)
            } else if let r = session.resumedFrom {
                Text("resumed " + String(r.prefix(8))).font(Theme.mono(11)).foregroundColor(Theme.faint).padding(.trailing, 16)
            }
        }
        .padding(.leading, 12)
        .background(Theme.bg)
    }
}

// MARK: Terminal pane

struct TerminalPane: View {
    @EnvironmentObject var state: AppState
    let agent: Agent
    @ObservedObject var session: TerminalSession

    var body: some View {
        ZStack {
            Theme.bg
            if session.view != nil {
                TerminalHost(session: session, generation: session.generation)
                    .padding(.leading, 14).padding(.top, 8).padding(.bottom, 4)
            } else {
                StartScreen(agent: agent)
            }
        }
    }
}

/// Hosts the session's persistent terminal NSView inside SwiftUI.
struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession
    let generation: Int

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard let tv = session.view else { return }
        if tv.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            tv.removeFromSuperview()
            tv.frame = container.bounds
            tv.autoresizingMask = [.width, .height]
            container.addSubview(tv)
        }
        DispatchQueue.main.async {
            if let w = container.window, w.firstResponder !== tv, !(w.firstResponder is NSTextView) {
                w.makeFirstResponder(tv)
            }
        }
    }
}

struct StartScreen: View {
    @EnvironmentObject var state: AppState
    let agent: Agent

    var body: some View {
        let installed = state.isInstalled(agent)
        let last = state.history[agent.id]?.first
        VStack(alignment: .leading, spacing: 18) {
            Text(banner(agent.provider))
                .font(Theme.mono(11, .bold))
                .foregroundColor(Theme.accent(agent.provider))
                .fixedSize()
            VStack(alignment: .leading, spacing: 6) {
                Text("# \(agent.name)").foregroundColor(Theme.text)
                (Text("$ ").foregroundColor(Theme.accent(agent.provider))
                 + Text("cd \(Shell.abbreviate(agent.resolvedFolder)) && \(agent.command())").foregroundColor(Theme.dim))
                    .textSelection(.enabled)
                if !installed {
                    Text("✗ `\(agent.provider.binary)` was not found on your PATH — install: \(agent.provider.installHint)")
                        .foregroundColor(Theme.red)
                }
                if !FileManager.default.fileExists(atPath: agent.resolvedFolder) {
                    Text("✗ folder does not exist: \(agent.resolvedFolder)").foregroundColor(Theme.red)
                }
            }
            .font(Theme.mono(12.5))
            HStack(spacing: 10) {
                ActionChip(label: "start", key: "⌘R", primary: true, accent: Theme.accent(agent.provider)) { state.start(agent) }
                if let last = last {
                    ActionChip(label: "resume “" + String(last.title.prefix(32)) + "”", key: nil, accent: Theme.accent(agent.provider)) {
                        state.resume(agent, last)
                    }
                }
                if agent.provider.supportsHistory {
                    ActionChip(label: "history", key: "⇧⌘H", accent: Theme.accent(agent.provider)) { state.pane = .history }
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { if state.history[agent.id] == nil { state.loadHistory(agent) } }
    }

    private func banner(_ p: Provider) -> String {
        let word = p.tag.uppercased()
        // Box-drawn banner sized to the provider name.
        let inner = "  ▓▒░  \(word)  ░▒▓  "
        let bar = String(repeating: "━", count: inner.count)
        return "┏\(bar)┓\n┃\(inner)┃\n┗\(bar)┛"
    }
}

struct ActionChip: View {
    let label: String
    let key: String?
    var primary = false
    let accent: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label).foregroundColor(primary ? Theme.bg : Theme.text)
                if let k = key { Text(k).foregroundColor(primary ? Theme.bg.opacity(0.6) : Theme.faint) }
            }
            .font(Theme.mono(12, .semibold))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(primary ? accent.opacity(hover ? 1 : 0.9) : (hover ? Theme.hover : Theme.raised)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(primary ? Color.clear : Theme.line))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: Welcome (no agents)

struct WelcomeView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Color.clear.frame(height: 20)
            Text("""
             █▀█ █▀▀ █▀▀ █▄ █ ▀█▀   █ █ █ █ █▄▄
             █▀█ █▄█ ██▄ █ ▀█  █    █▀█ █▄█ █▄█
            """)
            .font(Theme.mono(14, .bold))
            .foregroundColor(Theme.accent(.codex))
            .fixedSize()
            Text("One window for all your coding agents. Pick one to set up:")
                .font(Theme.mono(13)).foregroundColor(Theme.dim)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Provider.allCases) { p in
                    Button { state.sheet = .new(p) } label: {
                        HStack(spacing: 12) {
                            Text("+").foregroundColor(Theme.accent(p))
                            Text(p.displayName).foregroundColor(Theme.text).frame(width: 140, alignment: .leading)
                            Text(p == .custom ? "any command-line tool" : p.binary).foregroundColor(Theme.faint)
                            Spacer()
                            if p != .custom && state.installedChecked {
                                Text(state.installed.contains(p.binary) ? "✓ installed" : "✗ not found")
                                    .foregroundColor(state.installed.contains(p.binary) ? Theme.green : Theme.red.opacity(0.8))
                            }
                        }
                        .font(Theme.mono(12.5))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(width: 520)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: Status bar

struct StatusBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            segment("agent-hub", fg: Theme.bg, bg: Theme.accent(.codex))
            segment("\(state.runningCount) running · \(state.busyCount) working", fg: Theme.text, bg: Theme.raised)
            if let c = state.usage(for: .codex), let p = c.primary {
                segment("codex 5h \(Int(p.usedPercent.rounded()))%" + (c.secondary.map { " · wk \(Int($0.usedPercent.rounded()))%" } ?? ""),
                        fg: Theme.meterColor(max(p.usedPercent, c.secondary?.usedPercent ?? 0)), bg: Theme.panel)
            }
            if let cl = state.usage(for: .claude), cl.available {
                segment("claude \(Fmt.tokens(cl.tokensToday)) today", fg: Theme.accent(.claude), bg: Theme.panel)
            }
            Spacer()
            RemoteSegment(remote: state.remote)
            if let a = state.selected, !state.showRemote, !state.showLibrary, !state.showFlow {
                segment(Shell.abbreviate(a.resolvedFolder), fg: Theme.faint, bg: .clear)
            }
            segment(Fmt.clock.string(from: state.now), fg: Theme.dim, bg: Theme.raised)
        }
        .font(Theme.mono(10.5, .medium))
        .frame(height: 22)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func segment(_ s: String, fg: Color, bg: Color) -> some View {
        Text(s).foregroundColor(fg).lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxHeight: .infinity)
            .background(bg)
    }
}

/// Status-bar hint that phones can connect.
struct RemoteSegment: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var remote: RemoteServer
    var body: some View {
        if remote.status == .listening {
            Button { state.openRemote() } label: {
                Text(remote.connectedDevices.isEmpty ? "◉ remote on" : "◉ \(remote.connectedDevices.count) phone\(remote.connectedDevices.count == 1 ? "" : "s")")
                    .foregroundColor(Theme.green).padding(.horizontal, 10).frame(maxHeight: .infinity)
            }
            .buttonStyle(.plain)
        }
    }
}
