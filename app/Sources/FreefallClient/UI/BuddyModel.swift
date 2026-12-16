import AppKit
import Combine
import FreefallCore
import QuartzCore
import SwiftUI

/// State of the companion and everything around it (label pill, bubble,
/// confirmation pill, ink). Positions are Quartz global points. Advanced on
/// demand by `OverlayController`; views read `pose` and the published fields.
public final class BuddyModel: ObservableObject {
    public struct Pose: Equatable {
        public var tip: CGPoint = .zero
        public var tilt: Double = 0
        public var scale: Double = 1
        public var breath: Double = 0  // 0...1
        public var trail: [TrailDot] = []
        public var shake: CGFloat = 0
        public var time: Double = 0
    }

    public struct TrailDot: Equatable, Identifiable {
        public var id: Int
        public var point: CGPoint
        public var size: CGFloat
        public var alpha: Double
    }

    public struct Bubble: Equatable {
        public var text: String
        public var start: Double
        /// Characters visible at `time` (type-on 22 ms per char, capped 0.9 s).
        public func visible(at time: Double) -> Int {
            let per = min(0.022, 0.9 / Double(max(1, text.count)))
            return min(text.count, max(0, Int((time - start) / per)))
        }
        public func expired(at time: Double) -> Bool {
            let typed = min(0.9, 0.022 * Double(text.count))
            let words = Double(text.split(separator: " ").count)
            return time > start + typed + 3 + 0.04 * words + Theme.Duration.slow
        }
        public func opacity(at time: Double) -> Double {
            let typed = min(0.9, 0.022 * Double(text.count))
            let words = Double(text.split(separator: " ").count)
            let fadeStart = start + typed + 3 + 0.04 * words
            return time < fadeStart ? 1 : max(0, 1 - (time - fadeStart) / Theme.Duration.slow)
        }
    }

    public struct Confirm: Equatable {
        public var id: String
        public var summary: String
        public var total: Double
        public var start: Double
        public var pausedFor: Double = 0
        public var hoverStart: Double?
        public func remaining(at time: Double) -> Double {
            let paused = pausedFor + (hoverStart.map { time - $0 } ?? 0)
            return max(0, total - (time - start - paused))
        }
    }

    /// A drawing on the overlay. Shapes: circle, rect (inspect), highlight,
    /// arrow (from `rect.origin` to `end`), label (a bubble next to `rect`),
    /// text. Fades out over its last `fade` seconds.
    public struct Ink: Identifiable, Equatable {
        public var id = UUID()
        public var shape: String
        public var rect: CGRect  // global points
        public var color: Color
        public var until: Double
        public var text: String?
        /// Arrow head, global points.
        public var end: CGPoint?
        /// Draw only inside these rects (the target app's windows, global
        /// points); nil draws anywhere.
        public var clip: [CGRect]?
        public var fade: Double = 0.8
        var points: [CGPoint] = []
        var lineWidth: CGFloat = 3
        var start: Double?

        func visibleFraction(at time: Double, reduced: Bool) -> CGFloat {
            guard !reduced, let start else { return 1 }
            let duration = min(0.4, max(0.08, hypot(rect.width, rect.height) / 1400))
            return min(1, max(0, (time - start) / duration))
        }

        public func opacity(at t: Double) -> Double {
            guard fade > 0 else { return t < until ? 1 : 0 }
            return max(0, min(1, (until - t) / fade))
        }
    }

    /// How long Guide ink and points stay up (seconds), fading at the end.
    public static let guideInkSeconds = 6.0

    @Published public var state: BuddyState = .idle
    @Published public var labelText: String = ""
    @Published public private(set) var pose = Pose()
    @Published public var bubble: Bubble?
    @Published public var confirm: Confirm?
    @Published public var micLevel: Double = 0
    @Published public var ink: [Ink] = []
    @Published var board = CanvasBoard()
    @Published var cursorStyle: CursorStyle = .arrow
    var pace: Flight.Pace = .quick
    enum CursorStyle: String { case arrow, ring, drop }

