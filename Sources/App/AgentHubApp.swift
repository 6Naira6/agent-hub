import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    var state: AppState?
    /// Re-opens the main window after it was closed (set by the window's root view).
    var openMain: (() -> Void)?

    override init() { super.init(); AppDelegate.shared = self }

    /// Dock-icon click with no window open: bring the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    func showMainWindow() {
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openMain?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let s = state, s.runningCount > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Agent Hub?"
        alert.informativeText = "\(s.runningCount) agent\(s.runningCount == 1 ? " is" : "s are") still running. Quitting stops \(s.runningCount == 1 ? "it" : "them")."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        s.stopAll()
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct AgentHubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("Agent Hub", id: "main") {
            RootView()
                .environmentObject(state)
                .onAppear { delegate.state = state }
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Agent…") { state.sheet = .new(nil) }.keyboardShortcut("n")
            }
            CommandMenu("Agent") {
                Button(state.selected.map { state.session($0.id).isRunning } == true ? "Restart" : "Start") {
                    if let a = state.selected { state.restart(a) }
                }.keyboardShortcut("r").disabled(state.selected == nil)
                Button("Stop") { if let a = state.selected { state.stop(a) } }
                    .keyboardShortcut(".").disabled(state.selected == nil)
                Divider()
                Button("Rename") { state.renamingID = state.selectedID }
                    .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(state.selected == nil)
                Button("Edit…") { if let a = state.selected { state.sheet = .edit(a) } }
                    .keyboardShortcut(",", modifiers: [.command, .option]).disabled(state.selected == nil)
                Button("Duplicate") { if let a = state.selected { state.duplicate(a) } }
                    .keyboardShortcut("d").disabled(state.selected == nil)
                Divider()
                Button("Previous Agent") { state.selectNeighbor(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Next Agent") { state.selectNeighbor(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                ForEach(0..<9) { i in
                    Button("Agent \(i + 1)") { state.select(index: i) }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                }
            }
            CommandGroup(before: .windowList) {
                Button("Agent Hub") { AppDelegate.shared?.showMainWindow() }.keyboardShortcut("0")
                Divider()
            }
            CommandMenu("View") {
                Button("All Chats") { state.openLibrary() }.keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Remote") { state.openRemote() }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Flow") { state.openFlow() }.keyboardShortcut("f", modifiers: [.command, .shift])
                Divider()
                Button("Terminal") { state.showRemote = false; state.showLibrary = false; state.showFlow = false; state.pane = .terminal }.keyboardShortcut("t", modifiers: [.command, .shift])
                Button("History") { state.showRemote = false; state.showLibrary = false; state.showFlow = false; state.pane = .history }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Usage") { state.showRemote = false; state.showLibrary = false; state.showFlow = false; state.pane = .usage }.keyboardShortcut("u", modifiers: [.command, .shift])
                Divider()
                Button("Refresh Usage") { state.refreshUsage() }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()
                .frame(width: 268)
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(spacing: 0) {
                if state.showFlow {
                    FlowView()
                } else if state.showRemote {
                    RemoteView(remote: state.remote)
                } else if state.showLibrary {
                    LibraryView()
                } else if let a = state.selected {
                    CommandCenterView(agent: a)
                        .id(a.id)
                } else {
                    WelcomeView()
                }
                StatusBar()
            }
        }
        .background(Theme.bg)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onAppear {
            let open = openWindow
            AppDelegate.shared?.openMain = { open(id: "main") }
        }
        .alert("This chat is open in \(state.pendingPast.flatMap(state.openElsewhere) ?? "another app")",
               isPresented: Binding(get: { state.pendingPast != nil }, set: { if !$0 { state.pendingPast = nil } })) {
            Button("Open a Copy") { if let e = state.pendingPast { state.pendingPast = nil; state.openPast(e, fork: true) } }
            Button("Cancel", role: .cancel) { state.pendingPast = nil }
        } message: {
            Text("Two programs writing the same chat would mix up its history. Agent Hub can open a copy of “\(state.pendingPast?.title ?? "")” with a new ID instead, or you can close it there first and try again.")
        }
        .alert("Can't resume this chat", isPresented: Binding(get: { state.resumeProblem != nil }, set: { if !$0 { state.resumeProblem = nil } })) {
            Button("OK", role: .cancel) { state.resumeProblem = nil }
        } message: {
            Text(state.resumeProblem ?? "")
        }
        .sheet(item: $state.sheet) { kind in
            switch kind {
            case .new(let p): AgentEditor(original: nil, preset: p)
            case .edit(let a): AgentEditor(original: a, preset: nil)
            }
        }
    }
}
