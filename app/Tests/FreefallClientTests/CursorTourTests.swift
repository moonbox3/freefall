import Foundation
import SwiftUI
import Testing
@testable import FreefallClient
import FreefallCore

@MainActor @Test func cursorTourStaysOnOneDisplayAndYieldsToRealTargets() throws {
    let model = BuddyModel()
    let bounds = CGRect(x: -1400, y: -50, width: 1400, height: 900)
    let start = BuddyModel.now
    model.playCursorDemo(in: bounds, now: start, reduced: false)
    var stops = Set<Int>()
    for tick in 0...45 {
        model.advance(now: start + Double(tick) / 10)
        #expect(model.showsCursor && bounds.contains(model.pose.tip))
        stops.insert(Int(model.pose.tip.x))
    }
    #expect(stops.count > 18 && model.confirm == nil && model.bubble == nil)
    model.advance(now: start + 7)
    #expect(!model.showsCursor)
    model.playCursorDemo(in: bounds, now: start + 8, reduced: true)
    model.advance(now: start + 8.6)
    #expect(model.pose.tip == CGPoint(x: -1092, y: 328))
    model.point(to: CGPoint(x: 80, y: 80))
    model.advance(now: BuddyModel.now + 2)
    #expect(model.pose.tip == CGPoint(x: 80, y: 80))
    var landed = false
    model.fly(to: CGPoint(x: 120, y: 90)) { landed = true }
    model.playCursorDemo(in: bounds, now: start, reduced: false)
    model.advance(now: BuddyModel.now + 2)
    #expect(landed && model.pose.tip == CGPoint(x: 120, y: 90))
}

@MainActor @Test func liveCursorRemainsVisibleWithoutFollowingOrShowingSpeech() {
    let model = BuddyModel()
    model.setLiveCursor(true)
    model.advance(now: BuddyModel.now + 10)
    let parked = model.pose.tip
    model.advance(now: BuddyModel.now + 30)
    #expect(model.showsCursor && model.pose.tip == parked && model.bubble == nil)
    model.setLiveCursor(false)
    #expect(!model.showsCursor)
}

/// Rasterize the same overlay used on the desktop, on a synthetic stage.
/// Optional frames for the demo clip never capture the user's screen.
@MainActor @Test func renderedCursorTravelsBetweenVisibleTargets() throws {
    let dir = ProcessInfo.processInfo.environment["FREEFALL_DEMO_FRAMES"]
    let model = BuddyModel()
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 360)
    let card = DemoCard()
    let start = BuddyModel.now
    model.playCursorDemo(in: bounds, now: start, reduced: false)
    let frames = dir == nil ? [0, 34, 68, 101, 141] : Array(0...155)
    for frame in frames {
        try autoreleasepool {
            model.advance(now: start + Double(frame) / 30)
            let view = ZStack {
                DemoStageView(card: card)
                OverlayRootView(model: model, origin: .zero, size: bounds.size)
            }.frame(width: bounds.width, height: bounds.height).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let raster = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            let p = model.pose.tip
            let color = try #require(raster.colorAt(x: Int(p.x + 8), y: Int(p.y + 12))?.usingColorSpace(.sRGB))
            #expect(color.redComponent > 0.8 && color.greenComponent < 0.65 && color.blueComponent < 0.55)
            if let dir {
                let path = URL(fileURLWithPath: dir).appendingPathComponent(String(format: "%03d.png", frame))
                try raster.representation(using: .png, properties: [:])?.write(to: path)
            }
        }
    }
}
