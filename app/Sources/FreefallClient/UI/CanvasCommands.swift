import Foundation
import FreefallCore
import SwiftUI

/// Frame-space geometry. The Guide grammar has no edit, clipboard or input verbs.
enum CanvasCommand: Equatable {
    case shape(String, [CGPoint], String?)
    case select(Int), at(CGPoint), move(CGPoint), scale(Double), duplicate, erase, clear, undo, redo
    case color(String), width(Double)

    static func guidePayload(_ line: String, width: Int, height: Int, basis: UInt32) -> InkDraw? {
        guard let command = parse(line, width: width, height: height), case .shape = command else { return nil }
        return InkDraw(shape: "canvas", params: ["command": .string(line), "basis": .number(Double(basis))])
    }

    static func parse(_ line: String, width: Int, height: Int) -> Self? {
        guard line.utf8.count <= 8192, !line.contains(where: { $0.isNewline }), width > 0, height > 0 else { return nil }
        let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 2, tokens[0] == "ink" else { return nil }
        let verb = tokens[1]
        let args = Array(tokens.dropFirst(2))
        let w = Double(width), h = Double(height)
        func number(_ index: Int) -> Double? {
            guard args.indices.contains(index), let d = Double(args[index]), d.isFinite else { return nil }
            return d
        }
        func point(_ index: Int) -> CGPoint? {
            guard let x = number(index), let y = number(index + 1), x >= 0, y >= 0, x < w, y < h else { return nil }
            return CGPoint(x: x, y: y)
        }
        switch verb {
        case "line", "arrow", "stroke":
            guard args.count.isMultiple(of: 2), (4...512).contains(args.count),
                  verb == "stroke" || args.count == 4 else { return nil }
            var points: [CGPoint] = []
            for i in stride(from: 0, to: args.count, by: 2) {
                guard let p = point(i) else { return nil }
                if points.last != p { points.append(p) }
            }
            guard points.count >= 2 else { return nil }
            return .shape(verb, points, nil)
        case "box", "fill", "ellipse":
            guard args.count == 4, let a = point(0), let dx = number(2), let dy = number(3),
                  dx >= 1, dy >= 1, a.x + dx <= w, a.y + dy <= h else { return nil }
            return .shape(verb, [a, CGPoint(x: min(a.x + dx, w - 1), y: min(a.y + dy, h - 1))], nil)
        case "arc":
            guard args.count == 5, let c = point(0), let r = number(2),
                  r >= 1, r <= max(w, h), let start = number(3), let sweep = number(4),
                  abs(start) <= 360, (1...360).contains(abs(sweep)) else { return nil }
            let count = Int(ceil(abs(sweep) / 4))
            var points: [CGPoint] = []
            for i in 0...count {
                let angle = (start + sweep * Double(i) / Double(count)) * .pi / 180
                let p = CGPoint(x: c.x + r * cos(angle), y: c.y + r * sin(angle))
                guard p.x >= 0, p.y >= 0, p.x < w, p.y < h else { return nil }
                points.append(p)
            }
            return .shape("stroke", points, nil)
        case "text":
            guard let p = point(0), args.count > 2 else { return nil }
            let label = args.dropFirst(2).joined(separator: " ")
            guard label.count <= CommandParser.maxLabelChars else { return nil }
            return .shape(verb, [p], label)
        case "select":
            if args.count == 2, let p = point(0) { return .at(p) }
            guard args.count == 1, let n = Int(args[0]), n > 0 else { return nil }
            return .select(n - 1)
        case "move":
            guard args.count == 2, let x = number(0), let y = number(1), abs(x) < w, abs(y) < h else { return nil }
            return .move(CGPoint(x: x, y: y))
        case "scale":
            guard args.count == 1, let factor = number(0), factor > 0 else { return nil }
            return .scale(factor)
        case "width":
            guard args.count == 1, let value = number(0), (1...24).contains(value) else { return nil }
            return .width(value)
        case "color":
            guard args.count == 1, ["orange", "blue", "red", "green", "yellow"].contains(args[0]) else { return nil }
            return .color(args[0])
        case "duplicate" where args.isEmpty: return .duplicate
        case "erase" where args.isEmpty: return .erase
        case "undo" where args.isEmpty: return .undo
        case "redo" where args.isEmpty: return .redo
        case "clear" where args.isEmpty: return .clear
        default: return nil
        }
    }

    func drawing(mapping: Mapping, clip: [CGRect]?, now: Double, persistent: Bool = false) -> BuddyModel.Ink? {
        guard case let .shape(shape, points, text) = self else { return nil }
        let global = points.map {
            let g = mapping.toGlobal($0.x, $0.y)
            return CGPoint(x: g.x, y: g.y)
        }
        let bounds = global.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        var ink = BuddyModel.Ink(shape: shape, rect: bounds, color: Theme.Palette.canopy,
                                 until: persistent ? .infinity : now + BuddyModel.guideInkSeconds, text: text, clip: clip)
        ink.points = global
        ink.start = now
        return ink
    }
}

/// An editable board is attached to one capture geometry. Display changes
/// invalidate the board instead of transplanting marks to another window.
struct CanvasBoard {
    struct Snapshot {
        var marks: [BuddyModel.Ink] = []
        var selection: Int?
    }

