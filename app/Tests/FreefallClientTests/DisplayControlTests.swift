import Foundation
import CoreGraphics
import SwiftUI
import Testing
@testable import FreefallClient
import FreefallCore

/// Synthetic geometry, commands and screen choices. No screen or AX calls.
@Suite struct DisplayControlTests {
    let left = DisplayGeometry(id: 8, x: -1440, y: 0, widthPt: 1440, heightPt: 900, scale: 2)
    let owner = ProcessIdentity(pid: 76, startSec: 12, startUsec: 5)

    @Test func displayListHasStableIndicesForUnorderedResults() {
        #expect(Displays.orderedIDs([8, 4, 2, 8, 0, 1], main: 4) == [4, 1, 2, 8])
        #expect(Displays.orderedIDs([3, 1], main: 99) == [1, 3])
        #expect(Displays.orderedIDs([], main: 1).isEmpty)
    }

    @Test func displayCommandsNeverTreatBadIndicesAsNaturalLanguage() {
        #expect(DisplayCommand.parse("/display") == .list)
        #expect(DisplayCommand.parse(" /display  preview ") == .preview)
        #expect(DisplayCommand.parse("/display 3") == .select(3))
        for input in ["/display 0", "/display -2", "/display 1 2", "/display preview all", "/display 999999999999999999999"] {
            #expect(DisplayCommand.parse(input) == .invalid)
        }
        #expect(DisplayCommand.parse("Show /display") == nil)
        #expect(DisplayCommand.parse("/displays") == nil)
    }

    @Test func explicitDisplayChoiceIsBoundToGeometryIdentityAndCaptureScope() {
        let binding = DisplayBinding(display: left, uuid: "external", owner: owner)
        #expect(binding.matches(left, uuid: "external", mode: .app, owner: owner))
        var moved = left
        moved.x = 1440
        #expect(!binding.matches(moved, uuid: "external", mode: .app, owner: owner))
        var retinaChanged = left
        retinaChanged.scale = 1
        #expect(!binding.matches(retinaChanged, uuid: "external", mode: .app, owner: owner))
        #expect(!binding.matches(left, uuid: "other", mode: .app, owner: owner))
        #expect(!binding.matches(left, uuid: nil, mode: .app, owner: owner))
        #expect(!binding.matches(left, uuid: "external", mode: .screen, owner: owner))
        #expect(!binding.matches(left, uuid: "external", mode: .app, owner: nil))
        let reused = ProcessIdentity(pid: owner.pid, startSec: 14, startUsec: 0)
        #expect(!binding.matches(left, uuid: "external", mode: .app, owner: reused))
        let screen = DisplayBinding(display: left, uuid: "external", owner: nil)
        #expect(!screen.matches(left, uuid: "external", mode: .app, owner: nil))
        #expect(screen.matches(left, uuid: "external", mode: .screen, owner: nil))
    }

    @Test func previewCropUsesOnlyVisibleWindowsOnThisDisplay() {
        let mapping = Displays.mapping(for: left, maxEdge: 384)
        #expect(mapping.shotW == 384 && mapping.shotH == 240)
        let rects = CaptureSource.maskRects(windows: [
            (x: -1440, y: 0, w: 720, h: 450),
            (x: 0, y: 0, w: 1000, h: 500)
        ], mapping: mapping)
        #expect(rects == [[0, 0, 192, 120]])
    }

    @Test func displayCommandsAreLocalWithNoCapture() {
        var config = SessionConfig()
        config.captureEnabled = false
        let session = ClientSession(config: config)
        var logs: [String] = []
        session.events.log = { logs.append($0) }
        for command in ["/display", "/display preview", "/display 2"] {
            #expect(session.handleDisplayCommand(command))
        }
        #expect(logs.count == 3)
        #expect(session.connection.sentEvents == 0)
        #expect(session.displayControl.binding == nil)
        #expect(session.displayControl.preview == nil)
    }

    @Test @MainActor func displayStripFitsNarrowPanelAndMissingThumbnail() throws {
        let choices = [DisplayBinding(display: left, uuid: "external", owner: nil)]
        let strip = DisplayStrip(choices: choices, images: [:], current: 8) { _ in }
        let renderer = ImageRenderer(content: strip.frame(width: 228, height: 180))
        let image = try #require(renderer.cgImage)
        #expect(image.width == 228 && image.height == 180)
    }
}

private final class DisplayProbe: NativeProvider {
    let name = "screen fixture"
    var frames: [UInt32] = []
    var callbacks: [(String?) -> Void] = []
    func connect(ready: @escaping () -> Void, failed: @escaping (String) -> Void) { ready() }
    func submit(instructions: String, context: String, frame: CapturedFrame, reply: @escaping (String?) -> Void) {
        frames.append(frame.seq)
        callbacks.append(reply)
    }
    func cancel() {}
    func close() {}
}

@Test func displaySelectionRevokesOldRepliesAndWaitsForCompleteTargetSamples() {
    let provider = DisplayProbe()
    let planner = NativePlanner(provider: provider, mode: .background)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    func sample(_ seq: UInt32, _ display: UInt32, _ ticks: UInt64?) -> CapturedFrame {
        let geometry = DisplayGeometry(id: display, x: 0, y: 0, widthPt: 200, heightPt: 100, scale: 1)
        return CapturedFrame(jpeg: Data([1]), seq: seq, ts: 0, width: 200, height: 100, display: geometry, sampleTicks: ticks)
    }
    planner.observe(sample(1, 10, 100))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "show the button"]))
    #expect(provider.frames == [1])
    #expect(planner.switchDisplay(to: 11))
    provider.callbacks.first?("click 10 10")
    planner.observe(sample(2, 10, mach_absolute_time()))
    planner.observe(sample(3, 11, nil))
    #expect(provider.frames == [1])
    #expect(!events.contains { $0.type == EventType.confirmRequest || $0.type == EventType.commands })
    planner.observe(sample(4, 11, mach_absolute_time() + 1))
    #expect(provider.frames == [1, 4])
    provider.callbacks.last?("click 10 10")
    #expect(events.contains { $0.type == EventType.confirmRequest })
    #expect(planner.switchDisplay(to: 10))
    #expect(!events.filter { $0.type == EventType.confirmRequest }.contains { planner.canDeliver($0) })
}
