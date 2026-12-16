import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Transparent panel covering one screen at screen-saver level. Click-through
/// everywhere except over a pill (stop, cancel, now): `OverlayController`
/// turns mouse events on only while the pointer is over one. Never activates
/// Freefall. `sharingType = .none` keeps it out of ScreenCaptureKit unless the
/// user lets the model see Freefall.
final class OverlayPanel: NSPanel {
    let displayID: CGDirectDisplayID

    init(screen: NSScreen, displayID: CGDirectDisplayID) {
        self.displayID = displayID
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        sharingType = .none
        setFrame(screen.frame, display: false)
    }
    /// Drive mode lets clicks through this window only while it ignores mouse events.
    override var ignoresMouseEvents: Bool {
        didSet { OwnWindows.set(windowNumber, ignoresMouseEvents: ignoresMouseEvents) }
    }
    override var canBecomeKey: Bool { true }  // Return / Esc on the confirmation pill
    override var canBecomeMain: Bool { false }
}

struct PillFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let n = nextValue()
        if !n.isNull { value = n }
    }
}

/// The tip is the exact action coordinate. A white edge and dark shadow
/// keep the orange arrow legible on both light and dark applications.
struct VirtualCursor: View {
    var body: some View {
        Path { p in
            p.move(to: .zero)
            p.addLine(to: CGPoint(x: 18, y: 13))
            p.addLine(to: CGPoint(x: 10, y: 14))
            p.addLine(to: CGPoint(x: 5, y: 21))
            p.closeSubpath()
        }
        .fill(Theme.Palette.canopy)
        .stroke(.white, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        .frame(width: 18, height: 21)
        .shadow(color: .black.opacity(0.42), radius: 1.5, y: 1)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Everything drawn on one screen: ink, trail, ripple, buddy, bubble, pill.
struct OverlayRootView: View {
    @ObservedObject var model: BuddyModel
    /// Quartz origin of this screen (global points, top-left).
    let origin: CGPoint
    let size: CGSize

    func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }

    var body: some View {
        let pose = model.pose
        let tip = local(pose.tip)
        let center = CGPoint(x: tip.x + Theme.Buddy.tipToCenter.width, y: tip.y + Theme.Buddy.tipToCenter.height)
        let onThisScreen = CGRect(origin: .zero, size: size).contains(tip)
        ZStack(alignment: .topLeading) {
            Color.clear
            if !model.board.state.marks.isEmpty {
                InkLayer(inks: model.board.state.marks, origin: origin, time: pose.time,
                         selection: model.board.state.selection, clip: model.board.clip)
            }
            if model.visible, let mark = model.proposalMark {
                InkLayer(inks: [mark], origin: origin, time: pose.time)
            }
            if !model.ink.isEmpty { InkLayer(inks: model.ink, origin: origin, time: pose.time) }
            if model.visible, !pose.trail.isEmpty && !Theme.Motion.reduce {
                Canvas { ctx, _ in
                    for d in pose.trail {
                        let p = local(d.point)
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - d.size / 2, y: p.y - d.size / 2, width: d.size, height: d.size)),
                                 with: .color(Theme.Palette.canopy.opacity(d.alpha)))
                    }
                }
                .allowsHitTesting(false)
            }
            if model.visible, let r = model.ripple, !Theme.Motion.reduce {
                let k = max(0, (pose.time - r.time) / 0.6)
                Circle().stroke(Theme.Palette.canopy, lineWidth: 2)
                    .frame(width: 26, height: 26)
                    .scaleEffect(0.4 + 1.2 * k)
                    .opacity(max(0, 0.7 * (1 - k)))
                    .position(local(r.point))
                    .allowsHitTesting(false)
            }
            if model.showsCursor && onThisScreen {
                if model.cursorStyle == .arrow {
                    VirtualCursor()
                        .scaleEffect(1.28, anchor: .topLeading)
                        .position(x: tip.x + 9, y: tip.y + 10.5)
                } else if model.cursorStyle == .ring {
                    Circle().stroke(Theme.Palette.canopy, lineWidth: 2)
                        .background(Circle().stroke(.white, lineWidth: 4))
                        .frame(width: 18, height: 18)
                        .position(tip)
                        .allowsHitTesting(false)
                } else {
                    BuddyView(state: model.state, micLevel: model.micLevel, time: pose.time, breath: pose.breath,
                              burst: model.burstStart.map { pose.time - $0 })
                        .scaleEffect(pose.scale, anchor: UnitPoint(x: 16 / 28, y: 16 / 28))
                        .rotationEffect(.degrees(pose.tilt), anchor: UnitPoint(x: 16 / 28, y: 16 / 28))
                        .position(x: tip.x - 3 + 14 + pose.shake, y: tip.y - 3 + 14)
                        .allowsHitTesting(false)
                }
                if let b = model.bubble {
                    let flip = center.x + 24 + 240 > size.width
                    let w: CGFloat = 264, h: CGFloat = 140
                    // Tail tip sits 16 pt from the body centre (bubble edge 24 pt).
                    let x = flip ? center.x - 16 - w / 2 : center.x + 16 + w / 2
                    SpeechBubble(bubble: b, time: pose.time, tailOnLeft: !flip)
                        .frame(width: w, height: h, alignment: flip ? .trailing : .leading)
                        .position(x: x, y: center.y)
                        .allowsHitTesting(false)
                }
                // Pill: centred on the body centre, its centre 22 pt + half height below it.
                PillContent(model: model, time: pose.time)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: PillFrameKey.self, value: g.frame(in: .named("overlay")))
                    })
                    .frame(width: 600, height: 60)
                    .position(x: min(max(center.x, 160), max(160, size.width - 160)),
                              y: center.y + 65 > size.height ? center.y - 56 : center.y + Theme.Buddy.pillGap + 15)
            }
        }
        .coordinateSpace(name: "overlay")
        .frame(width: size.width, height: size.height)
        .onPreferenceChange(PillFrameKey.self) { r in
            model.pillRect = r.isNull ? nil : r.offsetBy(dx: origin.x, dy: origin.y)
        }
        .accessibilityHidden(model.confirm == nil)
    }
}

