import SwiftUI
import AppKit

/// Sheet for creating or editing an agent.
struct AgentEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let original: Agent?

    @State private var provider: Provider
    @State private var name: String
    @State private var folder: String
    @State private var model: String
    @State private var extraArgs: String
    @State private var customCommand: String
    @State private var autoStart: Bool
    @State private var startNow = true
    @State private var nameEdited: Bool

    init(original: Agent?, preset: Provider?) {
        self.original = original
        let lastFolder = UserDefaults.standard.string(forKey: "lastFolder") ?? NSHomeDirectory()
        _provider = State(initialValue: original?.provider ?? preset ?? .claude)
        _name = State(initialValue: original?.name ?? "")
        _folder = State(initialValue: original?.folder ?? Shell.abbreviate(lastFolder))
        _model = State(initialValue: original?.model ?? "")
        _extraArgs = State(initialValue: original?.extraArgs ?? "")
        _customCommand = State(initialValue: original?.customCommand ?? "")
        _autoStart = State(initialValue: original?.autoStart ?? false)
        _nameEdited = State(initialValue: original != nil)
    }

    private var draft: Agent {
        var a = original ?? Agent(name: "", provider: provider, folder: "")
        a.provider = provider
        a.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? suggestedName : name.trimmingCharacters(in: .whitespaces)
        a.folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        a.model = model.trimmingCharacters(in: .whitespaces)
        a.extraArgs = extraArgs.trimmingCharacters(in: .whitespaces)
        a.customCommand = customCommand.trimmingCharacters(in: .whitespaces)
        a.autoStart = autoStart
        return a
    }

    private var suggestedName: String {
        let base = (Shell.normalize(folder) as NSString).lastPathComponent
        let raw = "\(provider.tag)-\(base.isEmpty ? "agent" : base)".lowercased()
            .replacingOccurrences(of: " ", with: "-")
        return original == nil ? state.store.uniqueName(raw) : raw
    }

    private var folderExists: Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: Shell.normalize(folder), isDirectory: &dir) && dir.boolValue
    }

    private var canSave: Bool {
        !folder.trimmingCharacters(in: .whitespaces).isEmpty && (provider != .custom || !customCommand.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(original == nil ? "new agent" : "edit agent").font(Theme.mono(15, .semibold)).foregroundColor(Theme.text)
                Spacer()
                Text("esc to cancel").font(Theme.mono(10.5)).foregroundColor(Theme.faint)
            }

            // Provider picker
            HStack(spacing: 8) {
                ForEach(Provider.allCases) { p in
                    let on = provider == p
                    let ok = p == .custom || !state.installedChecked || state.installed.contains(p.binary)
                    Button { provider = p } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.displayName).font(Theme.mono(12, .semibold)).foregroundColor(on ? Theme.bg : Theme.text)
                            Text(p == .custom ? "any cli" : (ok ? "✓ \(p.binary)" : "✗ not found"))
                                .font(Theme.mono(10))
                                .foregroundColor(on ? Theme.bg.opacity(0.7) : (ok ? Theme.faint : Theme.red.opacity(0.8)))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Theme.accent(p) : Theme.raised))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? Color.clear : Theme.line))
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                field("name") {
                    TextField("", text: $name, prompt: Text(suggestedName).foregroundColor(Theme.faint))
                }
                field("folder") {
                    HStack {
                        TextField("", text: $folder, prompt: Text("~/code/project").foregroundColor(Theme.faint))
                        if !folder.isEmpty && !folderExists {
                            Text("not found").font(Theme.mono(10)).foregroundColor(Theme.red)
                        }
                        Button("choose…") { chooseFolder() }
                            .buttonStyle(.plain).font(Theme.mono(11, .semibold)).foregroundColor(Theme.accent(provider))
                    }
                }
                if provider == .custom {
                    field("command") {
                        TextField("", text: $customCommand, prompt: Text("e.g. aider --model sonnet").foregroundColor(Theme.faint))
                    }
                } else {
                    field("model") {
                        TextField("", text: $model, prompt: Text("default").foregroundColor(Theme.faint))
                    }
                }
                field("extra args") {
                    TextField("", text: $extraArgs, prompt: Text(argsHint).foregroundColor(Theme.faint))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $autoStart) {
                    Text("start automatically when Agent Hub opens").font(Theme.mono(11.5)).foregroundColor(Theme.dim)
                }
                if original == nil {
                    Toggle(isOn: $startNow) {
                        Text("start now").font(Theme.mono(11.5)).foregroundColor(Theme.dim)
                    }
                }
            }
            .toggleStyle(.checkbox)

            // Live preview of what will run.
            VStack(alignment: .leading, spacing: 4) {
                Text("will run").font(Theme.mono(10)).foregroundColor(Theme.faint)
                (Text("$ ").foregroundColor(Theme.accent(provider))
                 + Text("cd \(Shell.quote(Shell.normalize(folder))) && \(draft.command())").foregroundColor(Theme.dim))
                    .font(Theme.mono(11.5))
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "Create Agent" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(24)
        .frame(width: 640)
        .background(Theme.panel)
        .preferredColorScheme(.dark)
    }

    private var argsHint: String {
        switch provider {
        case .claude: return "e.g. --permission-mode plan"
        case .codex: return "e.g. --search"
        case .copilot: return "e.g. --allow-all-tools"
        case .antigravity: return "optional flags"
        case .custom: return "optional flags"
        }
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(label).font(Theme.mono(11.5)).foregroundColor(Theme.dim).frame(width: 78, alignment: .trailing)
            content()
                .textFieldStyle(.plain)
                .font(Theme.mono(12.5))
                .foregroundColor(Theme.text)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
        }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Use Folder"
        if folderExists { p.directoryURL = URL(fileURLWithPath: Shell.normalize(folder)) }
        if p.runModal() == .OK, let u = p.url { folder = Shell.abbreviate(u.path) }
    }

    private func save() {
        let a = draft
        UserDefaults.standard.set(a.resolvedFolder, forKey: "lastFolder")
        if original == nil {
            state.create(a, startNow: startNow)
        } else {
            state.save(a)
        }
        dismiss()
    }
}
