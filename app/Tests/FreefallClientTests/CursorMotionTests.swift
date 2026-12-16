import Foundation
import SwiftUI
import Testing
@testable import FreefallClient

@Suite struct CursorMotionTests {
    @Test func presetsUseDesktopDistanceAndExplicitRatesOverrideThem() throws {
        let target = CGPoint(x: 360, y: 480) // 600 points diagonally
        let quick = try #require(Flight.approach(from: .zero, to: target, at: 0, pace: .quick, reduced: false))
        let calm = try #require(Flight.approach(from: .zero, to: target, at: 0, pace: .calm, reduced: false))
        #expect(abs(quick.duration - 600.0 / 5200) < 1e-9)
        #expect(abs(calm.duration - 600.0 / 2600) < 1e-9)
        let long = try #require(Flight.approach(from: .zero, to: CGPoint(x: 1200, y: 0),
                                                at: 0, pace: .quick, reduced: false))
        #expect(long.duration > quick.duration && long.duration < 2 * quick.duration)
        let progress = (1 - 4.5 * exp(-3.5)) / (1 - 8 * exp(-7.0))
        let midway = quick.pose(at: quick.duration * 0.5).point
        #expect(abs(midway.x - 360 * progress) < 1e-7)
        #expect(abs(midway.y - 480 * progress) < 1e-7)
        let timed = try #require(Flight.approach(from: .zero, to: target, at: 1,
                                                 pace: .instant, reduced: false, speed: 300))
        #expect(timed.duration == 2)
        #expect(timed.pose(at: 1.5).point == CGPoint(x: 56.25, y: 75))
        #expect(timed.pose(at: 3).point == target)
        #expect(Flight.approach(from: .zero, to: target, at: 0, pace: .calm, reduced: true, speed: 1) == nil)
        #expect(Flight.approach(from: .zero, to: target, at: 0, pace: .calm, reduced: false, speed: 5201) == nil)
    }

    @Test func movingTargetKeepsVelocityAndUsesCurrentTrajectory() throws {
        let first = try #require(Flight.approach(from: .zero, to: CGPoint(x: 600, y: 0),
                                                 at: 0, pace: .quick, reduced: false))
        let t = 0.03
        let sampled = first.sample(at: t)
        let v = (sampled.x - first.sample(at: t - 0.001).x) * 1000
        let follow = try #require(first.retarget(to: CGPoint(x: 620, y: 10), at: t,
                                                pace: .quick, reduced: false, speed: nil, displayWidth: 1440))
        #expect(follow.start == sampled)
        #expect(abs((follow.sample(at: t + 1e-7).x - sampled.x) / 1e-7 - v) < 1)
        #expect(follow.sample(at: t + follow.duration) == follow.end)
        let jump = try #require(first.retarget(to: CGPoint(x: 1350, y: 600), at: t,
                                              pace: .quick, reduced: false, speed: nil, displayWidth: 1440))
        #expect(jump.duration == 1.0 / 15)
        #expect(jump.start == sampled)
        let slow = try #require(first.retarget(to: CGPoint(x: 620, y: 10), at: 0.09,
                                              pace: .quick, reduced: false, speed: nil, displayWidth: 1440))
        #expect(slow.duration == 0.16)
        #expect(first.retarget(to: first.end, at: t, pace: .quick, reduced: false,
                               speed: nil, displayWidth: 1440) == first)
    }

    @MainActor @Test func dormantArrowSchedulesHoldsInkAndApprovalDeadlines() throws {
        let model = BuddyModel()
        let start = BuddyModel.now
        #expect(model.frameDemand(at: start) == .idle)
        model.setCursorSpeed(1)
        model.point(to: CGPoint(x: 42, y: 90), hold: 3)
        let deadline = try #require(model.holdUntil)
        #expect(model.frameDemand(at: start) == .wake(at: deadline))
        model.draw(.init(shape: "circle", rect: .zero, color: .red, until: start + 2, fade: 0.5))
        #expect(model.frameDemand(at: start) == .wake(at: start + 1.5))
        #expect(model.frameDemand(at: start + 1.75) == .animate)
        model.advance(now: deadline + 1)
        #expect(model.frameDemand(at: deadline + 1) == .idle)
        var expired: [String] = []
        model.onConfirmExpired = { expired.append($0) }
        model.requestConfirm(id: "review", summary: "Click", countdown: 1)
        #expect(model.frameDemand(at: BuddyModel.now) == .animate)
        model.advance(now: BuddyModel.now + 2)
        model.advance(now: BuddyModel.now + 3)
        #expect(expired == ["review"])
        #expect(model.frameDemand(at: BuddyModel.now + 3) == .idle)
    }

    @MainActor @Test func cancelledOrReplacedLandingNeverExecutes() async {
        let model = BuddyModel()
        var fired = false
        model.fly(to: .zero) { fired = true }
        model.point(to: CGPoint(x: 75, y: 75), speed: 100)
        model.cancelFlight()
        model.advance(now: BuddyModel.now + 60)
        #expect(!fired)
        let waiter = Task { @MainActor in await model.flyAndLand(to: CGPoint(x: 100, y: 100)) }
        await Task.yield()
        waiter.cancel()
        await waiter.value
        #expect(model.flight == nil)
        #expect(!fired)
    }
}

/// Show the real transparent panels and sample only their own published pose.
/// Does not request capture permission, open a microphone, or post desktop input.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["FREEFALL_TEST_OVERLAY_CLOCK"] == "1"))
func displayLinkedMotionAndIdleWakeup() async throws {
    _ = NSApplication.shared
    let overlay = OverlayController()
    let model = overlay.model
    let frame = CGDisplayBounds(CGMainDisplayID())
    try #require(frame.width > 650)
    let left = CGPoint(x: frame.midX - 300, y: frame.midY)
    let right = CGPoint(x: frame.midX + 300, y: frame.midY)
    model.setCursorSpeed(1)
    overlay.show()
    defer { overlay.hide() }
    model.point(to: left, hold: 0.05)
    try await Task.sleep(for: .milliseconds(250))
    #expect(!model.showsCursor)
    let idle = model.lastAdvance
    try await Task.sleep(for: .milliseconds(150))
    #expect(model.lastAdvance == idle)
    model.setCursorSpeed(0.5)
    for index in 0..<5 {
        let target = index.isMultiple(of: 2) ? right : left
        let began = BuddyModel.now
        var landed: Double?
        model.fly(to: target) { landed = BuddyModel.now }
        var samples = Set<CGFloat>()
        for _ in 0..<400 where landed == nil {
            try await Task.sleep(for: .milliseconds(5))
            samples.insert(model.pose.tip.x)
        }
        let elapsed = (try #require(landed) - began) * 1000
        print("600pt landing ms", elapsed, "distinct samples", samples.count)
        #expect(model.pose.tip == target)
        if !Theme.Motion.reduce { #expect(samples.count > 2) }
    }
    var dispatched = false
    model.fly(to: left) { dispatched = true }
    model.cancelFlight()
    try await Task.sleep(for: .milliseconds(200))
    #expect(!dispatched)
}
