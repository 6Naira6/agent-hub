import SwiftUI
import AppKit

struct SidebarView: View {
    @EnvironmentObject var state: AppState
    @State private var collapsed: Set<Provider> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Room for the window's traffic lights.
            Color.clear.frame(height: 30)

            HStack(spacing: 6) {
                Text("◆").foregroundColor(Theme.accent(.codex))
                Text("agent").foregroundColor(Theme.text)
                + Text("·hub").foregroundColor(Theme.dim)
                Spacer()
                Text("\(state.runningCount)/\(state.agents.count) live")
                    .foregroundColor(Theme.faint)
            }
            .font(Theme.mono(13, .semibold))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            FilterField(text: $state.filter)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            VStack(spacing: 0) {
                ChatsButton()
                RemoteButton(remote: state.remote)
                FlowButton()
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Provider.allCases) { p in
                        providerSection(p)
                    }
                }
                .padding(.bottom, 12)
            }

            Rectangle().fill(Theme.line).frame(height: 1)
            MiniUsage()
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            Rectangle().fill(Theme.line).frame(height: 1)

            Button { state.sheet = .new(nil) } label: {
                HStack {
                    Text("+ new agent")
                    Spacer()
                    Text("⌘N").foregroundColor(Theme.faint)
                }
                .font(Theme.mono(12, .medium))
                .foregroundColor(Theme.text)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(12)
        }
        .background(Theme.panel)
    }

    @ViewBuilder
    private func providerSection(_ p: Provider) -> some View {
        let list = state.agents(of: p)
        let hideEmpty = p == .custom && list.isEmpty
        if !hideEmpty && !(list.isEmpty && !state.filter.isEmpty) {
            SectionHeader(provider: p, count: list.count, collapsed: collapsed.contains(p),
                          installed: !state.installedChecked || p == .custom || state.installed.contains(p.binary)) {
                if collapsed.contains(p) { collapsed.remove(p) } else { collapsed.insert(p) }
            } onAdd: {
                state.sheet = .new(p)
            }
            if !collapsed.contains(p) {
                ForEach(list) { a in
                    AgentRow(agent: a, session: state.session(a.id))
                }
                ForEach(state.pastSessions(of: p)) { e in
                    PastRow(entry: e)
                }
            }
        }
    }
}

struct FilterField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(">").foregroundColor(Theme.accent(.codex))
            TextField("", text: $text, prompt: Text("filter agents").foregroundColor(Theme.faint))
                .textFieldStyle(.plain)
                .focused($focused)
                .foregroundColor(Theme.text)
            if !text.isEmpty {
                Button { text = "" } label: { Text("×").foregroundColor(Theme.dim) }.buttonStyle(.plain)
            }
        }
        .font(Theme.mono(12))
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? Theme.faint : Theme.line))
    }
}

struct SectionHeader: View {
    let provider: Provider
    let count: Int
    let collapsed: Bool
    let installed: Bool
    let onToggle: () -> Void
    let onAdd: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Text(collapsed ? "▸" : "▾").foregroundColor(Theme.faint).frame(width: 8)
            Text(provider.displayName.uppercased())
                .foregroundColor(Theme.accent(provider))
                .kerning(1.2)
            if !installed {
                Text("not installed").foregroundColor(Theme.red.opacity(0.8))
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            Text("\(count)").foregroundColor(Theme.faint)
            Button(action: onAdd) {
                Text("+").font(Theme.mono(13, .bold))
                    .foregroundColor(hover ? Theme.accent(provider) : Theme.faint)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .help("New \(provider.displayName) agent")
        }
        .font(Theme.mono(10, .semibold))
        .padding(.horizontal, 14)
        .padding(.top, 12).padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .onHover { hover = $0 }
    }
}

struct StatusGlyph: View {
    @ObservedObject var session: TerminalSession
    let provider: Provider
    @State private var pulse = false

    var body: some View {
        ZStack {
            switch session.state {
            case .idle:
                Circle().stroke(Theme.faint, lineWidth: 1.2).frame(width: 7, height: 7)
            case .running:
                if session.busy {
                    Circle().fill(Theme.accent(provider).opacity(0.35)).frame(width: 13, height: 13)
                        .scaleEffect(pulse ? 1 : 0.5).opacity(pulse ? 0 : 1)
                        .animation(.easeOut(duration: 1).repeatForever(autoreverses: false), value: pulse)
                        .onAppear { pulse = true }
                        .onDisappear { pulse = false }
                }
                Circle().fill(session.busy ? Theme.accent(provider) : Theme.green).frame(width: 7, height: 7)
            case .exited(let code):
                Circle().fill(code == 0 ? Theme.faint : Theme.red).frame(width: 7, height: 7)
            }
        }
        .frame(width: 14, height: 14)
    }
}

struct AgentRow: View {
    @EnvironmentObject var state: AppState
    let agent: Agent
    @ObservedObject var session: TerminalSession
    @State private var hover = false
    @State private var draft = ""
    @FocusState private var renameFocused: Bool
    @State private var confirmDelete = false

    private var isSelected: Bool { state.selectedID == agent.id }

