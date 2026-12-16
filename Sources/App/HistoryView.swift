import SwiftUI
import AppKit

struct HistoryView: View {
    @EnvironmentObject var state: AppState
    let agent: Agent
    @State private var query = ""
    @State private var pending: HistoryEntry?

    private var entries: [HistoryEntry] {
        let all = state.history[agent.id] ?? []
        let q = query.lowercased()
        return q.isEmpty ? all : all.filter { $0.title.lowercased().contains(q) || $0.id.lowercased().hasPrefix(q) || $0.cwd.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Theme.line).frame(height: 1)
            if !agent.provider.supportsHistory {
                empty("Custom agents have no history reader.\nTheir CLI's own resume command still works in the terminal.")
            } else if state.history[agent.id] == nil || (state.historyLoading && entries.isEmpty) {
                empty("reading \(agent.provider.displayName) history…")
            } else if entries.isEmpty {
                empty(query.isEmpty
                      ? "No \(agent.provider.displayName) sessions recorded in \(Shell.abbreviate(agent.resolvedFolder)) yet."
                      : "Nothing matches “\(query)”.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { e in
                            HistoryRow(entry: e, accent: Theme.accent(agent.provider), showFolder: state.historyAllFolders,
                                       liveNote: state.openElsewhere(e)) {
                                ask(e)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .onAppear { state.loadHistory(agent) }
        .confirmationDialog("Stop “\(agent.name)” and resume this session?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Stop and Resume") { if let e = pending { state.resume(agent, e) }; pending = nil }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text(pending?.title ?? "")
        }
    }

    private func ask(_ e: HistoryEntry) {
        if state.session(agent.id).isRunning { pending = e } else { state.resume(agent, e) }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text("/").foregroundColor(Theme.accent(agent.provider))
                TextField("", text: $query, prompt: Text("search sessions").foregroundColor(Theme.faint))
                    .textFieldStyle(.plain).foregroundColor(Theme.text)
            }
            .font(Theme.mono(12))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: 320)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))

            Segmented(options: ["this folder", "all folders"], selection: state.historyAllFolders ? 1 : 0,
                      accent: Theme.accent(agent.provider)) { i in
                state.historyAllFolders = i == 1
                state.loadHistory(agent)
            }
            Spacer()
            Text("\(entries.count) sessions").font(Theme.mono(11)).foregroundColor(Theme.faint)
            IconButton(symbol: "arrow.clockwise", help: "Reload") { state.loadHistory(agent) }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
    }

    private func empty(_ s: String) -> some View {
        Text(s).font(Theme.mono(12)).foregroundColor(Theme.faint).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry
    let accent: Color
    let showFolder: Bool
    var showProvider = false
    var liveNote: String? = nil
    let onResume: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 16) {
            Text(Fmt.dateTime.string(from: entry.date))
                .foregroundColor(Theme.faint)
                .frame(width: 112, alignment: .leading)
            if showProvider {
                Text(entry.provider.tag)
                    .font(Theme.mono(10.5, .semibold))
                    .foregroundColor(Theme.accent(entry.provider))
                    .frame(width: 56, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).foregroundColor(Theme.text).lineLimit(1)
                HStack(spacing: 8) {
                    if let n = liveNote { Text("● open in \(n)").foregroundColor(Theme.green) }
                    Text(String(entry.id.prefix(8))).foregroundColor(accent.opacity(0.8))
                    if showFolder && !entry.cwd.isEmpty {
                        Text(Shell.abbreviate(entry.cwd)).foregroundColor(Theme.faint).lineLimit(1).truncationMode(.middle)
                    }
                    if !entry.detail.isEmpty { Text(entry.detail).foregroundColor(Theme.faint) }
                }
                .font(Theme.mono(10.5))
            }
            Spacer()
            Button(action: onResume) {
                Text("resume ⏎")
                    .font(Theme.mono(11, .semibold))
                    .foregroundColor(hover ? Theme.bg : Theme.dim)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 5).fill(hover ? accent : Theme.raised))
            }
            .buttonStyle(.plain)
            .opacity(hover ? 1 : 0.6)
        }
        .font(Theme.mono(12))
        .padding(.horizontal, 20).padding(.vertical, 9)
        .background(hover ? Theme.raised : Color.clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2, perform: onResume)
        .contextMenu {
            Button("Resume", action: onResume)
            Button("Copy Session ID") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.id, forType: .string)
            }
            if !entry.cwd.isEmpty {
                Button("Reveal Folder in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.cwd)])
                }
            }
        }
    }
}

struct Segmented: View {
    let options: [String]
    let selection: Int
    let accent: Color
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                Button { onSelect(i) } label: {
                    Text(options[i])
                        .font(Theme.mono(11, i == selection ? .semibold : .regular))
                        .foregroundColor(i == selection ? Theme.bg : Theme.dim)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(i == selection ? accent : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
    }
}
