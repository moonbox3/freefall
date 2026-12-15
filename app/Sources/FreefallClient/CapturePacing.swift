import Foundation

/// Only the capture queue mutates this policy. Idle callbacks have no host
/// timestamp and cannot satisfy a request for evidence after an input.
struct CapturePacing {
    private var after: UInt64?
    private var burstUntil = -Double.infinity
    private var lastSample: UInt64 = 0

    mutating func request(after ticks: UInt64, now: Double) {
        after = max(after ?? 0, ticks)
        burstUntil = now + 0.5
    }

    func delay(now: Double, lastSent: Double, fps: Double) -> Double {
        guard after == nil, now >= burstUntil, lastSent >= 0 else { return 0 }
        return max(0, lastSent + 1 / max(1, fps) - now)
    }

    mutating func eligible(ticks: UInt64?, now: Double, lastSent: Double, fps: Double) -> Bool {
        if let ticks {
            guard ticks > lastSample else { return false }
            lastSample = ticks
        }
        if let after { return ticks.map { $0 > after } ?? false }
        return delay(now: now, lastSent: lastSent, fps: fps) == 0
    }

    var needsEvidence: Bool { after != nil }
    mutating func sent(ticks: UInt64?) {
        if let after, let ticks, ticks > after { self.after = nil }
    }
}

/// The producer never blocks on image encoding. Only the newest pending
/// sample is retained. A new drain is scheduled only on the idle transition.
final class LatestSample<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Value?
    private var draining = false

    func offer(_ value: Value, replace: Bool = true) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if replace || pending == nil { pending = value }
        guard !draining else { return false }
        draining = true
        return true
    }

    func take() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        let value = pending
        pending = nil
        if value == nil { draining = false }
        return value
    }
}
