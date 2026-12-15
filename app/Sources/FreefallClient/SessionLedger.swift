#if FREEFALL_RUST
import SessionFFI
#endif

/// Owned by ClientSession's main queue. No pixels or user text cross the ABI.
final class SessionLedger {
#if FREEFALL_RUST
    private let handle = ff_new()!
    deinit { ff_free(handle) }
    private var generation: UInt64 = 0
    private func apply(_ op: UInt8, _ key: String, _ seq: UInt32) -> Bool {
        guard !key.utf8.contains(0) else { return false }
        return key.withCString { ff_transition(handle, op, seq, generation, $0) }
    }
    func begin(_ id: String, _ seq: UInt32) -> Bool { apply(0, id, seq) }
    func ready(_ id: String, _ seq: UInt32) -> Bool { apply(1, id, seq) }
    func consume(_ id: String, _ seq: UInt32) -> Bool { apply(2, id, seq) }
    func end(_ id: String) { _ = apply(3, id, 0) }
    func cancel() { _ = ff_transition(handle, 4, 0, generation, nil) }
    func observe(_ seq: UInt32, changed: Bool) -> Bool {
        if changed { generation &+= 1 }
        return ff_transition(handle, 5, seq, generation, nil)
    }
    func contains(_ seq: UInt32) -> Bool { ff_transition(handle, 6, seq, generation, nil) }
#else
    // The ordinary Swift package also builds on machines without Cargo.
    private enum Phase { case begun, ready, running }
    private var commands: [String: (UInt32, Phase)] = [:]
    private var frames: [UInt32] = []
    func begin(_ id: String, _ seq: UInt32) -> Bool {
        guard !id.isEmpty, !id.utf8.contains(0), commands[id] == nil else { return false }
        commands[id] = (seq, .begun)
        return true
    }
    func ready(_ id: String, _ seq: UInt32) -> Bool {
        guard let c = commands[id], c == (seq, .begun) else { return false }
        commands[id] = (seq, .ready)
        return true
    }
    func consume(_ id: String, _ seq: UInt32) -> Bool {
        guard let c = commands[id], c == (seq, .ready) else { return false }
        commands[id] = (seq, .running)
        return true
    }
    func end(_ id: String) { commands[id] = nil }
    func cancel() { commands.removeAll() }
    func observe(_ seq: UInt32, changed: Bool) -> Bool {
        if let last = frames.last, last >= seq { return false }
        if changed { frames.removeAll(keepingCapacity: true) }
        frames.append(seq)
        if frames.count > 64 { frames.removeFirst() }
        return true
    }
    func contains(_ seq: UInt32) -> Bool { frames.contains(seq) }
#endif
}
