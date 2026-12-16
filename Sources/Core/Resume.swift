import Foundation

/// Decisions about re-opening a past chat.
enum Resume {
    struct Plan: Equatable {
        var folder: String
        var problem: String?
    }

    /// Where to launch the CLI to resume a chat recorded in `cwd`.
    /// Claude finds a chat by the folder it ran in, so a missing folder is a real problem;
    /// Codex, Copilot and Antigravity look chats up by id, so any folder works.
    static func plan(provider: Provider, cwd: String, fallback: String,
                     exists: (String) -> Bool = Resume.isDirectory) -> Plan {
        let recorded = cwd.isEmpty ? "" : Shell.normalize(cwd)
        if !recorded.isEmpty && exists(recorded) { return Plan(folder: recorded, problem: nil) }
        if !recorded.isEmpty, let renamed = renamedSibling(of: recorded) { return Plan(folder: renamed, problem: nil) }
        if provider == .claude && !recorded.isEmpty {
            return Plan(folder: recorded,
                        problem: "This Claude chat ran in \(Shell.abbreviate(recorded)), which no longer exists. Claude can only resume a chat from the folder it ran in.")
        }
        return Plan(folder: Shell.normalize(fallback), problem: nil)
    }

    /// A folder next to `path` whose name differs only in spaces/underscores/dashes/case
    /// (e.g. "Lumen_Center_Detection" renamed to "Lumen Center Detection").
    static func renamedSibling(of path: String) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        let key = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let want = key((path as NSString).lastPathComponent)
        guard !want.isEmpty, let names = try? FileManager.default.contentsOfDirectory(atPath: parent) else { return nil }
        let hits = names.filter { key($0) == want }.map { (parent as NSString).appendingPathComponent($0) }.filter(isDirectory)
        return hits.count == 1 ? hits[0] : nil
    }

    static func isDirectory(_ p: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }

    /// A short, readable agent name from a chat title: "Fix VS Code cluster" → "fix-vs-code-cluster".
    static func agentName(fromTitle title: String, maxLength: Int = 32) -> String {
        let words = title.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        var out = ""
        for w in words {
            let next = out.isEmpty ? w : out + "-" + w
            if next.count > maxLength { break }
            out = next
        }
        if out.isEmpty, let w = words.first { out = String(w.prefix(maxLength)) }
        return out.isEmpty ? "chat" : out
    }
}

/// Chats that are open right now in some other program.
struct LiveSessions {
    var home: URL = URL(fileURLWithPath: NSHomeDirectory())

    struct Info: Equatable { var pid: Int32; var entrypoint: String }

    /// Claude Code writes ~/.claude/sessions/<pid>.json for every running session.
    func claude() -> [String: Info] {
        let dir = home.appendingPathComponent(".claude/sessions")
        var out: [String: Info] = [:]
        for f in FileScan.files(under: dir, ext: "json", recursive: false) {
            guard let d = try? Data(contentsOf: f),
                  let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let id = o["sessionId"] as? String,
                  let pid = (o["pid"] as? NSNumber)?.int32Value, pid > 0,
                  kill(pid, 0) == 0 || errno == EPERM else { continue }
            out[id] = Info(pid: pid, entrypoint: o["entrypoint"] as? String ?? "another app")
        }
        return out
    }
}
