import Foundation
import SQLite3

/// Reads past sessions from each CLI's own local store. Strictly read-only.
struct HistoryReader {
    var home: URL = URL(fileURLWithPath: NSHomeDirectory())
    var limit = 400

    /// Sessions for `provider`, newest first. `folder == nil` returns every folder.
    func entries(for provider: Provider, folder: String?) -> [HistoryEntry] {
        let list: [HistoryEntry]
        switch provider {
        case .codex: list = codex(folder: folder)
        case .claude: list = claude(folder: folder)
        case .copilot: list = copilot(folder: folder)
        case .antigravity: list = antigravity(folder: folder)
        case .custom: list = []
        }
        return list.sorted { $0.date > $1.date }
    }

    private func matches(_ cwd: String, _ folder: String?) -> Bool {
        guard let folder = folder else { return true }
        return !cwd.isEmpty && Shell.isInside(cwd, folder: folder)
    }

    // MARK: Codex — ~/.codex/sessions/**/rollout-*.jsonl

    func codexThreadNames() -> [String: String] {
        let url = home.appendingPathComponent(".codex/session_index.jsonl")
        var names: [String: String] = [:]
        FileScan.forEachLine(url) { line in
            if let o = FileScan.json(line), let id = o["id"] as? String, let n = o["thread_name"] as? String, !n.isEmpty {
                names[id] = n
            }
            return true
        }
        return names
    }

    func codex(folder: String?) -> [HistoryEntry] {
        let root = home.appendingPathComponent(".codex/sessions")
        let files = FileScan.files(under: root, ext: "jsonl", recursive: true)
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        let names = codexThreadNames()
        var out: [HistoryEntry] = []
        for f in files {
            if out.count >= limit { break }
            let lines = FileScan.headLines(f)
            guard let first = lines.first, let meta = FileScan.json(first),
                  meta["type"] as? String == "session_meta",
                  let p = meta["payload"] as? [String: Any], let id = p["id"] as? String else { continue }
            if let src = p["source"] as? [String: Any], src["subagent"] != nil { continue }  // helper threads
            let cwd = p["cwd"] as? String ?? ""
            guard matches(cwd, folder) else { continue }
            var title = names[id] ?? ""
            if title.isEmpty {
                for l in lines.dropFirst() where l.contains("\"role\":\"user\"") {
                    guard let o = FileScan.json(l), let pl = o["payload"] as? [String: Any],
                          let content = pl["content"] as? [[String: Any]] else { continue }
                    if let t = content.compactMap({ $0["text"] as? String }).first(where: { !$0.hasPrefix("<") }) {
                        title = t; break
                    }
                }
            }
            let date = FileScan.date(p["timestamp"] as? String) ?? FileScan.mtime(f)
            out.append(HistoryEntry(id: id, provider: .codex,
                                    title: title.isEmpty ? "Untitled Codex session" : FileScan.oneLine(title),
                                    cwd: cwd, date: max(date, FileScan.mtime(f)),
                                    detail: p["originator"] as? String ?? ""))
        }
        return out
    }

    // MARK: Claude Code — ~/.claude/projects/<encoded cwd>/<session>.jsonl

