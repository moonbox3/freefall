import Foundation
import Testing
import SwiftUI
@testable import FreefallClient
@testable import FreefallCore

@Suite struct CanvasTests {
    let mapping = Mapping(shotW: 320, shotH: 240,
                          display: DisplayGeometry(id: 2, x: -400, y: 20, widthPt: 640, heightPt: 480, scale: 2))

    @Test func modelCanDrawButCannotEditOrInject() throws {
        for raw in ["ink line 20 1 12 13", "ink stroke 10 20 20 30 30 40", "ink fill 8 8 10 20",
                    "ink box 12 19 20 36", "ink ellipse 5 7 40 60", "ink text 55 50 Search here",
                    "ink arrow 60 55 20 15", "ink arc 50 50 30 0 180"] {
            let payload = try #require(CanvasCommand.guidePayload(raw, width: 320, height: 240, basis: 4))
            #expect(payload.params["basis"]?.int == 4)
            #expect(payload.params["command"]?.string == raw)
        }
        for raw in ["ink move 2 2", "ink color blue", "ink select 1", "ink erase", "ink clear", "ink undo",
                    "ink press enter", "ink text 1 3 yes\nclick 4 5", "ink arc 8 8 50 0 360", "ink stroke 10 20",
                    "ink box 310 30 40 30", "ink line inf 1 3 4", "ink line 320 2 10 40", "ink text 4 7",
                    "ink ellipse 10 10 -1 2", "ink arrow 20 nan 10 40", "ink stroke 12 23 44 15 20"] {
            #expect(CanvasCommand.guidePayload(raw, width: 320, height: 240, basis: 4) == nil)
        }
    }

    @Test func editingIsAtomicAndBoundToFrameGeometry() throws {
        var board = CanvasBoard()
        let clip = [CGRect(x: -300, y: 70, width: 500, height: 150)]
        board.refresh(mapping, clip)
        @discardableResult func edit(_ line: String) throws -> Bool {
            let op = try #require(CanvasCommand.parse("ink " + line, width: mapping.shotW, height: mapping.shotH))
            return board.edit(op, now: 1)
        }
        #expect(try edit("color green"))
        #expect(try edit("width 5"))
        #expect(try edit("arrow 100 80 50 30"))
        let first = try #require(board.state.marks.first)
        #expect(first.points == [CGPoint(x: -199, y: 181), CGPoint(x: -299, y: 81)])
        #expect(first.lineWidth == 5 && first.color == Theme.Palette.landed)
        #expect(try edit("duplicate"))
        #expect(board.state.marks[1].id != first.id)
        #expect(try edit("move 20 10"))
        #expect(board.state.marks.last?.points.first == CGPoint(x: -159, y: 201))
        #expect(try edit("scale 0.5"))
        #expect(board.state.marks.last?.rect.width == 50)
        #expect(try edit("select 1"))
        #expect(try !edit("move -100 0"))
        #expect(board.state.marks.first == first)
        #expect(try edit("erase"))
        #expect(try edit("undo"))
        #expect(board.state.marks.first == first)
        #expect(try edit("redo"))
        #expect(board.state.marks.count == 1)
        board.refresh(mapping, [])
        #expect(board.clip == [] && board.state.marks.count == 1)
        var moved = mapping
        moved.display.x += 1
        board.refresh(moved, clip)
        #expect(board.state.marks.isEmpty)
        #expect(try !edit("undo"))
    }

    @MainActor @Test func onlyCurrentGuideFramesCanDraw() throws {
        var config = SessionConfig()
        config.mode = .guide
        let model = BuddyModel()
        let s = ClientSession(config: config, overlay: OverlayController(model: model))
        s.latest = mapping
        let draw = try #require(CanvasCommand.guidePayload("ink line 4 5 10 12", width: 320, height: 240, basis: 12))
        s.showGuideCanvas(draw)
        #expect(model.ink.isEmpty)
        #expect(s.ledger.observe(12, changed: true))
        s.frames[12] = mapping
        s.showGuideCanvas(draw)
        #expect(model.ink.count == 1)
        #expect(model.ink.first?.clip == [ClientSession.area(mapping)])
        #expect(model.ink.first?.visibleFraction(at: 0, reduced: true) == 1)
        #expect(s.handleCanvasCommand("/ink box 10 10 40 80"))
        #expect(s.handleCanvasCommand("/cursor ring"))
        #expect(model.board.state.marks.count == 1 && model.cursorStyle == .ring)
        #expect(s.executor.postedCount == 0)
        model.clearInk()
        #expect(!model.hasCanvas)
    }

