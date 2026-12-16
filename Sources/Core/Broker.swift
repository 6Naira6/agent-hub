import Foundation

/// Routes tasks from leads to subagents and replies back. Knows nothing about terminals.
/// A subagent's reply goes to whoever asked it most recently.
final class Broker {
    private struct Ask { let lead: UUID; let sub: UUID; var waiter: ((String?) -> Void)? }
    private var asks: [UUID: Ask] = [:]
    private var latest: [UUID: UUID] = [:]            // sub → ask id
    private var boxes: [UUID: [(from: UUID, text: String)]] = [:]

    static let replyHelp = "agenthub reply \"<your answer>\""

    func taskText(_ task: String, from leadName: String) -> String {
        task.trimmingCharacters(in: .whitespacesAndNewlines)
            + "\n\n(Task from your lead agent \"\(leadName)\" via Agent Hub. When you are done, send your answer back by running this shell command: \(Broker.replyHelp))"
    }

    /// Records a new ask; replies from `sub` now go to `lead`.
    func ask(lead: UUID, sub: UUID) -> UUID {
        let id = UUID()
        asks[id] = Ask(lead: lead, sub: sub, waiter: nil)
        latest[sub] = id
        return id
    }

    /// Calls `done` with the reply, or nil after `timeout`. A reply after that goes to the inbox.
    func waitReply(ask id: UUID, timeout: TimeInterval, _ done: @escaping (String?) -> Void) {
        guard asks[id] != nil else { done(nil); return }
        asks[id]?.waiter = done
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self = self, let w = self.asks[id]?.waiter else { return }
            self.asks[id]?.waiter = nil
            w(nil)
        }
    }

    /// Delivers a reply; returns the lead it went to, or nil if nobody asked.
    @discardableResult
    func reply(from sub: UUID, text: String) -> UUID? {
        guard let id = latest[sub], let a = asks[id] else { return nil }
        if let w = a.waiter {
            asks[id]?.waiter = nil
            w(text)
        } else {
            boxes[a.lead, default: []].append((from: sub, text: text))
        }
        return a.lead
    }

    /// Replies that arrived with nobody waiting; reading empties the inbox.
    func inbox(of lead: UUID) -> [(from: UUID, text: String)] {
        defer { boxes[lead] = nil }
        return boxes[lead] ?? []
    }

    /// Forget an agent (deleted): its pending asks and inbox.
    func forget(_ agent: UUID) {
        for (k, a) in asks where a.lead == agent || a.sub == agent { asks[k] = nil }
        latest = latest.filter { $0.key != agent && asks[$0.value] != nil }
        boxes[agent] = nil
    }
}
