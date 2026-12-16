import Testing
@testable import FreefallClient

/// Run the same lifecycle against both the Rust ABI and Swift-only package.
@Suite struct StreamLedgerTests {
    @Test func previewsDoNotAuthorizeDispatchOrEndOtherFrames() {
        let ledger = SessionLedger()
        #expect(!ledger.delta("cmd", 8))
        #expect(ledger.begin("cmd", 8))  // synthetic stream before first capture
        #expect(ledger.delta("cmd", 8))
        #expect(ledger.delta("cmd", 8))
        #expect(!ledger.delta("cmd", 9))
        #expect(!ledger.delta("other", 8))
        #expect(!ledger.consume("cmd", 8))
        #expect(!ledger.end("cmd", 9))
        #expect(ledger.ready("cmd", 8))
        #expect(!ledger.delta("cmd", 8))
        #expect(ledger.consume("cmd", 8))
        #expect(!ledger.delta("cmd", 8))
        #expect(!ledger.end("cmd", 0))
        #expect(ledger.end("cmd", 8))
        #expect(!ledger.end("cmd", 8))
    }

    @Test func displayChangeRevokesOldBasisButKeepsFramelessWork() {
        let ledger = SessionLedger()
        #expect(ledger.observe(8, changed: true))
        #expect(ledger.begin("preview", 8))
        #expect(ledger.begin("ready", 8))
        #expect(ledger.ready("ready", 8))
        #expect(ledger.begin("site", 0))
        #expect(!ledger.observe(8, changed: true))
        #expect(ledger.observe(9, changed: false))
        #expect(ledger.delta("preview", 8))
        #expect(ledger.observe(10, changed: true))
        #expect(!ledger.delta("preview", 8))
        #expect(!ledger.ready("preview", 8))
        #expect(!ledger.consume("ready", 8))
        #expect(!ledger.begin("late", 8))
        #expect(!ledger.begin("future", 11))
        #expect(ledger.begin("preview", 10))
        #expect(!ledger.end("preview", 8))
        #expect(ledger.delta("preview", 10))
        #expect(ledger.ready("site", 0))
        #expect(ledger.consume("site", 0))
        #expect(ledger.end("site", 0))
        ledger.cancel()
        #expect(!ledger.delta("preview", 10))
        #expect(!ledger.end("preview", 10))
    }

    @Test func terminalReceiptSurvivesEvictionInSameGeneration() {
        let ledger = SessionLedger()
        #expect(ledger.observe(1, changed: true))
        #expect(ledger.begin("sent", 1))
        #expect(ledger.ready("sent", 1))
        #expect(ledger.consume("sent", 1))
        for seq: UInt32 in 2...65 { #expect(ledger.observe(seq, changed: false)) }
        #expect(!ledger.contains(1))
        #expect(ledger.end("sent", 1))
    }
}
