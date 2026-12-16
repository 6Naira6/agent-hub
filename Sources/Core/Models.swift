import Foundation

enum Provider: String, Codable, CaseIterable, Identifiable {
    case codex, claude, antigravity, copilot, custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .copilot: return "Copilot"
        case .custom: return "Custom"
        }
    }

    /// Short lowercase tag used in the terminal-style UI.
    var tag: String {
        switch self {
        case .antigravity: return "agy"
        default: return rawValue
        }
    }

    /// The executable name looked up on PATH. Empty for custom agents.
    var binary: String {
        switch self {
        case .codex: return "codex"
        case .claude: return "claude"
        case .antigravity: return "agy"
        case .copilot: return "copilot"
        case .custom: return ""
        }
    }

    var installHint: String {
        switch self {
        case .codex: return "brew install codex"
        case .claude: return "curl -fsSL https://claude.ai/install.sh | bash"
        case .antigravity: return "see antigravity.google/docs"
        case .copilot: return "brew install copilot-cli"
        case .custom: return ""
        }
    }

    var supportsHistory: Bool { self != .custom }
}

struct Agent: Codable, Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var provider: Provider
    var folder: String
    var model: String = ""
    var extraArgs: String = ""
    var customCommand: String = ""
    var autoStart: Bool = false
    var createdAt: Date = Date()

    /// Folder with `~` expanded and any trailing slash removed.
    var resolvedFolder: String { Shell.normalize(folder) }

    /// The shell command line (without the `cd`) that launches this agent.
    /// `fork` (Claude only) resumes into a new copy instead of the original chat.
    /// `workdir` tells Codex which folder to use when resuming (skips its folder prompt
    /// when the chat was recorded somewhere else).
    func command(resume sessionID: String? = nil, fork: Bool = false, workdir: String? = nil) -> String {
        var parts: [String] = []
        switch provider {
        case .custom:
            return [customCommand, extraArgs].filter { !$0.isEmpty }.joined(separator: " ")
        case .codex:
            parts.append("codex")
            if let s = sessionID {
                parts += ["resume", Shell.quote(s)]
                if let w = workdir { parts += ["-C", Shell.quote(w)] }
            }
            if !model.isEmpty { parts += ["-m", Shell.quote(model)] }
        case .claude:
            parts.append("claude")
            if let s = sessionID { parts += ["--resume", Shell.quote(s)]; if fork { parts.append("--fork-session") } }
            if !model.isEmpty { parts += ["--model", Shell.quote(model)] }
        case .copilot:
            parts.append("copilot")
            if let s = sessionID { parts.append("--resume=" + Shell.quote(s)) }
            if !model.isEmpty { parts += ["--model", Shell.quote(model)] }
        case .antigravity:
            parts.append("agy")
            if let s = sessionID { parts += ["--conversation", Shell.quote(s)] }
            if !model.isEmpty { parts += ["--model", Shell.quote(model)] }
        }
        if !extraArgs.isEmpty { parts.append(extraArgs) }
        return parts.joined(separator: " ")
    }

    /// Full script given to `zsh -lic`: enter the folder, then replace the shell with the CLI.
    /// `folder` overrides the agent's folder (used when resuming a session recorded elsewhere).
    func launchScript(resume sessionID: String? = nil, folder: String? = nil, fork: Bool = false) -> String {
        let path = folder.map(Shell.normalize) ?? resolvedFolder
        let dir = Shell.quote(path)
        let cmd = command(resume: sessionID, fork: fork, workdir: path)
        let missing = Shell.quote("agent-hub: folder not found: \(path)")
        // Known CLIs replace the shell (so Stop signals the CLI directly); custom commands
        // may be compound shell snippets, so they run as-is.
        let run = provider == .custom ? cmd : "exec \(cmd)"
        // Put Agent Hub's `agenthub` command first on PATH (after the user's shell setup ran).
        let hub = "[ -n \"$AGENTHUB_BIN\" ] && export PATH=\"$AGENTHUB_BIN:$PATH\";"
        return "cd \(dir) 2>/dev/null || { echo \(missing); exit 66; }; \(hub) \(run)"
    }
}

struct HistoryEntry: Identifiable, Equatable {
    var id: String
    var provider: Provider
    var title: String
    var cwd: String
    var date: Date
    var detail: String = ""
}

struct RateWindow: Equatable {
    var usedPercent: Double
    var windowMinutes: Int
    var resetsAt: Date?
    var didReset = false   // snapshot predates the window's reset, so current use is 0
}

struct DayTokens: Equatable, Identifiable {
    var day: Date
    var tokens: Int
    var id: Date { day }
}

struct ProviderUsage: Equatable {
    var provider: Provider
    var primary: RateWindow?      // e.g. Codex 5h window
    var secondary: RateWindow?    // e.g. Codex weekly window
    var rateAsOf: Date?
    var tokensToday: Int = 0
    var tokensWeek: Int = 0
    var outputTokensWeek: Int = 0
    var sessionsWeek: Int = 0
    var days: [DayTokens] = []    // last 7 days, oldest first
    var unit: String = "tokens"   // what `days` counts
    var note: String = ""
    var available: Bool = true
}
