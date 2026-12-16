import CoreGraphics
import Foundation

/// Quartz global points (Y down), on a monotonic clock. Ordinary pointer
/// movements are straight. The presentation/demo path retains its arc.
public struct Flight: Equatable, Sendable {
    public var start: CGPoint
    public var control: CGPoint
    public var end: CGPoint
    public var duration: Double
    public var startTime: Double

    public enum Pace: String, Sendable { case quick, calm, instant }

    private enum Curve: Equatable, Sendable {
        case arc, spring, smoothstep
        case tracking(velocity: CGPoint, omega: Double)
    }
    private var curve: Curve = .arc

    /// Rates are desktop points per second. Presets use a logarithmic distance
    /// calibrated at 600 points. An explicit rate overrides the preset.
    public static func approach(from start: CGPoint, to target: CGPoint, at time: Double,
                                pace: Pace, reduced: Bool, speed: Double? = nil) -> Flight? {
        let distance = Double(hypot(target.x - start.x, target.y - start.y))
        guard !reduced, distance.isFinite, distance > 0 else { return nil }
        let duration: Double
        if let speed {
            guard (1...5200).contains(speed) else { return nil }
            duration = distance / speed
        } else {
            guard pace != .instant, distance > 4 else { return nil }
            let rate = pace == .quick ? 5200.0 : 2600.0
            duration = 600 * log1p(distance / 100) / log(7.0) / rate
        }
        return Flight(start: start, control: CGPoint(x: (start.x + target.x) / 2, y: (start.y + target.y) / 2),
                      end: target, duration: ceil(duration * 1e9) / 1e9, startTime: time,
                      curve: speed == nil ? .spring : .smoothstep)
    }

    /// Retarget an unfinished, untimed presentation without returning to the
    /// last display sample. Explicitly timed motion always keeps its own rate.
    func retarget(to target: CGPoint, at time: Double, pace: Pace, reduced: Bool,
                  speed: Double?, displayWidth: CGFloat) -> Flight? {
        let origin = sample(at: time)
        if end == target && !finished(at: time) && speed == nil && !reduced && pace != .instant {
            return self
        }
        guard var next = Self.approach(from: origin, to: target, at: time, pace: pace,
                                       reduced: reduced, speed: speed) else { return nil }
        guard !finished(at: time), speed == nil else { return next }
        let dt = max(0, time - startTime)
        let step = Double(hypot(target.x - end.x, target.y - end.y))
        let rate = step / max(0.004, dt)
        let width = max(1, Double(displayWidth))
        if step >= 0.1 * width && (dt > 0.15 || rate > width * (dt <= 0.08 ? 6.2 : 3)) {
            next.curve = .smoothstep
            next.duration = 1.0 / 15
        } else if dt > 0.08 {
            next.duration = 0.16
        } else {
            let previous = sample(at: time - 0.001)
            let velocity = CGPoint(x: (origin.x - previous.x) * 1000, y: (origin.y - previous.y) * 1000)
            let distance = Double(hypot(target.x - origin.x, target.y - origin.y))
            var omega = 33 + 160 * Self.smoothstep((distance - 6) / 25)
            if dt < 0.022 { omega += 280 * Self.smoothstep((rate - 100) / 350) }
            next.curve = .tracking(velocity: velocity, omega: omega)
            next.duration = 16 / omega
        }
        return next
    }

    private static func smoothstep(_ x: Double) -> Double {
        let u = min(1, max(0, x))
        return u * u * (3 - 2 * u)
    }

    public static func plan(from s: CGPoint, to t: CGPoint, at time: Double) -> Flight {
        let dx = t.x - s.x, dy = t.y - s.y
        let d = max(0.001, hypot(dx, dy))
        let mid = CGPoint(x: (s.x + t.x) / 2, y: (s.y + t.y) / 2)
        // The two unit normals of S->T; pick the one pointing up the screen (negative Y).
        var n = CGPoint(x: -dy / d, y: dx / d)
        if n.y > 0 || (n.y == 0 && n.x > 0) { n = CGPoint(x: -n.x, y: -n.y) }
        let lift = Theme.Buddy.arcLift(d)
        let c = CGPoint(x: mid.x + n.x * lift, y: mid.y + n.y * lift)
        return Flight(start: s, control: c, end: t, duration: Theme.Buddy.flightDuration(d), startTime: time)
    }

    public static func easeInOutCubic(_ u: Double) -> Double {
        u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
    }

    /// Linear progress 0...1 at `time`.
    public func progress(at time: Double) -> Double { min(max((time - startTime) / duration, 0), 1) }
    public func finished(at time: Double) -> Bool { time >= startTime + duration }

    public func point(_ e: Double) -> CGPoint {
        let a = (1 - e) * (1 - e), b = 2 * (1 - e) * e, c = e * e
        return CGPoint(x: a * start.x + b * control.x + c * end.x, y: a * start.y + b * control.y + c * end.y)
    }

    public func tangent(_ e: Double) -> CGPoint {
        CGPoint(x: 2 * (1 - e) * (control.x - start.x) + 2 * e * (end.x - control.x),
                y: 2 * (1 - e) * (control.y - start.y) + 2 * e * (end.y - control.y))
    }

    func sample(at time: Double) -> CGPoint {
        guard time > startTime else { return start }
        guard !finished(at: time) else { return end }
        let u = progress(at: time)
        let fraction: Double
        switch curve {
        case .arc: return point(Self.easeInOutCubic(u))
        case .smoothstep: fraction = Self.smoothstep(u)
        case .spring: fraction = (1 - (1 + 7 * u) * exp(-7 * u)) / (1 - 8 * exp(-7.0))
        case .tracking(let v, let omega):
            let t = time - startTime
            let decay = exp(-omega * t)
            func coordinate(_ start: Double, _ end: Double, _ velocity: Double) -> Double {
                let delta = start - end
                return end + (delta + (velocity + omega * delta) * t) * decay
            }
            return CGPoint(x: coordinate(start.x, end.x, v.x), y: coordinate(start.y, end.y, v.y))
        }
        return CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
    }

    /// Position, tilt (degrees) and scale of the Drop at `time`.
    public func pose(at time: Double) -> (point: CGPoint, tilt: Double, scale: Double) {
        let u = progress(at: time)
        let e = Self.easeInOutCubic(u)
        let tan = tangent(e)
        // Rotate toward travel; the Drop's tip points up-left (-135 deg) at rest.
        var angle = atan2(tan.y, tan.x) * 180 / .pi + 135
        while angle > 180 { angle -= 360 }
        while angle < -180 { angle += 360 }
        let w = sin(.pi * u)
        let tilt = max(-Theme.Buddy.maxTilt, min(Theme.Buddy.maxTilt, angle * w))
        return (sample(at: time), tilt, 1 + 0.12 * w)
    }

    /// Trail samples behind the Drop: (point, diameter, opacity), newest first.
    public func trail(at time: Double) -> [(CGPoint, CGFloat, Double)] {
        guard !finished(at: time) else { return [] }
        var out: [(CGPoint, CGFloat, Double)] = []
        let n = Theme.Buddy.trailSamples
        for i in 1...n {
            let t = time - Double(i) * Theme.Buddy.trailStep
            guard t > startTime else { break }
            let k = Double(i - 1) / Double(n - 1)
            out.append((sample(at: t), CGFloat(7 - 6 * k), 0.45 * (1 - k)))
        }
        return out
    }
}