    @MainActor @Test func retargetAndTakeoverCancelTheOldLanding() {
        let model = BuddyModel()
        var landings: [Int] = []
        model.fly(to: CGPoint(x: 40, y: 90)) { landings.append(1) }
        model.fly(to: CGPoint(x: 160, y: 140)) { landings.append(2) }
        model.advance(now: BuddyModel.now + 1)
        #expect(landings == [2])
        model.fly(to: CGPoint(x: 200, y: 180)) { landings.append(3) }
        model.cancelFlight()
        model.advance(now: BuddyModel.now + 2)
        #expect(landings == [2] && model.flight == nil && model.pose.trail.isEmpty)
    }

    @Test func reducedMotionAndShortMovesDoNotWaitForFlight() throws {
        let target = CGPoint(x: 400, y: 200)
        #expect(Flight.approach(from: .zero, to: target, at: 1, pace: .quick, reduced: true) == nil)
        #expect(Flight.approach(from: .zero, to: target, at: 1, pace: .instant, reduced: false) == nil)
        #expect(Flight.approach(from: .zero, to: CGPoint(x: 2, y: 2), at: 1, pace: .calm, reduced: false) == nil)
        let flight = try #require(Flight.approach(from: .zero, to: target, at: 1, pace: .quick, reduced: false))
        #expect(flight.duration < 0.2)
        #expect(flight.pose(at: 2).point == target)
    }
}

extension CanvasTests {
    @MainActor @Test func previewsStayInertAndExpireAcrossCancellation() throws {
        let model = BuddyModel()
        let clip = [ClientSession.area(mapping)]
        func send(_ phase: String, _ id: String, _ x: Int = 15) throws {
            let data: JSONValue = ["phase": .string(phase), "cmd_id": .string(id), "frame_seq": 5,
                                   "characters": 6, "target_x": .number(Double(x)), "target_y": 40]
            model.commandPreview(try data.decode(CommandProgress.self), mapping: mapping, clip: clip)
        }
        var landed = false
        model.fly(to: .zero) { landed = true }
        let original = model.flight
        try send("begin", "a")
        try send("delta", "a", 20)
        #expect(model.proposalMark?.rect.midX == CGFloat(mapping.toGlobal(20, 40).x))
        #expect(model.ink.isEmpty && model.flight == original && !landed)
        try send("cancelled", "other")
        #expect(model.proposalMark != nil)
        try send("ready", "a")
        #expect(model.proposalMark == nil)
        try send("delta", "a")
        #expect(model.proposalMark == nil)
        try send("begin", "b")
        model.refreshCanvas(mapping: mapping, clip: [])
        #expect(model.proposalMark == nil)
        try send("begin", "c", -50)
        #expect(model.proposalMark == nil)
        try send("begin", "d")
        model.cancelFlight()
        model.advance(now: BuddyModel.now + 4)
        #expect(model.proposalMark == nil && !landed)
    }
}

@MainActor @Test func virtualCursorOnlyTravelsBetweenAgentTargets() throws {
    let model = BuddyModel()
    #expect(!model.showsCursor && model.cursorStyle == .arrow)
    let target = CGPoint(x: -190, y: 206)
    model.point(to: target, hold: 2)
    let start = BuddyModel.now
    model.advance(now: start + 0.1)
    #expect(model.showsCursor && model.pose.trail.isEmpty)
    model.advance(now: start + 1.5)
    #expect(model.showsCursor && model.pose.tip == target)
    model.advance(now: start + 5)
    #expect(!model.showsCursor && model.pose.tip == target)
    model.restorePositionIfNeeded(on: [CGRect(x: 0, y: 0, width: 1440, height: 900)])
    #expect(model.pose.tip == CGPoint(x: 720, y: 80))
    model.setCursorSpeed(1)
    model.fly(to: CGPoint(x: 42, y: 80))
    #expect(model.pose.tip == CGPoint(x: 42, y: 80))
    model.cancelFlight()
    #expect(!model.showsCursor)
    let renderer = ImageRenderer(content: VirtualCursor().padding(8))
    renderer.scale = 3
    let image = try #require(renderer.cgImage)
    #expect(image.width == 102 && image.height == 111)
}
