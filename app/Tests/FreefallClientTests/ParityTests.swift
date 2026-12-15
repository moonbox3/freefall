import Foundation
import Testing
@testable import FreefallClient
import FreefallCore

private final class Probe: NativeProvider, NativeVoice, NativeStreaming {
    var preview: ((String) -> Void)?
    var referenceJPEG: Data?
    var name = "local-fixture"
    var transcript: ((String) -> Void)?
    var speechBegan: (() -> Void)?
    var voiceError: ((String) -> Void)?
    var observations: [UInt32] = []
    var callbacks: [(String?) -> Void] = []
    var events: [Envelope] = []
    func connect(ready: @escaping () -> Void, failed: @escaping (String) -> Void) { ready() }
    func submit(instructions: String, context: String, frame: CapturedFrame, reply: @escaping (String?) -> Void) {
        observations.append(frame.seq)
        callbacks.append(reply)
    }
    func cancel() {}
    func close() {}
    func append(_ pcm: Data) {}
    func listen(_ enabled: Bool) {}
    func clearAudio() {}
    func commit() {}
    func start() -> NativePlanner {
        let p = NativePlanner(provider: self, mode: .background)
        p.event = { [weak self] in self?.events.append($0) }
        p.observe(image(1))
        p.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "Select the first row"]))
        return p
    }
    func approve(_ p: NativePlanner) throws -> String {
        callbacks[0]("click 10 15")
        let id = try #require(events.last?.data["confirm_id"]?.string)
        p.receive(Envelope(type: EventType.confirmReply, ts: 0, data: ["confirm_id": .string(id), "approved": true]))
        return try #require(events.last?.data["cmds"]?.array?.first?["cmd_id"]?.string)
    }
    func ack(_ p: NativePlanner, _ id: String) {
        p.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
            ["cmd_id": .string(id), "ok": true, "observed": ["completed_ticks": "15"]]
        ]]))
    }
    var state: String? { events.last { $0.type == EventType.taskUpdated }?.data["state"]?.string }
}

private func image(_ seq: UInt32, display: UInt32 = 1) -> CapturedFrame {
    CapturedFrame(jpeg: Data([UInt8(seq)]), seq: seq, ts: Double(seq), width: 100, height: 100,
                  display: DisplayGeometry(id: display, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1),
                  changedRect: [0,0,100,100], sampleTicks: UInt64(seq) * 10)
}

@Suite struct ParityProbes {
    @Test func spokenCorrectionDuringInference() {
        let model = Probe(), p = model.start()
        defer { p.close() }
        p.receive(Envelope(type: EventType.liveStart, ts: 0))
        model.transcript?("Actually select the second row instead")
        model.callbacks[0]("click 10 15")
        #expect(!model.events.contains { $0.type == EventType.confirmRequest })
        #expect(model.events.contains { $0.data["parent_task_id"] != nil })
        var fresh = image(2)
        fresh.sampleTicks = mach_absolute_time() + 1
        p.observe(fresh)
        #expect(model.observations == [1, 2])
        model.callbacks[1]("click 20 25")
        #expect(model.events.last?.type == EventType.confirmRequest)
    }

    @Test func secondDisplayAfterClick() throws {
        let model = Probe(), p = model.start()
        defer { p.close() }
        let key = try model.approve(p)
        model.ack(p, key)
        p.observe(image(2, display: 2))
        #expect(model.state == "active")
        #expect(model.observations == [1, 2])
    }

    @Test func changedScreenDuringVerification() throws {
        let model = Probe(), p = model.start()
        defer { p.close() }
        let key = try model.approve(p)
        model.ack(p, key)
        p.observe(image(2))
        model.callbacks[1]("done \"selected\"")
        p.observe(image(3))
        model.callbacks[2]("YES")
        #expect(model.observations == [1, 2, 2, 3])
        #expect(model.state == "active")
        model.callbacks[3]("NO")
        #expect(model.state == "stopped")
        #expect(model.events.contains { $0.type == EventType.clockReport })
    }

    @Test func freshButMovedTarget() {
        let session = ClientSession(config: SessionConfig())
        let mapping = image(1).mapping
        session.latest = mapping
        for seq: UInt32 in [1,2] {
            #expect(session.ledger.observe(seq, changed: seq == 1))
            session.frames[seq] = mapping
            session.history.record(seq: seq, ts: session.clock.now(), changedRect: [0,0,100,100])
        }
        let cmd = WireCommand(cmdID: "fixture", line: "click 10 15", frameSeq: 1)
        #expect(session.staleTarget(cmd, .click(x: 10, y: 15, button: .left, count: 1)))
    }

    @Test func twoActionsInOneAnswer() {
        let model = Probe(), p = model.start()
        defer { p.close() }
        model.callbacks[0]("click 10 15\npress tab")
        #expect(model.state == "stopped")
        #expect(!model.events.contains { $0.type == EventType.commands })
    }