/// All ink on one screen, drawn in one canvas. Shapes are clipped to their
/// `clip` rects (the target app's windows); labels are not, so a label next
/// to a window edge stays readable.
struct InkLayer: View {
    let inks: [BuddyModel.Ink]
    let origin: CGPoint
    let time: Double

    var selection: Int?
    var clip: [CGRect]?

    var body: some View {
        let reduced = Theme.Motion.reduce
        Canvas { ctx, size in
            for (index, ink) in inks.enumerated() {
                var c = ctx
                c.opacity = ink.opacity(at: time)
                let r = ink.rect.offsetBy(dx: -origin.x, dy: -origin.y)
                if let clip = clip ?? ink.clip, ink.shape != "label" {
                    var p = Path()
                    for w in clip { p.addRect(w.offsetBy(dx: -origin.x, dy: -origin.y)) }
                    c.clip(to: p)
                }
                let fraction = ink.visibleFraction(at: time, reduced: reduced)
                func stroke(_ path: Path) {
                    let segment = fraction < 1 ? path.trimmedPath(from: 0, to: fraction) : path
                    let style = StrokeStyle(lineWidth: ink.lineWidth, lineCap: .round, lineJoin: .round)
                    c.stroke(segment, with: .color(ink.color), style: style)
                }
                switch ink.shape {
                case "preview":
                    let ring = Path(ellipseIn: r)
                    c.stroke(ring, with: .color(Theme.Palette.stratos.opacity(0.8)), lineWidth: 3.5)
                    c.stroke(ring, with: .color(.white), lineWidth: 2.5)
                    c.stroke(ring, with: .color(ink.color), style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
                case "circle", "ellipse":
                    stroke(Path(ellipseIn: r))
                case "line", "stroke":
                    var path = Path()
                    if ink.points.isEmpty {
                        path.move(to: r.origin)
                        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                    } else {
                        path.addLines(ink.points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) })
                    }
                    stroke(path)
                case "box":
                    stroke(Path(r))
                case "fill":
                    c.fill(Path(r), with: .color(ink.color.opacity(0.25 * fraction)))
                    stroke(Path(r))
                case "highlight":
                    let p = Path(roundedRect: r.insetBy(dx: -3, dy: -3), cornerRadius: 6)
                    c.fill(p, with: .color(ink.color.opacity(0.14)))
                    c.stroke(p, with: .color(ink.color), lineWidth: 2.5)
                case "arrow":
                    guard let e = ink.end ?? ink.points.last else { continue }
                    let a = ink.points.first ?? ink.rect.origin
                    let b = CGPoint(x: a.x + (e.x - a.x) * fraction, y: a.y + (e.y - a.y) * fraction)
                    Self.arrow(&c, from: CGPoint(x: a.x - origin.x, y: a.y - origin.y),
                               to: CGPoint(x: b.x - origin.x, y: b.y - origin.y), color: ink.color, width: ink.lineWidth)
                case "label":
                    Self.label(&c, ink.text ?? "", near: r, size: size, color: ink.color)
                case "text":
                    Self.label(&c, ink.text ?? "", near: r, size: size, color: Theme.Palette.stratos)
                default:  // rect (inspect)
                    c.stroke(Path(roundedRect: r, cornerRadius: 6), with: .color(ink.color),
                             style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
                if index == selection {
                    let border = Path(roundedRect: r.insetBy(dx: -6, dy: -6), cornerRadius: 4)
                    c.stroke(border, with: .color(.white), lineWidth: 2)
                    c.stroke(border, with: .color(Theme.Palette.stratos), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
        }
        .allowsHitTesting(false)
    }

    static func arrow(_ c: inout GraphicsContext, from a: CGPoint, to b: CGPoint, color: Color, width: CGFloat) {
        let distance = hypot(b.x - a.x, b.y - a.y)
        guard distance > 0 else { return }
        let angle = atan2(b.y - a.y, b.x - a.x), head: CGFloat = min(distance, max(14, width * 2))
        var line = Path()
        line.move(to: a)
        line.addLine(to: CGPoint(x: b.x - cos(angle) * head * 0.6, y: b.y - sin(angle) * head * 0.6))
        c.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        var tip = Path()
        tip.move(to: b)
        tip.addLine(to: CGPoint(x: b.x - cos(angle - .pi / 7) * head, y: b.y - sin(angle - .pi / 7) * head))
        tip.addLine(to: CGPoint(x: b.x - cos(angle + .pi / 7) * head, y: b.y - sin(angle + .pi / 7) * head))
        tip.closeSubpath()
        c.fill(tip, with: .color(color))
    }

    /// A bubble below the target (above it near the bottom edge), kept on screen.
    static func label(_ c: inout GraphicsContext, _ text: String, near r: CGRect, size: CGSize, color: Color) {
        guard !text.isEmpty, CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).intersects(r.insetBy(dx: -1, dy: -1)) else { return }
        let t = c.resolve(Text(text).font(Theme.Typography.headline).foregroundColor(.white))
        let m = t.measure(in: CGSize(width: 280, height: 60))
        let w = m.width + 20, h = m.height + 10
        let below = r.maxY + 10 + h < size.height
        let x = min(max(8, r.midX - w / 2), size.width - w - 8)
        let y = min(max(8, below ? r.maxY + 10 : r.minY - 10 - h), size.height - h - 8)
        let box = CGRect(x: x, y: y, width: w, height: h)
        c.fill(Path(roundedRect: box, cornerRadius: h / 2), with: .color(color))
        c.draw(t, in: box.insetBy(dx: 10, dy: 5))
    }
}

/// Confirmation pill when a confirm is pending, else the label pill.
struct PillContent: View {
    @ObservedObject var model: BuddyModel
    let time: Double
    var body: some View {
        Group {
            if let c = model.confirm {
                ConfirmPill(summary: c.summary, remaining: c.remaining(at: time), total: c.total, hovering: c.hoverStart != nil,
                            onApprove: { model.answerConfirm(true) }, onCancel: { model.answerConfirm(false) })
                    .onHover { model.hoverConfirm($0) }
            } else if [.working, .error, .paused].contains(model.state) && !model.labelText.isEmpty {
                LabelPill(state: model.state, text: model.labelText, time: time, onStop: { model.onStop?() })
            }
        }
        .animation(Theme.Motion.snappy, value: model.state)
    }
}

/// A display link retains its selector target. Keep that ownership separate
/// from the controller so hiding or releasing a session stops all callbacks.
private final class OverlayTick: NSObject {
    weak var owner: OverlayController?
    @objc func tick(_ sender: CADisplayLink) { owner?.step() }
}

/// Owns the overlay windows. Wake for model changes, draw on display refresh
/// while animating, then sleep until the next actual deadline.
public final class OverlayController {
    public let model: BuddyModel
    var panels: [OverlayPanel] = []
    private var timer: Timer?
    private var link: CADisplayLink?
    private var updates: AnyCancellable?
    private var observer: NSObjectProtocol?
    private var pending = false
    private var stepping = false

    public init(model: BuddyModel = BuddyModel()) {
        self.model = model
    }

    deinit {
        timer?.invalidate()
        link?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public func show() {
        updates = model.objectWillChange.sink { [weak self] _ in self?.wake() }
        rebuild()
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.rebuild() }
        }
    }

    public func hide() {
        updates = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        stopClock()
        model.cancelFlight()
        if model.confirm != nil { model.answerConfirm(false) }
        panels.forEach { $0.orderOut(nil) }
        OwnWindows.setTakingClicks([])
    }

    /// Let the model see Freefall: include the overlay in screen capture.
    public func setVisibleToCapture(_ on: Bool) {
        visibleToCapture = on
        panels.forEach { $0.sharingType = on ? .readOnly : .none }
    }

    /// True when the user lets the model see Freefall: then anything on the
    /// pill can reach the model through a frame.
    public private(set) var visibleToCapture = false

    /// Window numbers to exclude from capture by id (belt and braces).
    public var windowNumbers: [Int] { panels.map(\.windowNumber) }

    func rebuild() {
        stopClock()
        for p in panels {
            p.orderOut(nil)
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: false)  // the number may go to another window of ours
        }
        model.restorePositionIfNeeded(on: NSScreen.screens.map {
            CGDisplayBounds(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID())
        })
        panels = NSScreen.screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let p = OverlayPanel(screen: screen, displayID: id)
            if visibleToCapture { p.sharingType = .readOnly }
            let b = CGDisplayBounds(id)
            let host = NSHostingView(rootView: OverlayRootView(model: model, origin: b.origin, size: b.size))
            p.contentView = host
            p.orderFrontRegardless()
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: p.ignoresMouseEvents)
            return p
        }
        wake()
    }

    private func stopClock() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
    }

    private func wake() {
        guard updates != nil, !stepping, !pending, link == nil else { return }
        pending = true
        // objectWillChange arrives before the new value. Defer this one step
        // to coalesce mutations and keep immediate landings cancellable.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            if self.updates != nil { self.step() }
        }
    }

    private func schedule(_ demand: BuddyModel.FrameDemand) {
        if demand == .animate, link != nil { return }
        stopClock()
        let next: Timer
        switch demand {
        case .idle:
            return
        case .wake(let deadline):
            next = Timer(timeInterval: max(0.001, deadline - BuddyModel.now), repeats: false) { [weak self] _ in
                self?.step()
            }
        case .animate:
            let target = OverlayTick()
            target.owner = self
            let tip = model.flight?.end ?? model.pose.tip
            let screen = panels.first { CGDisplayBounds($0.displayID).contains(tip) }?.screen ?? NSScreen.main
            link = screen?.displayLink(target: target, selector: #selector(OverlayTick.tick(_:)))
            link?.add(to: .main, forMode: .common)
            // A display link may stall when its screen sleeps or is removed.
            // Pending approvals and callbacks still have monotonic deadlines.
            next = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self, BuddyModel.now - self.model.lastAdvance >= 0.09 else { return }
                self.step()
            }
        }
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    func step() {
        guard !stepping, updates != nil else { return }
        stepping = true
        defer { stepping = false }
        model.advance()
        guard updates != nil else { return } // a landing may have hidden us
        // Clicks pass through except over a pill.
        let pill = model.showsCursor ? model.pillRect?.insetBy(dx: -2, dy: -2) : nil
        // The pill takes clicks once the pointer reaches it, so drive mode
        // treats it as a window on top even while the panel lets clicks through.
        OwnWindows.setTakingClicks(pill.map { [$0] } ?? [])
        let overPill = pill?.contains(Displays.pointer) ?? false
        for p in panels where p.ignoresMouseEvents == overPill {
            p.ignoresMouseEvents = !overPill
        }
        schedule(model.frameDemand(at: model.lastAdvance))
    }
}
