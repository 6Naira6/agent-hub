import Foundation

enum Shell {
    /// POSIX single-quote a string so the shell treats it as one literal word.
    static func quote(_ s: String) -> String {
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "-_./=:@,+".unicodeScalars.contains($0) }) {
            return s
        }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Expand `~`, standardize, and drop a trailing slash.
    static func normalize(_ path: String) -> String {
        var p = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        p = (p as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// `/Users/me/x` → `~/x` for display.
    static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// True when `path` equals `folder` or lives inside it.
    static func isInside(_ path: String, folder: String) -> Bool {
        let p = normalize(path), f = normalize(folder)
        return p == f || p.hasPrefix(f == "/" ? "/" : f + "/")
    }

    /// Environment for child processes: the app's env plus terminal capabilities.
    static func childEnvironment(extra: [String: String] = [:]) -> [String] {
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where k.hasPrefix("AGENTHUB_") { env.removeValue(forKey: k) }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "AgentHub"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        env.removeValue(forKey: "__CFBundleIdentifier")
        // Don't leak session markers from whatever launched Agent Hub (e.g. a parent agent).
        for k in env.keys where k == "CLAUDECODE" || k.hasPrefix("CLAUDE_CODE_") || k.hasPrefix("CODEX_") || k == "TERM_SESSION_ID" {
            env.removeValue(forKey: k)
        }
        for (k, v) in extra { env[k] = v }
        if let bin = extra["AGENTHUB_BIN"] { env["PATH"] = bin + ":" + (env["PATH"] ?? "/usr/bin:/bin") }
        return env.map { "\($0.key)=\($0.value)" }.sorted()
    }

    /// Which of the given binaries resolve on the user's login-shell PATH.
    static func installedBinaries(_ names: [String]) -> Set<String> {
        let list = names.filter { !$0.isEmpty }.map(quote).joined(separator: " ")
        guard !list.isEmpty else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lic", "for b in \(list); do command -v $b >/dev/null 2>&1 && echo __HAS__$b; done"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        return Set(text.split(separator: "\n").compactMap { line in
            guard let r = line.range(of: "__HAS__") else { return nil }
            return String(line[r.upperBound...])
        })
    }
}
