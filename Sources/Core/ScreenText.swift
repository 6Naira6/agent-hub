import Foundation

/// Reads an agent's visible screen: approval prompts to offer as buttons, and a one-line preview.
enum ScreenText {
    static let boxChars = Set("│┃║╭╮╰╯─━═┌┐└┘├┤┬┴┼╔╗╚╝▕▏")

    /// Strip box-drawing borders and surrounding whitespace.
    static func clean(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        while let f = s.first, boxChars.contains(f) { s.removeFirst(); s = s.trimmingCharacters(in: .whitespaces) }
        while let l = s.last, boxChars.contains(l) { s.removeLast(); s = s.trimmingCharacters(in: .whitespaces) }
        return s
    }

    private static let markers: Set<Character> = ["❯", "›", ">", "▶", "→"]

    /// Numbered choices at the bottom of the screen, e.g. "❯ 1. Yes / 2. … / 3. No".
    /// Needs ≥2 items numbered from 1, in the last 15 lines, one of them marked as selected.
    static func options(_ lines: [String]) -> [(key: String, label: String)] {
        var all = lines
        while let l = all.last, clean(l).isEmpty { all.removeLast() }     // blank rows below don't count
        let tail = Array(all.suffix(15))
        var best: [(String, String)] = []
        var run: [(String, String)] = []
        var marked = false
        func flush() {
            if run.count >= 2, run.first?.0 == "1", marked { best = run }
            run = []; marked = false
        }
        for raw in tail {
            var s = clean(raw)
            var isMarked = false
            if let f = s.first, markers.contains(f) { isMarked = true; s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if let dot = s.firstIndex(of: "."), let n = Int(s[..<dot]), n == run.count + 1, n < 10 {
                let label = s[s.index(after: dot)...].trimmingCharacters(in: .whitespaces)
                if !label.isEmpty {
                    run.append((String(n), label)); marked = marked || isMarked; continue
                }
            }
            if s.isEmpty && !run.isEmpty { continue }        // a blank line inside a list is fine
            flush()
        }
        flush()
        return best.map { (key: $0.0, label: $0.1) }
    }

    private static let askHints = ["enter to confirm", "esc to cancel", "(y/n)", "[y/n]", "(yes/no)", "trust this folder",
                                   "do you trust", "press enter to continue"]

    /// The CLI is waiting on a question (numbered choices, folder trust, y/n): typing now would answer it.
    static func isAsking(_ lines: [String]) -> Bool {
        if !options(lines).isEmpty { return true }
        var all = lines
        while let l = all.last, clean(l).isEmpty { all.removeLast() }
        return all.suffix(15).contains { l in
            let s = l.lowercased()
            return askHints.contains { s.contains($0) }
        }
    }

    private static let hints = ["for shortcuts", "to interrupt", "bypass permissions", "auto-accept", "accept edits",
                                "press enter to confirm", "to cycle", "ctrl+", "context left"]

    /// The last meaningful line on screen (not a prompt, border, or key hint), at most 120 characters.
    static func preview(_ lines: [String]) -> String? {
        for raw in lines.reversed() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let boxy = trimmed.filter { boxChars.contains($0) }.count
            if boxy * 2 >= trimmed.count { continue }
            let s = clean(raw)
            if s.isEmpty { continue }
            if let f = s.first, markers.contains(f), s.dropFirst().trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if trimmed.first.map({ boxChars.contains($0) }) == true { continue }   // prompts and input boxes
            let low = s.lowercased()
            if hints.contains(where: { low.contains($0) }) { continue }
            if s.hasPrefix("?") { continue }
            return String(s.prefix(120))
        }
        return nil
    }
}
