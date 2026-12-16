import Foundation

/// Small helpers for reading large JSONL logs without loading them whole.
enum FileScan {
    /// Complete lines from the first `bytes` of a file.
    static func headLines(_ url: URL, bytes: Int = 256 * 1024) -> [Substring] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: bytes)) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if data.count == bytes, let nl = text.lastIndex(of: "\n") { text = String(text[..<nl]) }
        return text.split(separator: "\n", omittingEmptySubsequences: true)
    }

    /// Complete lines from the last `bytes` of a file.
    static func tailLines(_ url: URL, bytes: Int = 512 * 1024) -> [Substring] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? h.seek(toOffset: start)
        let data = (try? h.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let nl = text.firstIndex(of: "\n") { text = String(text[text.index(after: nl)...]) }
        return text.split(separator: "\n", omittingEmptySubsequences: true)
    }

    /// Stream every line of a file in 1 MB chunks. Return false from `body` to stop.
    static func forEachLine(_ url: URL, _ body: (Substring) -> Bool) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        var carry = Data()
        while true {
            let chunk = (try? h.read(upToCount: 1 << 20)) ?? Data()
            if chunk.isEmpty { break }
            carry.append(chunk)
            guard let lastNL = carry.lastIndex(of: 0x0A) else { continue }
            let text = String(decoding: carry[carry.startIndex..<lastNL], as: UTF8.self)
            carry = Data(carry[carry.index(after: lastNL)...])
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                if !body(line) { return }
            }
        }
        if !carry.isEmpty {
            _ = body(Substring(String(decoding: carry, as: UTF8.self)))
        }
    }

    static func json(_ line: Substring) -> [String: Any]? {
        guard let d = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func files(under root: URL, ext: String, recursive: Bool) -> [URL] {
        let fm = FileManager.default
        if !recursive {
            let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            return items.filter { $0.pathExtension == ext }
        }
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for case let u as URL in e where u.pathExtension == ext { out.append(u) }
        return out
    }

    static func mtime(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    // MARK: dates

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let sqlFormats: [DateFormatter] = ["yyyy-MM-dd HH:mm:ss.SSSSSSxxx", "yyyy-MM-dd HH:mm:ssxxx", "yyyy-MM-dd HH:mm:ss"].map {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = $0; return f
    }

    static func date(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if let d = isoFrac.date(from: s) ?? iso.date(from: s) { return d }
        // Trim excess fractional digits (e.g. 2026-08-26T13:21:01.92044Z has 5, fine; 9-digit nanos are not).
        for f in sqlFormats { if let d = f.date(from: s) { return d } }
        return nil
    }

    /// Collapse whitespace and cap length, for one-line titles.
    static func oneLine(_ s: String, max: Int = 110) -> String {
        // Drop XML-ish wrapper tags some CLIs insert (e.g. <pasted_content …>).
        let stripped = s.replacingOccurrences(of: "<[^<>\\n]{1,80}>", with: " ", options: .regularExpression)
        let t = stripped.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return t.count > max ? String(t.prefix(max - 1)) + "…" : t
    }
}
