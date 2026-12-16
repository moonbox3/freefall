import Foundation
import FreefallCore

/// Cursor-only instructions can never authorize desktop input. Screen-relative
/// landmarks need geometry only. Named controls use AX or the visual planner.
struct VirtualPoint {
    let only: Bool
    private let landmark: String?

    init(_ goal: String) {
        let words = DesktopRequest.fold(goal)
        let pattern = #/^(?:freefall )?(?:(?:can|could|would) you )?(?:please )?(?:(?:move|put|place|position|show) (?:(?:the|your|my) )?(?:virtual )?(?:cursor|mouse|pointer)|point (?:to|at))(?: (.*))?$/#
        if let match = words.firstMatch(of: pattern) {
            only = true
            let suffix = match.1.map(String.init) ?? ""
            let target = suffix.replacingOccurrences(of: #"^(?:(?:to|over|on|onto|in) )?(?:the )?"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #" (?:of|on) (?:the |my )?(?:screen|display)$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #" corner$"#, with: "", options: .regularExpression)
            landmark = target
        } else {
            if case .point = DesktopRequest.parse(goal) { only = true } else { only = false }
            landmark = nil
        }
    }

    func localLine(width: Int, height: Int) -> ParsedLine? {
        guard let landmark, width > 0, height > 0 else { return nil }
        let x = min(32, width / 4), y = min(40, height / 4)
        let p: (Int, Int)
        switch landmark {
        case "", "center", "centre", "middle": p = (width / 2, height / 2)
        case "top left", "upper left": p = (x, y)
        case "top right", "upper right": p = (width - 1 - x, y)
        case "bottom left", "lower left": p = (x, height - 1 - y)
        case "bottom right", "lower right": p = (width - 1 - x, height - 1 - y)
        default: return nil
        }
        return CommandParser.parse("point \(p.0) \(p.1)", width: width, height: height)
    }
}