    @Published private(set) var proposalMark: Ink?
    private var proposal: (id: String, seq: UInt32, mapping: Mapping, expires: Double)?

    /// The preview is inert. It never shares the companion's trajectory, the
    /// landing callback, or the editable drawing history.
    func commandPreview(_ event: CommandProgress, mapping: Mapping?, clip: [CGRect]?) {
        if event.phase == "begin" {
            clearCommandPreview()
            guard let mapping else { return }
            objectWillChange.send()  // Even a proposal without a visible mark expires.
            proposal = (event.cmd_id, event.frame_seq, mapping, Self.now + 3)
        }
        guard let proposal, proposal.id == event.cmd_id, proposal.seq == event.frame_seq else { return }
        guard event.phase == "begin" || event.phase == "delta",
              let mapping, mapping == proposal.mapping else { clearCommandPreview(); return }
        guard let x = event.target_x, let y = event.target_y,
              (0..<mapping.shotW).contains(x), (0..<mapping.shotH).contains(y) else {
            if proposalMark != nil { proposalMark = nil }
            return
        }
        let point = mapping.toGlobal(Double(x), Double(y))
        let target = CGPoint(x: point.x, y: point.y)
        guard clip?.contains(where: { $0.contains(target) }) != false else {
            clearCommandPreview()
            return
        }
        let rect = CGRect(origin: target, size: .zero).insetBy(dx: -12, dy: -12)
        if proposalMark?.rect != rect || proposalMark?.clip != clip {
            proposalMark = Ink(shape: "preview", rect: rect, color: Theme.Palette.sky, until: proposal.expires,
                               clip: clip, fade: Theme.Duration.fast)
        }
    }

    func clearCommandPreview() {
        if proposalMark != nil { proposalMark = nil }
        proposal = nil
    }

    var hasCanvas: Bool { board.active || !ink.isEmpty || proposal != nil }
    func refreshCanvas(mapping: Mapping, clip: [CGRect]?) {
        if let proposal, proposal.mapping != mapping || (proposalMark != nil && proposalMark?.clip != clip) {
            clearCommandPreview()
        }
        if board.mapping != mapping || board.clip != clip {
            if let old = board.mapping, old != mapping { ink.removeAll() }
            board.refresh(mapping, clip)
        }
        for index in ink.indices where ink[index].clip != nil && ink[index].clip != clip {
            ink[index].clip = clip
        }
    }

    func resetCanvas() {
        clearInk()
        cancelFlight()
    }

    public func setCursorSpeed(_ speed: Double) {
        pace = speed < 0.25 ? .calm : (speed >= 0.75 ? .instant : .quick)
    }

    func configureCursor(_ text: String) -> Bool {
        let tokens = text.split(whereSeparator: { $0.isWhitespace })
        guard tokens.count == 2 else { return false }
        let value = String(tokens[1])
        if let style = CursorStyle(rawValue: value) { cursorStyle = style }
        else if let pace = Flight.Pace(rawValue: value) { self.pace = pace }
        else { return false }
        return true
    }
    @Published public var visible = true
    @Published private(set) var liveCursor = false
    private var tour: CursorTour?

    /// One initial placement on the active display. Never follow the user.
    public func setLiveCursor(_ enabled: Bool) {
        liveCursor = enabled
        if !enabled { stopCursorDemo(); return }
        guard visible, confirm == nil, landing == nil, flight == nil, tour == nil else { return }
        let display = Displays.containing(Displays.pointer) ?? Displays.main
        let target = CGPoint(x: display.x + 0.72 * display.widthPt, y: display.y + 0.35 * display.heightPt)
        previewTarget(target)
    }

    /// A preview owns no input, model turn, audio session, or landing callback.
    public func playCursorDemo() {
        let display = Displays.containing(Displays.pointer) ?? Displays.main
        playCursorDemo(in: CGRect(x: display.x, y: display.y, width: display.widthPt, height: display.heightPt),
                       now: Self.now, reduced: Theme.Motion.reduce)
    }

