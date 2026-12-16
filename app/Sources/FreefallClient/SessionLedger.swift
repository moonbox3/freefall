#if FREEFALL_RUST
import SessionFFI
#endif

/// Owned by ClientSession's main queue. No pixels or user text cross the ABI.
final class SessionLedger {
    // A late resend of a complete command must not reopen a consumed ID,
    // including after cancellation. Keep a bounded connection-local window.
    private var recent = Set<String>()
    private var order = [String]()
    private var oldest = 0

    func begin(_ id: String, _ seq: UInt32) -> Bool {
        !recent.contains(id) && register(id, seq)
    }

    func consume(_ id: String, _ seq: UInt32) -> Bool {
        guard transitionToRunning(id, seq) else { return false }
        if order.count < 1024 { order.append(id) }
        else {
            recent.remove(order[oldest])
            order[oldest] = id
            oldest = (oldest + 1) % order.count
        }
        recent.insert(id)
        return true
    }

#if FREEFALL_RUST
    private let handle = ff_new()!
    deinit { ff_free(handle) }
    private var generation: UInt64 = 0
    private func apply(_ op: UInt8, _ key: String, _ seq: UInt32) -> Bool {
        guard !key.utf8.contains(0) else { return false }
        return key.withCString { ff_transition(handle, op, seq, generation, $0) }
    }
    private func register(_ id: String, _ seq: UInt32) -> Bool { apply(0, id, seq) }
    func ready(_ id: String, _ seq: UInt32) -> Bool { apply(1, id, seq) }
    private func transitionToRunning(_ id: String, _ seq: UInt32) -> Bool { apply(2, id, seq) }
    func delta(_ id: String, _ seq: UInt32) -> Bool { apply(7, id, seq) }
    func end(_ id: String, _ seq: UInt32) -> Bool { apply(3, id, seq) }
    func cancel() { _ = ff_transition(handle, 4, 0, generation, nil) }
    func observe(_ seq: UInt32, changed: Bool) -> Bool {
        let next = changed ? generation &+ 1 : generation
        guard ff_transition(handle, 5, seq, next, nil) else { return false }
        generation = next
        return true
    }
    func contains(_ seq: UInt32) -> Bool { ff_transition(handle, 6, seq, generation, nil) }
#else
    // The ordinary Swift package also builds on machines without Cargo.
    private enum Phase { case begun, ready, running }
    private var commands: [String: (UInt32, Phase)] = [:]
    private var frames: [UInt32] = []
    private func register(_ id: String, _ seq: UInt32) -> Bool {
        guard !id.isEmpty, !id.utf8.contains(0), commands[id] == nil,
              seq == 0 || frames.isEmpty || frames.contains(seq) else { return false }
        commands[id] = (seq, .begun)
        return true
    }
    func delta(_ id: String, _ seq: UInt32) -> Bool {
        guard let c = commands[id] else { return false }
        return c == (seq, .begun)
    }
    func ready(_ id: String, _ seq: UInt32) -> Bool {
        guard delta(id, seq) else { return false }
        commands[id] = (seq, .ready)
        return true
    }
    private func transitionToRunning(_ id: String, _ seq: UInt32) -> Bool {
        guard let c = commands[id], c == (seq, .ready) else { return false }
        commands[id] = (seq, .running)
        return true
    }
    func end(_ id: String, _ seq: UInt32) -> Bool {
        guard commands[id]?.0 == seq else { return false }
        commands[id] = nil
        return true
    }
    func cancel() { commands.removeAll() }
    func observe(_ seq: UInt32, changed: Bool) -> Bool {
        if let last = frames.last, last >= seq { return false }
        if changed {
            frames.removeAll(keepingCapacity: true)
            commands = commands.filter { $0.value.0 == 0 }
        }
        frames.append(seq)
        if frames.count > 64 { frames.removeFirst() }
        return true
    }
    func contains(_ seq: UInt32) -> Bool { frames.contains(seq) }
#endif
}