    private(set) var state = Snapshot()
    private var past: [Snapshot] = []
    private var future: [Snapshot] = []
    private(set) var mapping: Mapping?
    private(set) var clip: [CGRect]?
    private var color = Theme.Palette.canopy
    private var lineWidth = 3.0

    var active: Bool { !state.marks.isEmpty || !past.isEmpty || !future.isEmpty }

    mutating func refresh(_ mapping: Mapping, _ clip: [CGRect]?) {
        if self.mapping != mapping { self = CanvasBoard() }
        self.mapping = mapping
        self.clip = clip
    }

    mutating func edit(_ command: CanvasCommand, now: Double) -> Bool {
        guard let mapping else { return false }
        var next = state
        switch command {
        case .undo:
            guard let snapshot = past.popLast() else { return false }
            future.append(state)
            state = snapshot
            return true
        case .redo:
            guard let snapshot = future.popLast() else { return false }
            past.append(state)
            state = snapshot
            return true
        case .at(let p):
            let g = mapping.toGlobal(p.x, p.y)
            let hit = CGPoint(x: g.x, y: g.y)
            guard clip?.contains(where: { $0.contains(hit) }) != false,
                  let n = state.marks.lastIndex(where: { $0.rect.insetBy(dx: -6, dy: -6).contains(hit) }) else { return false }
            state.selection = n
            return true
        case .select(let n):
            guard state.marks.indices.contains(n) else { return false }
            state.selection = n
            return true
        case .color(let name):
            switch name {
            case "orange": color = Theme.Palette.canopy
            case "blue": color = Theme.Palette.sky
            case "red": color = Theme.Palette.cutaway
            case "green": color = Theme.Palette.landed
            case "yellow": color = Theme.Palette.hold
            default: return false
            }
            return true
        case .width(let value):
            lineWidth = value
            return true
        case .shape:
            // Session-local and bounded, even for long paths and edit history.
            guard next.marks.count < 128, var mark = command.drawing(mapping: mapping, clip: nil, now: now, persistent: true) else { return false }
            mark.color = color
            mark.lineWidth = lineWidth
            next.selection = next.marks.count
            next.marks.append(mark)
        case .clear:
            next = Snapshot()
        case .erase:
            guard let n = next.selection else { return false }
            next.marks.remove(at: n)
            next.selection = next.marks.indices.last
        case .duplicate:
            guard let n = next.selection, next.marks.count < 128 else { return false }
            var copy = next.marks[n]
            copy.id = UUID()
            next.selection = next.marks.count
            next.marks.append(copy)
        case .move, .scale:
            guard let n = next.selection else { return false }
            var mark = next.marks[n]
            let center = CGPoint(x: mark.rect.midX, y: mark.rect.midY)
            let transformed = mark.points.map { p -> CGPoint in
                switch command {
                case .move(let delta):
                    let (dx, dy) = mapping.scaleDelta(delta.x, delta.y)
                    return CGPoint(x: p.x + dx, y: p.y + dy)
                case .scale(let factor):
                    return CGPoint(x: center.x + (p.x - center.x) * factor, y: center.y + (p.y - center.y) * factor)
                default: return p
                }
            }
            let area = ClientSession.area(mapping)
            guard transformed.allSatisfy({ area.contains($0) }) else { return false }
            mark.points = transformed
            mark.rect = transformed.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            next.marks[n] = mark
        }
        past.append(state)
        if past.count > 32 { past.removeFirst() }
        state = next
        future.removeAll()
        return true
    }
}

extension ClientSession {
    @discardableResult
    func handleCanvasCommand(_ text: String) -> Bool {
        let verb = text.split(whereSeparator: { $0.isWhitespace }).first
        guard verb == "/ink" || verb == "/cursor" else { return false }
        guard let model = overlay?.model else {
            events.log("Drawing and cursor commands require the overlay")
            return true
        }
        guard verb == "/ink" else {
            if !model.configureCursor(text) { model.say("Try /cursor arrow, ring, drop, quick or calm") }
            return true
        }
        guard let m = latest else { model.say("Waiting for a screen image"); return true }
        model.refreshCanvas(mapping: m, clip: inkClip(m))
        guard let command = CanvasCommand.parse(String(text.dropFirst()), width: m.shotW, height: m.shotH),
              model.board.edit(command, now: BuddyModel.now) else {
            model.say("Check the mark, selection or screen bounds.")
            return true
        }
        if let index = model.board.state.selection { events.log("Selected mark \(index + 1)") }
        return true
    }

    func showGuideCanvas(_ payload: InkDraw) {
        guard config.mode == .guide, let raw = payload.params["basis"]?.double,
              let basis = UInt32(exactly: raw), let m = frames[basis], m == latest,
              let line = payload.params["command"]?.string, ledger.contains(basis),
              let cmd = CanvasCommand.parse(line, width: m.shotW, height: m.shotH),
              let mark = cmd.drawing(mapping: m, clip: inkClip(m), now: BuddyModel.now) else { return }
        overlay?.model.draw(mark)
        events.guide(GuideMark(kind: mark.shape, point: mark.points.last, rect: mark.rect, label: mark.text))
    }
}