    /// Claude Code names a project dir by replacing every non-alphanumeric character with "-".
    static func claudeProjectDirName(_ folder: String) -> String {
        String(Shell.normalize(folder).map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    func claude(folder: String?) -> [HistoryEntry] {
        let root = home.appendingPathComponent(".claude/projects")
        var dirs: [URL]
        if let folder = folder {
            let prefix = Self.claudeProjectDirName(folder)
            let all = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            dirs = all.filter { $0.lastPathComponent == prefix || $0.lastPathComponent.hasPrefix(prefix + "-") }
        } else {
            dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        }
        let files = dirs.flatMap { FileScan.files(under: $0, ext: "jsonl", recursive: false) }
            .map { ($0, FileScan.mtime($0)) }
            .sorted { $0.1 > $1.1 }
        var out: [HistoryEntry] = []
        for (f, mtime) in files {
            if out.count >= limit { break }
            var cwd = "", title = "", summary = ""
            for l in FileScan.headLines(f) {
                guard let o = FileScan.json(l) else { continue }
                if cwd.isEmpty, let c = o["cwd"] as? String { cwd = c }
                let type = o["type"] as? String
                if type == "summary", let s = o["summary"] as? String { summary = s }
                if type == "user", title.isEmpty, o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true,
                   let msg = o["message"] as? [String: Any] {
                    var text = msg["content"] as? String ?? ""
                    if text.isEmpty, let parts = msg["content"] as? [[String: Any]] {
                        text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                            .first { !$0.hasPrefix("<") } ?? ""
                    }
                    if !text.hasPrefix("<"), !text.hasPrefix("Caveat:"), !text.isEmpty { title = text }
                }
                if !cwd.isEmpty && !title.isEmpty && !summary.isEmpty { break }
            }
            if title.isEmpty && summary.isEmpty { continue }  // empty / tool-only sessions
            // A filtered dir may be a sibling with the same encoded prefix; confirm via the recorded cwd.
            if folder != nil, !cwd.isEmpty, !matches(cwd, folder) { continue }
            out.append(HistoryEntry(id: f.deletingPathExtension().lastPathComponent, provider: .claude,
                                    title: FileScan.oneLine(summary.isEmpty ? title : summary),
                                    cwd: cwd, date: mtime))
        }
        return out
    }

    // MARK: Copilot — ~/.copilot/session-state/<id>/workspace.yaml

    static func parseSimpleYAML(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix(" ") && !line.hasPrefix("-") {
            guard let c = line.firstIndex(of: ":") else { continue }
            let k = line[..<c].trimmingCharacters(in: .whitespaces)
            var v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) {
                v = String(v.dropFirst().dropLast())
            }
            out[k] = v
        }
        return out
    }

    func copilot(folder: String?) -> [HistoryEntry] {
        let root = home.appendingPathComponent(".copilot/session-state")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var out: [HistoryEntry] = []
        for d in dirs {
            let y = d.appendingPathComponent("workspace.yaml")
            guard let text = try? String(contentsOf: y, encoding: .utf8) else { continue }
            let kv = Self.parseSimpleYAML(text)
            let id = kv["id"] ?? d.lastPathComponent
            let cwd = kv["cwd"] ?? ""
            guard matches(cwd, folder) else { continue }
            let name = [kv["name"], kv["summary"], kv["title"]].compactMap { $0 }.first { !$0.isEmpty && Int($0) == nil }
            let date = FileScan.date(kv["updated_at"]) ?? FileScan.date(kv["created_at"]) ?? FileScan.mtime(y)
            out.append(HistoryEntry(id: id, provider: .copilot,
                                    title: FileScan.oneLine(name ?? "Copilot session \(id.prefix(8))"),
                                    cwd: cwd, date: date, detail: kv["client_name"] ?? ""))
        }
        return out
    }

    // MARK: Antigravity — ~/.gemini/antigravity/conversation_summaries.db

    /// Paths found in a workspace_uris column (JSON list, comma list, or a single file:// URI).
    static func paths(fromWorkspaceURIs s: String) -> [String] {
        var out: [String] = []
        var rest = Substring(s)
        while let r = rest.range(of: "file://") {
            let after = rest[r.upperBound...]
            let end = after.firstIndex(where: { $0 == "\"" || $0 == "," || $0 == "]" || $0 == " " || $0 == "\n" }) ?? after.endIndex
            let raw = String(after[..<end])
            out.append(raw.removingPercentEncoding ?? raw)
            rest = after[end...]
        }
        if out.isEmpty, s.hasPrefix("/") { out.append(s) }
        return out
    }

    func antigravity(folder: String?) -> [HistoryEntry] {
        let path = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db").path
        var db: OpaquePointer?
        guard FileManager.default.fileExists(atPath: path),
              sqlite3_open_v2("file:\(path)?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db); return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        let sql = "SELECT conversation_id, title, preview, workspace_uris, last_modified_time, step_count FROM conversation_summaries WHERE nesting_depth = 0 ORDER BY last_modified_time DESC LIMIT \(limit)"
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        func col(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
        var out: [HistoryEntry] = []
        while sqlite3_step(st) == SQLITE_ROW {
            let uris = Self.paths(fromWorkspaceURIs: col(3))
            let cwd = uris.first ?? ""
            if let folder = folder, !uris.contains(where: { Shell.isInside($0, folder: folder) }) { continue }
            let title = col(1).isEmpty ? col(2) : col(1)
            out.append(HistoryEntry(id: col(0), provider: .antigravity,
                                    title: FileScan.oneLine(title.isEmpty ? "Antigravity conversation" : title),
                                    cwd: cwd, date: FileScan.date(col(4)) ?? .distantPast,
                                    detail: "\(sqlite3_column_int(st, 5)) steps"))
        }
        return out
    }
}