    func playCursorDemo(in bounds: CGRect, now: Double, reduced: Bool) {
        guard visible, confirm == nil, landing == nil, flightCompletion == nil, !bounds.isEmpty else { return }
        cancelFlight()
        let demo = CursorTour(bounds: bounds, start: now, reduced: reduced)
        tour = demo
        pose.tip = demo.point(at: now)
    }

    public func stopCursorDemo() {
        guard tour != nil else { return }
        tour = nil
        ripple = nil
    }
    @Published public private(set) var burstStart: Double?
    @Published public private(set) var ripple: (point: CGPoint, time: Double)? {
        didSet {}
    }

    /// Global frame of the visible pill (for click routing), set by the view.
    public var pillRect: CGRect?
    public var onStop: (() -> Void)?
    var onConfirmExpired: ((String) -> Void)?
    public var onConfirm: ((String, Bool) -> Void)?

    private var previewingTarget = false
    var flight: Flight?
    private var landing: (due: Double, action: () -> Void)?
    private var flightCompletion: (id: UUID, resume: () -> Void)?
    var lastAdvance: Double = 0
    var lastStateChange: Double = 0
    var errorStart: Double?
    var stateReset: Double?
    var rawLevel: Double = 0

    public init() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        pose.tip = CGPoint(x: bounds.midX, y: bounds.minY + 80)
    }

    // The agent owns this position. Human pointer movement is used only
    // for hit testing the overlay controls, never to steer the agent.
    var showsCursor: Bool {
        guard visible else { return false }
        if liveCursor || tour != nil || flight != nil || holdUntil != nil || bubble != nil || confirm != nil { return true }
        return state == .error || state == .paused
    }

    func restorePositionIfNeeded(on displays: [CGRect]) {
        guard let primary = displays.first, !displays.contains(where: { $0.contains(pose.tip) }) else { return }
        pose.tip = CGPoint(x: primary.midX, y: primary.minY + 80)
    }

    public static var now: Double { CACurrentMediaTime() }

    // MARK: - Commands from the session

    public func setLabel(_ label: String, detail: String? = nil) {
        let s = BuddyState(label: label)
        set(state: s, text: s == .working ? String((detail ?? label).prefix(28)) : (s == .idle ? "" : label))
    }

    public func set(state s: BuddyState, text: String? = nil) {
        let changed = s != state
        state = s
        labelText = text ?? s.word
        if changed {
            lastStateChange = Self.now
            Announcer.shared.announce("Freefall is \(labelText.isEmpty ? "idle" : labelText)")
        }
        errorStart = s == .error ? Self.now : nil
        if s == .done { burstStart = Self.now }
        stateReset = (s == .error || s == .done) ? Self.now + 4 : nil
        if s != .waiting, let c = confirm {
            // Never drop a pending confirmation silently: the brain is blocked
            // on the reply. Leaving the waiting state answers no.
            confirm = nil
            onConfirm?(c.id, false)
        }
    }

    public func showError(_ text: String) { set(state: .error, text: String(text.prefix(40))) }

    public func say(_ text: String) { bubble = Bubble(text: text, start: Self.now) }

    public func requestConfirm(id: String, summary: String, countdown: Double) {
        stopCursorDemo()
        confirm = Confirm(id: id, summary: summary, total: max(1, countdown), start: Self.now)
        set(state: .waiting, text: "Waiting for you")
        Announcer.shared.announce("Freefall wants to \(summary.lowercased()) in \(Int(countdown)) seconds", high: true)
    }

    public func answerConfirm(_ approved: Bool) {
        guard let c = confirm else { return }
        confirm = nil
        onConfirm?(c.id, approved)
        set(state: approved ? .working : .idle)
    }

    public func hoverConfirm(_ inside: Bool) {
        guard var c = confirm else { return }
        let t = Self.now
        if inside, c.hoverStart == nil { c.hoverStart = t }
        if !inside, let h = c.hoverStart { c.pausedFor += t - h; c.hoverStart = nil }
        confirm = c
    }

    public func setMicLevel(_ level: Double) { rawLevel = min(1, max(0, level)) }

    public func draw(_ i: Ink) {
        ink.append(i)
        if ink.count > 64 { ink.removeFirst(ink.count - 64) }
    }

    /// `clear`, and Esc: every drawing goes at once.
    public func clearInk() {
        stopCursorDemo()
        if !ink.isEmpty { ink.removeAll() }
        clearCommandPreview()
        board = CanvasBoard()
        holdUntil = nil
    }

    /// Keep the target visible during a Guide point or after an action.
    public private(set) var holdUntil: Double?

    /// Guide: fly to a target and stay there for `hold` seconds. The user's
    /// real pointer never moves: only the overlay does.
    public func point(to target: CGPoint, hold: Double = BuddyModel.guideInkSeconds, speed: Double? = nil) {
        if let speed, !speed.isFinite || speed < 1 { return }
        startFlight(to: target, speed: speed, hold: hold, then: nil)
    }

    /// A replacement or physical takeover revokes pending input callbacks.
    /// Waiters on flyAndLand must still be resumed, even when interrupted.
    public func cancelFlight() {
        stopCursorDemo()
        flight = nil
        previewingTarget = false
        landing = nil
        holdUntil = nil
        ripple = nil
        pose.tilt = 0
        pose.scale = 1
        pose.trail = []
        let completion = flightCompletion
        flightCompletion = nil
        completion?.resume()
    }

    func previewTarget(_ target: CGPoint) {
        guard landing == nil else { return }
        fly(to: target)
        previewingTarget = true
    }

    public func fly(to target: CGPoint, then: (() -> Void)? = nil) {
        startFlight(to: target, speed: nil, hold: 1.2, then: then)
    }

    private func startFlight(to target: CGPoint, speed: Double?, hold: Double, then: (() -> Void)?) {
        let t = Self.now
        let previous = flight
        cancelFlight()
        if let previous, !previous.finished(at: t) {
            let width = Displays.containing(target)?.widthPt ?? Displays.main.widthPt
            flight = previous.retarget(to: target, at: t, pace: pace, reduced: Theme.Motion.reduce,
                                       speed: speed, displayWidth: width)
        } else {
            flight = Flight.approach(from: previous?.end ?? pose.tip, to: target, at: t,
                                     pace: pace, reduced: Theme.Motion.reduce, speed: speed)
        }
        pose.tip = flight?.sample(at: t) ?? target
        let due = flight.map { $0.startTime + $0.duration } ?? t
        holdUntil = due + hold
        if let then { landing = (due, then) }
    }

    /// Returns when motion ends or is interrupted. Never dispatches an input.
    @MainActor public func flyAndLand(to target: CGPoint) async {
        let id = UUID()
        await withTaskCancellationHandler {
            guard !Task.isCancelled else { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                fly(to: target)
                if flight == nil { c.resume() } else { flightCompletion = (id, { c.resume() }) }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, self.flightCompletion?.id == id else { return }
                self.cancelFlight()
            }
        }
    }

    public func clickRipple(at p: CGPoint) { ripple = (p, Self.now) }

    // MARK: - Frame step

    enum FrameDemand: Equatable {
        case idle, animate, wake(at: Double)
    }

    /// A stationary Live arrow has no animation. The drop, moving ink,
    /// countdown and actionable pills still need animation or pointer checks.
    func frameDemand(at t: Double) -> FrameDemand {
        if flight != nil || landing != nil || tour != nil || bubble != nil || confirm != nil ||
            ripple != nil || burstStart != nil || board.state.selection != nil { return .animate }
        if showsCursor && (cursorStyle == .drop || state == .working || state == .error || state == .paused) {
            return .animate
        }
        if board.state.marks.contains(where: { $0.visibleFraction(at: t, reduced: false) < 1 }) { return .animate }
        var wake = min(holdUntil ?? .infinity, stateReset ?? .infinity, proposal?.expires ?? .infinity)
        for mark in ink {
            if mark.visibleFraction(at: t, reduced: false) < 1 { return .animate }
            wake = min(wake, mark.until - max(0, mark.fade))
        }
        if let mark = proposalMark { wake = min(wake, mark.until - mark.fade) }
        if wake <= t { return .animate }
        return wake.isFinite ? .wake(at: wake) : .idle
    }

    public func advance(now t: Double = BuddyModel.now) {
        let dt = lastAdvance == 0 ? 1.0 / 60 : min(0.05, t - lastAdvance)
        lastAdvance = t
        var p = pose
        p.time = t
        // mic level: 40 ms attack, 180 ms release
        let tau = rawLevel > micLevel ? 0.04 : 0.18
        let lv = micLevel + (rawLevel - micLevel) * (1 - exp(-dt / tau))
        if abs(lv - micLevel) > 0.002 { micLevel = lv }

        if let tour {
            p.tip = tour.point(at: t)
            if tour.finished(at: t) {
                self.tour = nil
                holdUntil = t + 1.5
            }
        } else if let f = flight {
            let pz = f.pose(at: t)
            p.tip = pz.point
            p.tilt = pz.tilt
            p.scale = pz.scale
            p.trail = cursorStyle == .drop ? f.trail(at: t).enumerated().map { TrailDot(id: $0.offset, point: $0.element.0, size: $0.element.1, alpha: $0.element.2) } : []
            if f.finished(at: t) {
                flight = nil
                p.trail = []
                p.tilt = 0
                p.scale = 1
                if !previewingTarget { clickRipple(at: f.end) }
                previewingTarget = false
            }
        }
        // idle breathing 2 s after the last state change
        if !Theme.Motion.reduce, flight == nil, t - lastStateChange > 2 {
            p.breath = (1 - cos(2 * .pi * (t - lastStateChange - 2) / Theme.Buddy.breathPeriod)) / 2
        } else {
            p.breath = 0
        }
        // error shake: 3 cycles, 6 pt, 0.4 s
        if let e = errorStart, t - e < 0.4, !Theme.Motion.reduce {
            p.shake = 6 * sin((t - e) / 0.4 * 3 * 2 * .pi) * (1 - (t - e) / 0.4)
        } else {
            p.shake = 0
        }
        if let r = stateReset, t > r { stateReset = nil; set(state: .idle, text: "") }
        if let b = bubble, b.expired(at: t) { bubble = nil }
        if let c = confirm, c.remaining(at: t) <= 0 {
            if let onConfirmExpired {
                confirm = nil
                set(state: .idle)
                onConfirmExpired(c.id)
            } else { answerConfirm(false) }
        }
        if let proposal, proposal.expires <= t { clearCommandPreview() }
        if ink.contains(where: { $0.until < t }) { ink.removeAll { $0.until < t } }
        if let h = holdUntil, t >= h { holdUntil = nil }
        if let r = ripple, t - r.time > 0.6 { ripple = nil }
        if let b = burstStart, t - b > 0.7 { burstStart = nil }
        pose = p
        if flight == nil {
            let completion = flightCompletion
            flightCompletion = nil
            completion?.resume()
            if let next = landing, next.due <= t {
                landing = nil
                next.action()
            }
        }
    }
}

/// VoiceOver announcements, throttled to one per 1.5 s (high priority skips the throttle).
public final class Announcer {
    public static let shared = Announcer()
    var last: Double = 0
    public func announce(_ text: String, high: Bool = false) {
        let t = CACurrentMediaTime()
        guard high || t - last > 1.5 else { return }
        last = t
        let priority: NSAccessibilityPriorityLevel = high ? .high : .medium
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }
}
