import Foundation
import Testing
import FreefallCore
@testable import FreefallClient

@Suite struct NativeTurnTests {
    private let turn = NativeTurn(width: 800, height: 600, cursor: (200, 120), mode: .background,
                                  pointing: false, canOpen: true)

    @Test func motionUsesTheFrozenVirtualCursorAndCannotMoveTheMouse() throws {
        let action = try #require(turn.decode("move +30,-10 2600"))
        #expect(action.lines.first?.command == .pointAt(x: 230, y: 110, label: ""))
        #expect(action.speeds == [0: 2600])
        let unknown = NativeTurn(width: 800, height: 600, cursor: nil, mode: .guide, pointing: true, canOpen: false)
        #expect(unknown.decode("move +10,2") == nil)
        #expect(unknown.decode("click 3 4") == nil)
        #expect(unknown.decode("move 10,20")?.lines.first?.command?.isShow == true)
        for line in ["move 800 0", "move 0 600", "move -201,0", "move 10 10 NaN", "move inf 2",
                     "move 20,10 0", "move 1,,2", "move 4 5 6 7", "move 5 7\nclick 5 7"] {
            #expect(turn.decode(line) == nil, "\(line)")
        }
    }

    @Test func textLimitCountsEncodedBytesAndNoPartialGesturesEscape() {
        let heavy = String(repeating: "e\u{301}\u{301}\u{301}", count: 1500)
        #expect(turn.decode("type \"\(heavy)\"") == nil)
        #expect(turn.decode("text \"Hello\"")?.lines.first?.command == .type(text: "Hello"))
        #expect(turn.decode("hold shift\nclick 5 7\nrelease shift")?.modifier == "shift")
        #expect(turn.decode("hold shift\nclick 5 7\nrelease cmd") == nil)
        #expect(turn.decode("click 5 7\nnot a command") == nil)
    }

    @Test func previewNeverParsesAPartialNumberOrUnboundedInput() {
        var stream = NativePreview(turn: turn)
        #expect(true == stream.append("move +12,1"))
        #expect(stream.target == nil)
        #expect(true == stream.append("35 2600\r\n"))
        #expect(stream.target?.x == 212 && stream.target?.y == 135)
        #expect(true == stream.append("click 40 40\n"))
        #expect(stream.target == nil)
        #expect(false == stream.append(String(repeating: "é", count: 32_769)))
    }

    @Test func consumedIdentifiersCannotBeReplayedByRestartingTheStream() {
        let ledger = SessionLedger()
        #expect(ledger.observe(8, changed: true))
        #expect(ledger.begin("sent", 8))
        #expect(ledger.ready("sent", 8))
        #expect(ledger.consume("sent", 8))
        #expect(ledger.end("sent", 8))
        #expect(!ledger.begin("sent", 8))
        ledger.cancel()
        #expect(ledger.observe(9, changed: true))
        #expect(!ledger.begin("sent", 9))
    }
}