    var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(isSelected ? Theme.accent(agent.provider) : Color.clear)
                .frame(width: 2, height: 30)
            StatusGlyph(session: session, provider: agent.provider)
            VStack(alignment: .leading, spacing: 2) {
                if state.renamingID == agent.id {
                    TextField("", text: $draft)
                        .textFieldStyle(.plain)
                        .font(Theme.mono(12.5, .medium))
                        .foregroundColor(Theme.text)
                        .focused($renameFocused)
                        .onSubmit { commitRename() }
                        .onExitCommand { state.renamingID = nil }
                        .onAppear { draft = agent.name; renameFocused = true }
                } else {
                    Text(agent.name)
                        .font(Theme.mono(12.5, isSelected ? .semibold : .regular))
                        .foregroundColor(isSelected ? Theme.text : Theme.text.opacity(0.85))
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(Theme.mono(10))
                    .foregroundColor(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            if session.unseen {
                Circle().fill(Theme.accent(agent.provider)).frame(width: 5, height: 5).help("New output")
            }
            if let i = shortcutIndex, i < 9 {
                Text("⌘\(i + 1)").font(Theme.mono(10)).foregroundColor(Theme.faint.opacity(hover || isSelected ? 1 : 0))
            }
        }
        .padding(.trailing, 12)
        .frame(height: 40)
        .background(isSelected ? Theme.raised : hover ? Theme.hover.opacity(0.5) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) {   // double-click starts an idle agent; never stops a running one
            state.select(agent.id)
            if !session.isRunning { state.start(agent) }
        }
        .simultaneousGesture(TapGesture().onEnded { state.select(agent.id) })
        .contextMenu { menu }
        .alert("Delete “\(agent.name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { state.delete(agent) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the agent from Agent Hub\(session.isRunning ? " and stops it" : ""). Your project files and the CLI's own history are kept.")
        }
    }

    private var shortcutIndex: Int? {
        Provider.allCases.flatMap { state.agents(of: $0) }.firstIndex { $0.id == agent.id }
    }

    private var subtitle: String {
        let folder = (agent.resolvedFolder as NSString).lastPathComponent
        switch session.state {
        case .running:
            let up = session.startedAt.map { Fmt.duration(state.now.timeIntervalSince($0)) } ?? ""
            return "\(folder) · \(session.busy ? "working" : "ready") \(up)"
        case .exited(let c): return "\(folder) · exited\(c.map { " (\($0))" } ?? "")"
        case .idle: return "\(folder)\(agent.model.isEmpty ? "" : " · \(agent.model)")"
        }
    }

    private func commitRename() {
        state.store.rename(agent.id, to: draft)
        state.renamingID = nil
    }

    @ViewBuilder private var menu: some View {
        if session.isRunning {
            Button("Restart") { state.restart(agent) }
            Button("Stop") { state.stop(agent) }
        } else {
            Button("Start") { state.select(agent.id); state.start(agent) }
        }
        Divider()
        Group {
            Button("Rename") { state.select(agent.id); state.renamingID = agent.id }
            Button("Edit…") { state.sheet = .edit(agent) }
            Button("Duplicate") { state.duplicate(agent) }
            Button("Move Up") { state.store.move(agent.id, by: -1) }
            Button("Move Down") { state.store.move(agent.id, by: 1) }
        }
        Divider()
        Button("History") { state.select(agent.id); state.pane = .history }
        Button("Reveal Folder in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: agent.resolvedFolder)])
        }
        Button("Copy Launch Command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(agent.launchScript(), forType: .string)
        }
        Divider()
        Button("Delete…", role: .destructive) { confirmDelete = true }
    }
}

struct MiniUsage: View {
    @EnvironmentObject var state: AppState
    @AppStorage("miniUsageProvider") private var picked = Provider.codex.rawValue

    private let tabs: [Provider] = [.codex, .claude, .antigravity, .copilot]
    private var current: Provider { Provider(rawValue: picked) ?? .codex }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text("USAGE").kerning(1.2).foregroundColor(Theme.faint)
                Spacer()
                Button { jumpToUsage() } label: {
                    Text("details ›").foregroundColor(Theme.dim)
                }
                .buttonStyle(.plain)
            }
            .font(Theme.mono(10, .semibold))

            // Switch which tool the meter shows.
            HStack(spacing: 4) {
                ForEach(tabs) { p in
                    let on = p == current
                    Button { picked = p.rawValue } label: {
                        Text(p.tag)
                            .font(Theme.mono(10, on ? .bold : .regular))
                            .foregroundColor(on ? Theme.bg : Theme.dim)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 2).padding(.vertical, 3)
                            .frame(maxWidth: .infinity)
                            .background(RoundedRectangle(cornerRadius: 4).fill(on ? Theme.accent(p) : Theme.raised))
                    }
                    .buttonStyle(.plain)
                }
            }

            Group {
                if let u = state.usage(for: current) {
                    content(u)
                } else {
                    Text(state.usageLoading ? "reading logs…" : "no data").foregroundColor(Theme.faint)
                }
            }
            .font(Theme.mono(10.5))
            .frame(minHeight: 58, alignment: .top)
        }
    }

    /// "details" should keep the current agent if there is one.
    private func jumpToUsage() {
        state.showLibrary = false
        state.showRemote = false
        state.showFlow = false
        if state.selectedID == nil, let first = state.agents.first { state.select(first.id) }
        state.pane = .usage
    }

    @ViewBuilder
    private func content(_ u: ProviderUsage) -> some View {
        if !u.available {
            Text("no local data").foregroundColor(Theme.faint)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if let p = u.primary { MiniMeter(label: "5h", pct: p.usedPercent) }
                if let s = u.secondary { MiniMeter(label: "week", pct: s.usedPercent) }
                HStack(alignment: .bottom) {
                    if u.unit == "tokens" {
                        Text("\(Fmt.tokens(u.tokensToday))").foregroundColor(Theme.text)
                        + Text(" today").foregroundColor(Theme.faint)
                    } else {
                        Text("\(u.sessionsWeek)").foregroundColor(Theme.text)
                        + Text(" \(u.unit) 7d").foregroundColor(Theme.faint)
                    }
                    Spacer()
                    MiniBars(days: u.days, accent: Theme.accent(u.provider))
                }
            }
        }
    }
}

