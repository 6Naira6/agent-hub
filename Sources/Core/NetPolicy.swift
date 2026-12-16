import Foundation

/// Which addresses may talk to the remote server, and what addresses this Mac has.
enum NetPolicy {
    static func clean(_ ip: String) -> String {
        var s = ip.lowercased()
        if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) }
        if s.hasPrefix("::ffff:"), s.contains(".") { s = String(s.dropFirst(7)) }
        return s
    }

    static func ipv4(_ s: String) -> [Int]? {
        let p = s.split(separator: ".").compactMap { Int($0) }
        return p.count == 4 && p.allSatisfy { (0...255).contains($0) } ? p : nil
    }

    /// Tailscale addresses: 100.64.0.0/10 and fd7a:115c:a1e0::/48.
    static func isTailscale(_ ip: String) -> Bool {
        let s = clean(ip)
        if let p = ipv4(s) { return p[0] == 100 && (64...127).contains(p[1]) }
        return s.hasPrefix("fd7a:115c:a1e0:")
    }

    static func isLoopback(_ ip: String) -> Bool {
        let s = clean(ip)
        return s == "::1" || (ipv4(s)?[0] == 127)
    }

    static func allows(_ ip: String, allowOther: Bool) -> Bool {
        isLoopback(ip) || isTailscale(ip) || allowOther
    }

    /// IPv4 addresses on this Mac's interfaces (excluding loopback).
    static func interfaceAddresses() -> [(name: String, ip: String)] {
        var out: [(String, String)] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if !isLoopback(ip) { out.append((String(cString: p.pointee.ifa_name), ip)) }
        }
        return out
    }

    static func tailscaleAddress() -> String? { interfaceAddresses().first { isTailscale($0.ip) }?.ip }
    static func lanAddress() -> String? {
        interfaceAddresses().first { !isTailscale($0.ip) && ($0.name.hasPrefix("en")) }?.ip
    }
}

/// Recent terminal output kept for phones that connect mid-session.
struct ByteRing {
    let capacity: Int
    private(set) var data = Data()

    init(capacity: Int) { self.capacity = capacity }

    mutating func append(_ d: Data) {
        data.append(d)
        // Trim in batches (amortised), and start at a line boundary so the replay isn't mid-sequence.
        guard data.count > capacity + capacity / 2 else { return }
        var cut = data.count - capacity
        if let nl = data[(data.startIndex + cut)...].firstIndex(of: 0x0A) { cut = nl - data.startIndex + 1 }
        data = Data(data[(data.startIndex + cut)...])
    }

    func snapshot() -> Data { data }
}
