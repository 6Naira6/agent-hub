import Foundation
import Combine

/// One box on the Flow canvas.
struct FlowNode: Codable, Equatable {
    var agent: UUID
    var x: Double
    var y: Double
}

/// A lead → subagent line.
struct FlowLink: Codable, Hashable {
    var from: UUID
    var to: UUID
}

/// A named canvas of agents and the lead → subagent lines between them.
struct Flow: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var nodes: [FlowNode] = []
    var links: [FlowLink] = []

    func has(_ agent: UUID) -> Bool { nodes.contains { $0.agent == agent } }
    func children(of a: UUID) -> [UUID] { links.filter { $0.from == a }.map(\.to) }
    func parents(of a: UUID) -> [UUID] { links.filter { $0.to == a }.map(\.from) }

    /// Agents with no lead, in canvas order.
    func roots() -> [UUID] { nodes.map(\.agent).filter { parents(of: $0).isEmpty } }

    /// Everything below `a`, breadth first, without duplicates.
    func descendants(of a: UUID) -> [UUID] {
        var out: [UUID] = [], queue = children(of: a)
        while !queue.isEmpty {
            let n = queue.removeFirst()
            if n == a || out.contains(n) { continue }
            out.append(n); queue += children(of: n)
        }
        return out
    }

    /// True if adding from → to would make an agent its own (sub-)subagent.
    func wouldCycle(_ from: UUID, _ to: UUID) -> Bool {
        from == to || descendants(of: to).contains(from)
    }

    /// Adds a line; false when it would be a self link, a duplicate, a loop, or an agent isn't on the canvas.
    @discardableResult
    mutating func link(_ from: UUID, _ to: UUID) -> Bool {
        guard has(from), has(to), !links.contains(FlowLink(from: from, to: to)), !wouldCycle(from, to) else { return false }
        links.append(FlowLink(from: from, to: to))
        return true
    }

    mutating func unlink(_ l: FlowLink) { links.removeAll { $0 == l } }

    mutating func remove(agent: UUID) {
        nodes.removeAll { $0.agent == agent }
        links.removeAll { $0.from == agent || $0.to == agent }
    }
}

/// Saved flows, in flows.json next to agents.json.
final class FlowStore: ObservableObject {
    @Published private(set) var flows: [Flow] = []
    let fileURL: URL

    static var defaultURL: URL {
        if let custom = ProcessInfo.processInfo.environment["AGENTHUB_FLOWS"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return AgentStore.defaultURL.deletingLastPathComponent().appendingPathComponent("flows.json")
    }

    init(fileURL: URL = FlowStore.defaultURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL), let list = try? JSONDecoder().decode([Flow].self, from: data) {
            flows = list
        }
    }

    private func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(flows) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    func flow(_ id: UUID?) -> Flow? { flows.first { $0.id == id } }

    @discardableResult
    func add(_ f: Flow) -> Flow { flows.append(f); save(); return f }

    func update(_ f: Flow) {
        guard let i = flows.firstIndex(where: { $0.id == f.id }) else { return }
        if flows[i] != f { flows[i] = f; save() }
    }

    func delete(_ id: UUID) { flows.removeAll { $0.id == id }; save() }

    /// Drops agents that no longer exist from every flow.
    func prune(keeping ids: Set<UUID>) {
        var changed = false
        for i in flows.indices {
            for n in flows[i].nodes where !ids.contains(n.agent) { flows[i].remove(agent: n.agent); changed = true }
        }
        if changed { save() }
    }

    /// A lead may command an agent only if some flow draws a line from the lead to it.
    func canDelegate(_ lead: UUID, _ sub: UUID) -> Bool {
        flows.contains { $0.links.contains(FlowLink(from: lead, to: sub)) }
    }

    /// Has at least one line to or from it in some flow.
    func isInTeam(_ id: UUID) -> Bool {
        flows.contains { $0.links.contains { $0.from == id || $0.to == id } }
    }

    /// Direct subagents of `lead` across all flows, without duplicates.
    func subagents(of lead: UUID) -> [UUID] {
        var out: [UUID] = []
        for f in flows { for c in f.children(of: lead) where !out.contains(c) { out.append(c) } }
        return out
    }
}