/// Tiny 7-day sparkline.
struct MiniBars: View {
    let days: [DayTokens]
    let accent: Color

    var body: some View {
        let peak = max(days.map(\.tokens).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i == days.count - 1 ? accent : accent.opacity(0.4))
                    .frame(width: 6, height: max(2, CGFloat(d.tokens) / CGFloat(peak) * 22))
            }
        }
        .frame(height: 22, alignment: .bottom)
    }
}

struct ChatsButton: View {
    @EnvironmentObject var state: AppState
    @State private var hover = false

    var body: some View {
        let count = state.recent.values.reduce(0) { $0 + $1.count }
        Button { state.openLibrary() } label: {
            HStack(spacing: 8) {
                Rectangle().fill(state.showLibrary ? Theme.text : .clear).frame(width: 2, height: 22)
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 11)).foregroundColor(Theme.dim)
                Text("chats").font(Theme.mono(12.5, state.showLibrary ? .semibold : .regular)).foregroundColor(Theme.text)
                Spacer()
                Text(state.recentLoading && count == 0 ? "…" : "\(count)").font(Theme.mono(10.5)).foregroundColor(Theme.faint)
                Text("⇧⌘L").font(Theme.mono(10)).foregroundColor(Theme.faint.opacity(hover ? 1 : 0))
            }
            .padding(.trailing, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 5).fill(state.showLibrary ? Theme.raised : hover ? Theme.hover.opacity(0.5) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// A past session shown under its provider: dimmed so it reads as old. Click to resume.
struct PastRow: View {
    @EnvironmentObject var state: AppState
    let entry: HistoryEntry
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 2, height: 30)
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundColor(Theme.faint)
                .frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(Theme.mono(11.5))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text(subtitle)
                    .font(Theme.mono(9.5))
                    .foregroundColor(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            Text(hover ? "resume" : Fmt.ago(entry.date, now: state.now))
                .font(Theme.mono(9.5, hover ? .semibold : .regular))
                .foregroundColor(hover ? Theme.accent(entry.provider) : Theme.faint)
        }
        .padding(.trailing, 12)
        .frame(height: 36)
        .opacity(hover ? 0.95 : 0.45)
        .background(hover ? Theme.hover.opacity(0.35) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { state.openPast(entry) }
        .help("Resume “\(entry.title)” in \(Shell.abbreviate(entry.cwd))")
        .contextMenu {
            Button("Resume") { state.openPast(entry) }
            Button("Show All \(entry.provider.displayName) Chats") { state.openLibrary(entry.provider) }
            Button("Copy Session ID") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.id, forType: .string)
            }
        }
    }

    private var subtitle: String {
        if let n = state.openElsewhere(entry) { return "● open in \(n)" }
        let folder = entry.cwd.isEmpty ? "" : (entry.cwd as NSString).lastPathComponent
        return folder.isEmpty ? "past session" : folder
    }
}

struct MiniMeter: View {
    let label: String
    let pct: Double

    var body: some View {
        HStack(spacing: 8) {
            Text(label).foregroundColor(Theme.dim).frame(width: 34, alignment: .leading)
            CellMeter(pct: pct, cells: 16, height: 7)
            Text("\(Int(pct.rounded()))%").foregroundColor(Theme.meterColor(pct)).frame(width: 34, alignment: .trailing)
        }
        .font(Theme.mono(10.5))
    }
}

/// A segmented bar, like a terminal progress meter.
struct CellMeter: View {
    let pct: Double
    var cells = 24
    var height: CGFloat = 10
    var color: Color? = nil

    var body: some View {
        let filled = Int((min(max(pct, 0), 100) / 100 * Double(cells)).rounded(.up))
        HStack(spacing: 2) {
            ForEach(0..<cells, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < filled ? (color ?? Theme.meterColor(pct)) : Theme.line)
                    .frame(height: height)
            }
        }
    }
}
