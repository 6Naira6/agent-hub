import Foundation

/// Builds usage numbers from local CLI logs only. Never contacts a provider.
struct UsageReader {
    var home: URL = URL(fileURLWithPath: NSHomeDirectory())
    var now: Date = Date()
    var calendar: Calendar = .current

    func all() -> [ProviderUsage] {
        [codex(), claude(), copilot(), antigravity()]
    }

    /// Start-of-day dates for the last 7 days, oldest first.
    var weekDays: [Date] {
        let today = calendar.startOfDay(for: now)
        return (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
    }
    private var weekStart: Date { weekDays.first ?? now }

    private func bucket(_ counts: [Date: Int]) -> [DayTokens] {
        weekDays.map { DayTokens(day: $0, tokens: counts[$0] ?? 0) }
    }

    // MARK: Codex

    static func rateWindow(_ any: Any?) -> RateWindow? {
        guard let d = any as? [String: Any], let used = (d["used_percent"] as? NSNumber)?.doubleValue else { return nil }
        let mins = (d["window_minutes"] as? NSNumber)?.intValue ?? 0
        let reset = (d["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return RateWindow(usedPercent: used, windowMinutes: mins, resetsAt: reset)
    }

    /// A snapshot taken before the window reset says nothing about now: nothing used since.
    func current(_ w: RateWindow?) -> RateWindow? {
        guard var w = w, let r = w.resetsAt, r <= now else { return w }
        w.usedPercent = 0; w.didReset = true; w.resetsAt = nil
        return w
    }

    func codex() -> ProviderUsage {
        var u = ProviderUsage(provider: .codex)
        let root = home.appendingPathComponent(".codex/sessions")
        let files = FileScan.files(under: root, ext: "jsonl", recursive: true)
            .map { ($0, FileScan.mtime($0)) }
            .sorted { $0.1 > $1.1 }
        guard !files.isEmpty else {
            u.available = false; u.note = "No Codex sessions found in ~/.codex/sessions"; return u
        }
        // Latest rate-limit snapshot: newest file that reports one.
        rateSearch: for (f, _) in files.prefix(40) {
            for line in FileScan.tailLines(f).reversed() where line.contains("\"rate_limits\"") {
                guard let o = FileScan.json(line), let p = o["payload"] as? [String: Any],
                      let rl = p["rate_limits"] as? [String: Any] else { continue }
                let primary = Self.rateWindow(rl["primary"]), secondary = Self.rateWindow(rl["secondary"])
                if primary == nil && secondary == nil { continue }
                u.primary = current(primary); u.secondary = current(secondary)
                u.rateAsOf = FileScan.date(o["timestamp"] as? String)
                break rateSearch
            }
        }
        // Tokens: each session's final cumulative total, credited to the day it was last active.
        var perDay: [Date: Int] = [:]
        for (f, mtime) in files where mtime >= weekStart {
            var total = 0, output = 0
            for line in FileScan.tailLines(f).reversed() where line.contains("\"total_token_usage\"") {
                guard let o = FileScan.json(line), let p = o["payload"] as? [String: Any],
                      let info = p["info"] as? [String: Any], let t = info["total_token_usage"] as? [String: Any] else { continue }
                // Count like Claude: fresh input + output, not cache reads.
                total = ((t["total_tokens"] as? NSNumber)?.intValue ?? 0) - ((t["cached_input_tokens"] as? NSNumber)?.intValue ?? 0)
                output = (t["output_tokens"] as? NSNumber)?.intValue ?? 0
                break
            }
            u.sessionsWeek += 1
            u.tokensWeek += total
            u.outputTokensWeek += output
            perDay[calendar.startOfDay(for: mtime), default: 0] += total
        }
        u.days = bucket(perDay)
        u.tokensToday = u.days.last?.tokens ?? 0
        if u.primary == nil { u.note = "No rate-limit snapshot yet — run a Codex turn to record one." }
        return u
    }

    // MARK: Claude Code

    func claude() -> ProviderUsage {
        var u = ProviderUsage(provider: .claude)
        let root = home.appendingPathComponent(".claude/projects")
        let files = FileScan.files(under: root, ext: "jsonl", recursive: true)
        guard !files.isEmpty else {
            u.available = false; u.note = "No Claude Code sessions found in ~/.claude/projects"; return u
        }
        var seen = Set<String>()
        var perDay: [Date: Int] = [:]
        for f in files where FileScan.mtime(f) >= weekStart {
            if f.deletingLastPathComponent().lastPathComponent != "subagents" { u.sessionsWeek += 1 }
            FileScan.forEachLine(f) { line in
                guard line.contains("\"usage\""), line.contains("\"assistant\""),
                      let o = FileScan.json(line), let msg = o["message"] as? [String: Any],
                      let usage = msg["usage"] as? [String: Any],
                      let ts = FileScan.date(o["timestamp"] as? String), ts >= weekStart else { return true }
                // One API response is logged once per content block; count it once.
                let key = (msg["id"] as? String) ?? (o["requestId"] as? String) ?? (o["uuid"] as? String) ?? UUID().uuidString
                guard seen.insert(key).inserted else { return true }
                func n(_ k: String) -> Int { (usage[k] as? NSNumber)?.intValue ?? 0 }
                let tokens = n("input_tokens") + n("cache_creation_input_tokens") + n("output_tokens")
                u.tokensWeek += tokens
                u.outputTokensWeek += n("output_tokens")
                perDay[calendar.startOfDay(for: ts), default: 0] += tokens
                return true
            }
        }
        u.days = bucket(perDay)
        u.tokensToday = u.days.last?.tokens ?? 0
        u.note = "Plan limit % isn't stored locally — type /usage inside Claude to see it."
        return u
    }

    // MARK: Copilot

    func copilot() -> ProviderUsage {
        var u = ProviderUsage(provider: .copilot)
        u.unit = "sessions"
        let entries = HistoryReader(home: home, limit: 10_000).copilot(folder: nil)
        guard !entries.isEmpty else {
            u.available = false; u.note = "No Copilot sessions found in ~/.copilot/session-state"; return u
        }
        var perDay: [Date: Int] = [:]
        for e in entries where e.date >= weekStart {
            u.sessionsWeek += 1
            perDay[calendar.startOfDay(for: e.date), default: 0] += 1
        }
        u.days = bucket(perDay)
        u.note = "Copilot doesn't log tokens locally — type /usage inside Copilot for premium requests."
        return u
    }

    // MARK: Antigravity

    func antigravity() -> ProviderUsage {
        var u = ProviderUsage(provider: .antigravity)
        u.unit = "conversations"
        let entries = HistoryReader(home: home, limit: 10_000).antigravity(folder: nil)
        guard !entries.isEmpty else {
            u.available = false; u.note = "No Antigravity conversations found in ~/.gemini/antigravity"; return u
        }
        var perDay: [Date: Int] = [:]
        for e in entries where e.date >= weekStart {
            u.sessionsWeek += 1
            perDay[calendar.startOfDay(for: e.date), default: 0] += 1
        }
        u.days = bucket(perDay)
        u.note = "Antigravity keeps no quota data locally."
        return u
    }
}
