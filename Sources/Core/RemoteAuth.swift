import Foundation
import CryptoKit

/// Pairing codes and per-device tokens for remote access. Tokens are only ever stored hashed.
final class RemoteAuth {
    struct Device: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var tokenHash: String
        var pairedAt: Date
        var lastSeen: Date?
    }
    enum PairError: Error, Equatable { case badCode, expired, rateLimited }

    static let codeLifetime: TimeInterval = 300
    static let maxAttemptsPerMinute = 10
    private static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")   // no 0/O/1/I/L

    let fileURL: URL
    private let now: () -> Date
    private let lock = NSLock()
    private var _devices: [Device] = []
    private var pending: (code: String, expires: Date)?
    private var attempts: [Date] = []
    var onChange: (() -> Void)?

    var devices: [Device] { lock.lock(); defer { lock.unlock() }; return _devices }
    var currentCode: (code: String, expires: Date)? { lock.lock(); defer { lock.unlock() }; return pending }

    init(fileURL: URL, now: @escaping () -> Date = Date.init) {
        self.fileURL = fileURL
        self.now = now
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: fileURL), let list = try? dec.decode([Device].self, from: d) { _devices = list }
    }

    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    func newPairCode() -> String {
        var rng = SystemRandomNumberGenerator()
        let code = String((0..<8).map { _ in Self.alphabet.randomElement(using: &rng)! })
        lock.lock(); pending = (code, now().addingTimeInterval(Self.codeLifetime)); lock.unlock()
        onChange?()
        return code
    }

    func cancelPairCode() { lock.lock(); pending = nil; lock.unlock(); onChange?() }

    func pair(code: String, deviceName: String) -> Result<String, PairError> {
        lock.lock()
        let t = now()
        attempts = attempts.filter { t.timeIntervalSince($0) < 60 }
        guard attempts.count < Self.maxAttemptsPerMinute else { lock.unlock(); return .failure(.rateLimited) }
        attempts.append(t)
        guard let p = pending, p.code == code.uppercased().trimmingCharacters(in: .whitespaces) else { lock.unlock(); return .failure(.badCode) }
        guard t < p.expires else { pending = nil; lock.unlock(); return .failure(.expired) }
        pending = nil
        let token = Self.randomToken()
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        _devices.append(Device(id: UUID().uuidString, name: String((name.isEmpty ? "Phone" : name).prefix(60)),
                               tokenHash: Self.hash(token), pairedAt: t, lastSeen: t))
        saveLocked()
        lock.unlock()
        onChange?()
        return .success(token)
    }

    /// The device a token belongs to (and marks it seen), or nil.
    func device(forToken token: String?) -> Device? {
        guard let token = token, !token.isEmpty else { return nil }
        let h = Self.hash(token)
        lock.lock(); defer { lock.unlock() }
        guard let i = _devices.firstIndex(where: { $0.tokenHash == h }) else { return nil }
        let t = now()
        if (_devices[i].lastSeen.map { t.timeIntervalSince($0) > 60 } ?? true) {
            _devices[i].lastSeen = t
            saveLocked()
            DispatchQueue.main.async { self.onChange?() }
        }
        return _devices[i]
    }

    func revoke(id: String) {
        lock.lock(); _devices.removeAll { $0.id == id }; saveLocked(); lock.unlock()
        onChange?()
    }

    private func saveLocked() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(_devices) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: fileURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
