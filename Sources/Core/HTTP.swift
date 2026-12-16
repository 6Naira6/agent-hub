import Foundation

/// A minimal HTTP/1.1 request parser for the remote-control server.
struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]   // lowercased names
    var body: Data

    enum Parse { case incomplete, invalid, complete(HTTPRequest, consumed: Int) }

    static let maxHeader = 16 * 1024
    static let maxBody = 1 << 20

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// Device token: `Authorization: Bearer …`, or `?t=` (EventSource can't set headers).
    var token: String? {
        if let a = header("authorization"), a.lowercased().hasPrefix("bearer ") {
            return String(a.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        return query["t"]
    }

    func json() -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    static func parse(_ data: Data) -> Parse {
        let sep = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: sep) else {
            return data.count > maxHeader ? .invalid : .incomplete
        }
        guard end.lowerBound <= maxHeader,
              let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1."),
              ["GET", "POST", "PUT", "DELETE", "OPTIONS", "HEAD"].contains(String(parts[0])) else { return .invalid }
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { return .invalid }
            headers[l[..<c].trimmingCharacters(in: .whitespaces).lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= maxBody else { return .invalid }
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<(bodyStart + length)]

        let target = String(parts[1])
        let (path, q) = target.firstIndex(of: "?").map { (String(target[..<$0]), String(target[target.index(after: $0)...])) } ?? (target, "")
        var query: [String: String] = [:]
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).replacingOccurrences(of: "+", with: " ") }
            guard let k = kv.first?.removingPercentEncoding else { continue }
            query[k] = kv.count > 1 ? (kv[1].removingPercentEncoding ?? kv[1]) : ""
        }
        let req = HTTPRequest(method: String(parts[0]), path: path.removingPercentEncoding ?? path,
                              query: query, headers: headers, body: Data(body))
        return .complete(req, consumed: bodyStart - data.startIndex + length)
    }
}

enum HTTPResponse {
    static func reason(_ s: Int) -> String {
        [200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
         404: "Not Found", 409: "Conflict", 429: "Too Many Requests", 500: "Internal Server Error"][s] ?? "OK"
    }

    static func make(status: Int = 200, contentType: String, body: Data, headers: [String: String] = [:]) -> Data {
        var h = "HTTP/1.1 \(status) \(reason(status))\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n"
        h += "Connection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) { h += "\(k): \(v)\r\n" }
        var d = Data((h + "\r\n").utf8); d.append(body); return d
    }

    static func json(_ obj: Any, status: Int = 200) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
        return make(status: status, contentType: "application/json", body: body)
    }

    static func error(_ status: Int, _ message: String) -> Data { json(["error": message], status: status) }

    /// Headers that open a Server-Sent Events stream.
    static let eventStreamHead = Data(("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n" +
                                       "Connection: keep-alive\r\nX-Accel-Buffering: no\r\n\r\n").utf8)

    static func event(_ name: String, _ data: String) -> Data {
        let lines = data.split(separator: "\n", omittingEmptySubsequences: false).map { "data: \($0)" }.joined(separator: "\n")
        return Data("event: \(name)\n\(lines)\n\n".utf8)
    }
}
