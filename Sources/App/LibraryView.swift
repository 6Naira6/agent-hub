import SwiftUI

/// Every past chat from every CLI, across all folders. Resuming one opens it in an agent.
struct LibraryView: View {
    @EnvironmentObject var state: AppState
    @State private var query = ""

    private var providers: [Provider] { Provider.allCases.filter(\.supportsHistory) }

    private var entries: [HistoryEntry] {
        let pool = (state.libraryProvider.map { [$0] } ?? providers).flatMap { state.recent[$0] ?? [] }
        let q = query.lowercased()
        return pool
            .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.cwd.lowercased().contains(q) || $0.id.lowercased().hasPrefix(q) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            toolbar
            Rectangle().fill(Theme.line).frame(height: 1)
            if state.recent.isEmpty {
                message(state.recentLoading ? "reading chat history from your CLIs…" : "No chats found.")
            } else if entries.isEmpty {
                message(query.isEmpty ? "No chats recorded for this tool yet." : "Nothing matches “\(query)”.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups, id: \.0) { label, items in
                            Section(header: dayHeader(label)) {
                                ForEach(items) { e in
                                    HistoryRow(entry: e, accent: Theme.accent(e.provider), showFolder: true, showProvider: true,
                                               liveNote: state.openElsewhere(e)) {
                                        state.openPast(e)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.dim).frame(width: 4, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text("chats").font(Theme.mono(16, .semibold)).foregroundColor(Theme.text)
                Text("every past session from your CLIs · double-click or resume to continue it")
                    .font(Theme.mono(11)).foregroundColor(Theme.dim)
            }
            Spacer()
            IconButton(symbol: "arrow.clockwise", help: "Re-read history") { state.refreshRecent() }
        }
        .padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 14)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text("/").foregroundColor(Theme.accent(state.libraryProvider ?? .codex))
                TextField("", text: $query, prompt: Text("search all chats").foregroundColor(Theme.faint))
                    .textFieldStyle(.plain).foregroundColor(Theme.text)
            }
            .font(Theme.mono(12))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: 320)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))

            let options: [Provider?] = [nil] + providers.map { Optional($0) }
            Segmented(options: options.map { $0.map(\.tag) ?? "all" },
                      selection: options.firstIndex(of: state.libraryProvider) ?? 0,
                      accent: Theme.accent(state.libraryProvider ?? .codex)) { i in
                state.libraryProvider = options[i]
            }
            Spacer()
            Text("\(entries.count) chats").font(Theme.mono(11)).foregroundColor(Theme.faint)
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    /// Entries bucketed into Today / Yesterday / This week / month names.
    private var groups: [(String, [HistoryEntry])] {
        let cal = Calendar.current
        let month = DateFormatter(); month.dateFormat = "MMMM yyyy"
        var order: [String] = []
        var map: [String: [HistoryEntry]] = [:]
        for e in entries {
            let label: String
            if cal.isDateInToday(e.date) { label = "today" }
            else if cal.isDateInYesterday(e.date) { label = "yesterday" }
            else if let d = cal.dateComponents([.day], from: e.date, to: Date()).day, d < 7 { label = "this week" }
            else { label = month.string(from: e.date).lowercased() }
            if map[label] == nil { order.append(label) }
            map[label, default: []].append(e)
        }
        return order.map { ($0, map[$0]!) }
    }

    private func dayHeader(_ s: String) -> some View {
        HStack {
            Text(s.uppercased()).font(Theme.mono(10, .bold)).kerning(1.2).foregroundColor(Theme.faint)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 4)
        .background(Theme.bg)
    }

    private func message(_ s: String) -> some View {
        Text(s).font(Theme.mono(12)).foregroundColor(Theme.faint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
