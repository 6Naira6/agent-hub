import SwiftUI

struct UsageView: View {
    @EnvironmentObject var state: AppState
    let focus: Provider

    private var ordered: [ProviderUsage] {
        state.usage.sorted { a, b in
            if a.provider == focus { return true }
            if b.provider == focus { return false }
            if a.available != b.available { return a.available }
            return Provider.allCases.firstIndex(of: a.provider)! < Provider.allCases.firstIndex(of: b.provider)!
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("usage").font(Theme.mono(13, .semibold)).foregroundColor(Theme.text)
                    Text("· from local CLI logs · nothing leaves this Mac").font(Theme.mono(11)).foregroundColor(Theme.faint)
                    Spacer()
                    if let u = state.usageUpdated {
                        Text(state.usageLoading ? "refreshing…" : "updated \(Fmt.ago(u, now: state.now)) ago".replacingOccurrences(of: "now ago", with: "just now"))
                            .font(Theme.mono(11)).foregroundColor(Theme.faint)
                    }
                    IconButton(symbol: "arrow.clockwise", help: "Refresh  ⇧⌘R") { state.refreshUsage() }
                }

                LiveStrip()

                if state.usage.isEmpty {
                    Text("reading logs…").font(Theme.mono(12)).foregroundColor(Theme.faint)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                        ForEach(ordered, id: \.provider) { u in
                            UsageCard(usage: u, now: state.now)
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}

/// Which agents are live right now.
struct LiveStrip: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let live = state.agents.filter { state.session($0.id).isRunning }
        HStack(spacing: 8) {
            Text("LIVE").font(Theme.mono(10, .bold)).kerning(1.2).foregroundColor(Theme.faint)
            if live.isEmpty {
                Text("no agents running").font(Theme.mono(11)).foregroundColor(Theme.faint)
            }
            ForEach(live) { a in
                let s = state.session(a.id)
                Button { state.select(a.id); state.pane = .terminal } label: {
                    HStack(spacing: 6) {
                        Circle().fill(s.busy ? Theme.accent(a.provider) : Theme.green).frame(width: 6, height: 6)
                        Text(a.name).foregroundColor(Theme.text)
                        Text(s.startedAt.map { Fmt.duration(state.now.timeIntervalSince($0)) } ?? "").foregroundColor(Theme.faint)
                    }
                    .font(Theme.mono(11))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Theme.raised))
                    .overlay(Capsule().stroke(Theme.line))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }
}

struct UsageCard: View {
    let usage: ProviderUsage
    let now: Date

    private var accent: Color { Theme.accent(usage.provider) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text(usage.provider.displayName.uppercased()).font(Theme.mono(11, .bold)).kerning(1.2).foregroundColor(accent)
                Spacer()
                if let t = usage.rateAsOf {
                    Text("limits as of \(Fmt.ago(t, now: now))").font(Theme.mono(10)).foregroundColor(Theme.faint)
                }
            }

            if !usage.available {
                Text(usage.note).font(Theme.mono(11.5)).foregroundColor(Theme.faint)
            } else {
                if usage.primary != nil || usage.secondary != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        if let p = usage.primary { limitRow(windowName(p, fallback: "short window"), p) }
                        if let s = usage.secondary { limitRow(windowName(s, fallback: "long window"), s) }
                    }
                }

                HStack(alignment: .top, spacing: 26) {
                    if usage.unit == "tokens" {
                        stat("today", Fmt.tokens(usage.tokensToday))
                        stat("7 days", Fmt.tokens(usage.tokensWeek))
                        stat("output 7d", Fmt.tokens(usage.outputTokensWeek))
                    }
                    stat(usage.provider == .antigravity ? "convos 7d" : "sessions 7d", "\(usage.sessionsWeek)")
                }

                WeekBars(days: usage.days, accent: accent, unit: usage.unit)

                if !usage.note.isEmpty {
                    Text(usage.note).font(Theme.mono(10.5)).foregroundColor(Theme.faint).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
        .opacity(usage.available ? 1 : 0.7)
    }

    private func windowName(_ w: RateWindow, fallback: String) -> String {
        switch w.windowMinutes {
        case 300: return "5-hour"
        case 10080: return "weekly"
        case 0: return fallback
        case ..<1440: return "\(w.windowMinutes / 60)-hour"
        default: return "\(w.windowMinutes / 1440)-day"
        }
    }

    private func limitRow(_ name: String, _ w: RateWindow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(name).foregroundColor(Theme.dim)
                Spacer()
                Text(w.didReset ? "reset · no use since" : Fmt.resets(w.resetsAt, now: now)).foregroundColor(Theme.faint)
                Text("\(Int(w.usedPercent.rounded()))%").font(Theme.mono(13, .bold)).foregroundColor(Theme.meterColor(w.usedPercent))
                    .frame(width: 48, alignment: .trailing)
            }
            .font(Theme.mono(11))
            CellMeter(pct: w.usedPercent, cells: 32, height: 9)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(Theme.mono(16, .semibold)).foregroundColor(Theme.text)
            Text(label).font(Theme.mono(10)).foregroundColor(Theme.faint)
        }
    }
}

struct WeekBars: View {
    let days: [DayTokens]
    let accent: Color
    let unit: String

    var body: some View {
        let peak = max(days.map(\.tokens).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 8) {
            ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                VStack(spacing: 4) {
                    Text(d.tokens == 0 ? "" : (unit == "tokens" ? Fmt.tokens(d.tokens) : "\(d.tokens)"))
                        .font(Theme.mono(8.5)).foregroundColor(Theme.faint).lineLimit(1).fixedSize()
                    RoundedRectangle(cornerRadius: 2)
                        .fill(i == days.count - 1 ? accent : accent.opacity(0.45))
                        .frame(height: max(2, CGFloat(d.tokens) / CGFloat(peak) * 54))
                    Text(Fmt.weekday.string(from: d.day))
                        .font(Theme.mono(9.5)).foregroundColor(i == days.count - 1 ? Theme.text : Theme.faint)
                }
                .frame(maxWidth: .infinity)
                .help("\(Fmt.dateShort.string(from: d.day)): \(d.tokens) \(unit)")
            }
        }
        .frame(height: 86, alignment: .bottom)
    }
}