    @Test func actionCount() throws {
        let model = Probe(), p = model.start()
        defer { p.close() }
        let key = try model.approve(p)
        model.ack(p, key)
        p.observe(image(2))
        model.callbacks[1]("done \"selected\"")
        model.callbacks[2]("YES")
        #expect(model.events.contains { $0.data["verified_ms"]?.double != nil })
        #expect(model.observations.count == 3)
        #expect(model.events.filter { $0.type == EventType.confirmRequest }.count == 1)
        #expect(model.events.filter { $0.type == EventType.commandProgress }.compactMap { $0.data["phase"]?.string } == ["begin","ready","acknowledged"])
    }
}

@Suite struct ExtraParityProbes {
    @Test func staleRejectionReplansOnlyAfterFreshEvidence() throws {
        let model = Probe(), p = model.start()
        defer { p.close() }
        let key = try model.approve(p)
        p.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
            ["cmd_id": .string(key), "ok": false, "error": "stale_target"]
        ]]))
        #expect(model.observations == [1])
        var fresh = image(2)
        fresh.sampleTicks = mach_absolute_time() + 1
        p.observe(fresh)
        #expect(model.observations == [1, 2])
        #expect(model.state == "active")
    }

    @Test @MainActor func coalescesVisualChangesWhileThinking() async throws {
        let model = Probe(), p = model.start()
        defer { p.close() }
        for i in 2...20 { p.observe(image(UInt32(i))) }
        try await Task.sleep(nanoseconds: 650_000_000)
        #expect(model.observations == [1, 20])
        model.callbacks[0]("click 2 2")
        #expect(!model.events.contains { $0.type == EventType.commandProgress })
    }
}

@Suite struct PlannerSafetyTests {
    @Test func previewAndCorrectionNeverAuthorizeInput() {
        let model = Probe(), p = model.start()
        defer { p.close() }
        model.preview?("click 10 ")
        model.preview?("15\n")
        #expect(model.events.last?.data["target_x"]?.int == 10)
        #expect(!model.events.contains { $0.type == EventType.commands })
        model.transcript?("What about the one on the left?")
        model.callbacks[0]("click 10 15")
        #expect(model.state == "stopped")
        #expect(!model.events.contains { $0.type == EventType.commands || $0.type == EventType.confirmRequest })
    }

    @Test func uncertainReceiptNeverRetries() throws {
        let model = Probe(), p = model.start()
        defer { p.close() }
        let key = try model.approve(p)
        p.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
            ["cmd_id": .string(key), "ok": false, "error": "timeout"]
        ]]))
        p.observe(image(2))
        #expect(model.state == "stopped")
        #expect(model.observations == [1])
    }

    @Test func switchingCancelsOldTurnAndRequiresChosenDisplay() {
        let model = Probe(), p = model.start()
        defer { p.close() }
        #expect(p.switchDisplay(to: 2))
        model.callbacks[0]("click 1 2")
        p.observe(image(2))
        #expect(model.observations == [1])
        var next = image(3, display: 2)
        next.sampleTicks = mach_absolute_time() + 1
        p.observe(next)
        #expect(model.observations == [1,3])
        #expect(!model.events.contains { $0.type == EventType.commands })
    }
}

extension Probe: NativeSpeechActivity {}

@Suite struct MoreParityTests {
    @Test func speechBeginningRevokesBeforeTranscriptArrives() {
        let model = Probe(), planner = model.start()
        defer { planner.close() }
        model.speechBegan?()
        planner.observe(image(2))
        model.callbacks[0]("click 40 50")
        #expect(model.observations == [1])
        #expect(!model.events.contains { $0.type == EventType.confirmRequest })
        model.transcript?("stop")
        #expect(model.state == "stopped")
    }

    @Test func modifiedClickIsAtomicAndLeavesNoKeysDown() throws {
        let model = Probe(), planner = model.start()
        defer { planner.close() }
        model.callbacks[0]("hold shift\nclick 12 13\nrelease shift")
        let confirm = try #require(model.events.last?.data["confirm_id"]?.string)
        planner.receive(Envelope(type: EventType.confirmReply, ts: 0, data: ["confirm_id": .string(confirm), "approved": true]))
        let command = try #require(model.events.last?.payload(CommandsEvent.self).cmds.first)
        #expect(command.modifier == "shift")
        let executor = Executor(mode: .dryRun)
        let result = executor.execute(.click(x: 12, y: 13, button: .left, count: 1), mapping: image(1).mapping, modifier: command.modifier)
        #expect(result.ok && executor.held.isEmpty)
        #expect(result.planned.allSatisfy { $0.flags == Keys.flags(for: ["shift"]) })
    }

    @Test func namedApplicationRequiresReviewAndPathsAreRefused() {
        #expect(NativePolicy.decide(.open(target: "TextEdit"), mode: .drive, confirmations: true) == .confirm)
        #expect(NativePolicy.decide(.open(target: "/tmp"), mode: .drive, confirmations: true) == .deny)
    }
}
