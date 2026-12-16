import Foundation
import Combine

/// The saved list of agents. Persists to agents.json on every change.
final class AgentStore: ObservableObject {
    @Published private(set) var agents: [Agent] = []
    let fileURL: URL

    static var defaultURL: URL {
        if let custom = ProcessInfo.processInfo.environment["AGENTHUB_STORE"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Agent Hub/agents.json")
    }

    init(fileURL: URL = AgentStore.defaultURL) {
        self.fileURL = fileURL
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else { agents = []; return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let list = try? dec.decode([Agent].self, from: data) {
            agents = list
        } else {
            // Keep the unreadable file for the user instead of overwriting it.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            agents = []
        }
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(agents) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    func agent(_ id: UUID?) -> Agent? { agents.first { $0.id == id } }

    @discardableResult
    func add(_ a: Agent) -> Agent { agents.append(a); save(); return a }

    func update(_ a: Agent) {
        guard let i = agents.firstIndex(where: { $0.id == a.id }) else { return }
        agents[i] = a; save()
    }

    func rename(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, var a = agent(id) else { return }
        a.name = n; update(a)
    }

    @discardableResult
    func duplicate(_ id: UUID) -> Agent? {
        guard var a = agent(id), let i = agents.firstIndex(where: { $0.id == id }) else { return nil }
        a.id = UUID(); a.name = uniqueName(a.name + " copy"); a.createdAt = Date()
        agents.insert(a, at: i + 1); save(); return a
    }

    func remove(_ id: UUID) { agents.removeAll { $0.id == id }; save() }

    func move(_ id: UUID, by offset: Int) {
        guard let i = agents.firstIndex(where: { $0.id == id }) else { return }
        // Move within the same provider group.
        let p = agents[i].provider
        let same = agents.indices.filter { agents[$0].provider == p }
        guard let pos = same.firstIndex(of: i), same.indices.contains(pos + offset) else { return }
        agents.swapAt(i, same[pos + offset]); save()
    }

    func uniqueName(_ base: String) -> String {
        let names = Set(agents.map { $0.name })
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}
