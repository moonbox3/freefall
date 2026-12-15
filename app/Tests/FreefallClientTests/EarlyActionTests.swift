import Foundation
import Testing
import FreefallCore
@testable import FreefallClient

/// Shadow experiment only. Never connect partial model output to real input.
private func reversible(_ text: String, current: Bool = true, cancelled: Bool = false,
                        confirmations: Bool = true) -> Command? {
    guard current, !cancelled, text.hasSuffix("\n"), text.dropLast().allSatisfy({ !$0.isNewline }),
          let command = CommandParser.parse(String(text.dropLast()), width: 100, height: 100)?.command,
          NativePolicy.decide(command, mode: .drive, confirmations: confirmations) == .allow else { return nil }
    switch command {
    case .move, .scroll: return command
    default: return nil
    }
}

@Test func earlyActionGuards() {
    for text in ["move 3 2", "hold shift\n", "click 3 2\n", "type \"x\"\n", "move 2 3\nclick 4 5\n"] {
        #expect(reversible(text, confirmations: false) == nil)
    }
    let move = "move 3 2\n"
    #expect(reversible(move) == nil)
    #expect(reversible(move, current: false, confirmations: false) == nil)
    #expect(reversible(move, cancelled: true, confirmations: false) == nil)
    #expect(reversible(move, confirmations: false) != nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["FREEFALL_BENCH_EARLY"] == "1"))
func earlyActionReplay() throws {
    let mapping = Mapping(shotW: 100, shotH: 100,
                          display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1))
    let executor = Executor(mode: .dryRun)
    let clock = ProcessInfo.processInfo
    for tail in [0, 10, 50] {
        var differences: [Double] = []
        for trial in 0..<21 {
            let stream = NativeHTTPStream(.ollama, mime: "application/x-ndjson")
            let action = trial.isMultiple(of: 2) ? "move 10 20" : "scroll 10 20 0 -40"
            var prefix = ""
            let chunk = #"{"message":{"content":"\#(action)\n"},"done":false}"# + "\n"
            try stream.feed(Data(chunk.utf8)) { prefix += $0 }
            let early = try #require(reversible(prefix, confirmations: false))
            let simulated = executor.execute(early, mapping: mapping)
            let ready = clock.systemUptime
            if tail > 0 { Thread.sleep(forTimeInterval: Double(tail) / 1000) }
            let end = #"{"message":{"content":""},"done":true,"done_reason":"stop"}"# + "\n"
            try stream.feed(Data(end.utf8)) { prefix += $0 }
            let final = try stream.finish { prefix += $0 }
            let baseline = try #require(reversible(final, confirmations: false))
            let completed = executor.execute(baseline, mapping: mapping)
            differences.append((clock.systemUptime - ready) * 1000)
            #expect(early == baseline && simulated.ok && completed.ok)
        }
        let median = differences.sorted()[differences.count / 2]
        print("Synthetic tail \(tail) ms, median dry-run lead \(String(format: "%.2f", median)) ms (21 pairs)")
    }
}
