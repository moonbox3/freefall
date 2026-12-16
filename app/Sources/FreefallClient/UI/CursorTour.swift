import CoreGraphics
import Foundation
import FreefallCore

/// A short, interruptible, display-local demonstration of the real overlay.
/// It cannot dispatch input. New targets replace it synchronously.
public struct CursorTour {
    private let legs: [Flight]
    private let reduced: Bool
    static let interval = 1.15

    public static func requested(by text: String) -> Bool {
        let words = DesktopRequest.fold(text)
        return words.wholeMatch(of: #/(?:freefall )?(?:(?:could|would|can) you )?(?:please )?(?:(?:show|give) me |play |run |start )?(?:(?:a|the) )?(?:(?:virtual )?(?:cursor|pointer) )?demo(?: please)?/#) != nil
    }

    init(bounds: CGRect, start: Double, reduced: Bool) {
        self.reduced = reduced
        let stops: [CGPoint] = [(0.74, 0.75), (0.22, 0.42), (0.53, 0.42), (0.76, 0.25), (0.49, 0.68)].map {
            CGPoint(x: bounds.minX + $0.0 * bounds.width, y: bounds.minY + $0.1 * bounds.height)
        }
        legs = zip(stops, stops.dropFirst()).enumerated().map { i, pair in
            var leg = Flight.plan(from: pair.0, to: pair.1, at: start + 0.3 + Double(i) * Self.interval)
            leg.duration = 0.72
            return leg
        }
    }

    func point(at time: Double) -> CGPoint {
        let leg = legs.last { $0.startTime <= time } ?? legs[0]
        if reduced { return time < leg.startTime ? leg.start : leg.end }
        return leg.pose(at: time).point
    }

    func finished(at time: Double) -> Bool { legs.last?.finished(at: time) ?? true }
}
