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

@Suite struct VirtualCursorTests {
    @MainActor @Test func transcriptNeverAppearsOnPointer() {
        let overlay = OverlayController()
        let session = ClientSession(config: SessionConfig(), overlay: overlay)
        var received = [String]()
        session.events.liveTranscript = { received.append($0.text) }
        session.handle(Envelope(type: EventType.liveState, ts: 0, data: ["on": true, "provider": "fixture"]))
        for role in ["user", "agent"] {
            session.handle(Envelope(type: EventType.liveTranscript, ts: 0,
                                    data: ["role": .string(role), "text": "private words", "final": true]))
        }
        #expect(received.count == 2)
        #expect(overlay.model.bubble == nil && !overlay.model.showsCursor)
    }

    @MainActor @Test func spokenLandmarkReachesOverlayWithoutPermissionOrMouseEvents() async throws {
        let overlay = OverlayController()
        var config = SessionConfig()
        config.mode = .background
        config.captureEnabled = false
        config.brainURL = try #require(URL(string: "native://planner"))
        config.localModel = "fixture"
        config.nativeVendor = "openai"
        config.nativeKey = { Issue.record("Landmark used a provider"); return nil }
        let session = ClientSession(config: config, overlay: overlay)
        defer { session.close() }
        var outcomes = [ExecOutcome]()
        var states = [String]()
        session.events.task = { states.append($0.state) }
        session.events.commandDone = { _, out in outcomes.append(out) }
        session.connection.onEvent = { [weak session] in session?.handle($0) }
        session.connection.onOpen = { [weak session] in session?.opened() }
        session.connection.connect()
        session.sendFrame(image(1))
        session.sendText("Move your virtual cursor to the top right corner.")
        for _ in 0..<100 where !states.contains("done") { try await Task.sleep(for: .milliseconds(5)) }
        overlay.model.advance(now: BuddyModel.now + 1)
        #expect(states == ["active", "done"])
        #expect(outcomes.count == 1 && outcomes.first?.via == "overlay")
        #expect(overlay.model.pose.tip == CGPoint(x: 74.5, y: 25.5))
        #expect(overlay.model.confirm == nil && session.executor.postedCount == 0)
    }

    @Test func voicePointCannotBecomeClick() throws {
        for reply in ["click 10 15", "move 10 15", "point 10 15"] {
            let model = Probe()
            let planner = NativePlanner(provider: model, mode: .background)
            defer { planner.close() }
            planner.event = { model.events.append($0) }
            planner.observe(image(1))
            model.transcript?("Move your virtual cursor to Search")
            let cb = try #require(model.callbacks.first)
            cb(reply)
            #expect(!model.events.contains { $0.type == EventType.confirmRequest })
            let commands = model.events.filter { $0.type == EventType.commands }
            if reply.hasPrefix("click") {
                #expect(commands.isEmpty)
            } else {
                let id = try #require(commands.first?.data["cmds"]?.array?.first?["cmd_id"]?.string)
                #expect(commands.first?.data["cmds"]?.array?.first?["line"]?.string == "point 10 15")
                model.ack(planner, id)
                #expect(model.state == "done")
            }
        }
    }

    @Test func voiceContinuationCancelsObsoleteResponse() throws {
        let model = Probe()
        let planner = NativePlanner(provider: model, mode: .background)
        defer { planner.close() }
        planner.event = { model.events.append($0) }
        planner.receive(Envelope(type: EventType.liveStart, ts: 0))
        planner.observe(image(1))
        model.transcript?("Can you go to my app and figure out...")
        model.speechBegan?()
        model.transcript?("where the settings are?")
        try #require(model.callbacks.count == 2)
        model.callbacks[0]("click 12 14")
        #expect(!model.events.contains { $0.type == EventType.confirmRequest })
        model.callbacks[1]("point 10 20")
        #expect(model.events.last?.type == EventType.commands)
    }

    @Test func approvalPreviewNeverPostsEvenAfterTimeout() throws {
        let model = Probe(), planner = model.start()
        defer { planner.close() }
        model.callbacks[0]("click 10 15")
        let event = try #require(model.events.last)
        let request = try event.payload(ConfirmRequest.self)
        let (seq, command, _) = try #require(planner.pendingTarget(request))
        #expect(seq == 1 && command.point?.x == 10 && command.point?.y == 15)
        let buddy = BuddyModel()
        buddy.onConfirmExpired = { planner.expiredApproval($0) }
        buddy.previewTarget(CGPoint(x: 10, y: 15))
        buddy.requestConfirm(id: request.confirm_id, summary: request.summary, countdown: 10)
        buddy.advance(now: BuddyModel.now + 1)
        #expect(buddy.pose.tip == CGPoint(x: 10, y: 15) && buddy.ripple == nil)
        #expect(buddy.confirm != nil && model.state == "active")
        buddy.advance(now: BuddyModel.now + 11)
        #expect(planner.pendingTarget(request) == nil && model.state == "stopped")
        #expect(!model.events.contains { $0.type == EventType.commands })
    }
}

@MainActor @Test func spokenCursorDemoBypassesInferenceAndIgnoresPlayback() {
    let model = Probe()
    let planner = NativePlanner(provider: model, mode: .background)
    defer { planner.close() }
    var demos = 0
    planner.cursorDemo = { demos += 1 }
    planner.event = { model.events.append($0) }
    planner.receive(Envelope(type: EventType.liveStart, ts: 0))
    planner.observe(image(1))
    planner.speakingReply("What specific demo do you want? I can show you the cursor.")
    model.transcript?("What specific demo do you want?")
    model.transcript?("Can you show me a cursor demo?")
    #expect(demos == 1 && model.observations.isEmpty)
    #expect(!model.events.contains { $0.type == EventType.commands || $0.type == EventType.confirmRequest })
    model.transcript?("Find the search field")
    #expect(model.observations == [1])
}

@Test func spokenSwitchBindsApprovalAndDoesNotClickOrReplan() throws {
    let model = Probe()
    let planner = NativePlanner(provider: model, mode: .background)
    defer { planner.close() }
    let app = try #require(AppDestination(url: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), activate: true, bound: nil))
    planner.resolveDirect = { _, _, reply in reply(.application(app)) }
    planner.event = { model.events.append($0) }
    planner.observe(image(1))
    model.transcript?("Can you go to my TextEdit?")
    let event = try #require(model.events.last)
    let request = try event.payload(ConfirmRequest.self)
    let id = try #require(request.cmd_id)
    let command = Command.open(target: "TextEdit")
    #expect(request.summary == "Switch to TextEdit")
    #expect(planner.approvedDestination(for: id, command: command) == nil)
    #expect(!model.events.contains { $0.type == EventType.commands })
    planner.receive(Envelope(type: EventType.confirmReply, ts: 0, data: [
        "confirm_id": .string(request.confirm_id), "approved": true]))
    guard case .application(let approved) = planner.approvedDestination(for: id, command: command) else {
        Issue.record("Missing authorized app"); return
    }
    #expect(approved.url == app.url)
    #expect(planner.approvedDestination(for: "other", command: command) == nil)
    #expect(planner.approvedDestination(for: id, command: .open(target: "Safari")) == nil)
    planner.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
        ["cmd_id": .string(id), "ok": true, "observed": ["local_proof": "verified"]]
    ]]))
    planner.observe(image(2))
    #expect(model.state == "done" && model.observations.isEmpty)
    #expect(model.events.filter { $0.type == EventType.commands }.count == 1)
}

@Test func noPromptsForUserNamedAppsStillRequiresAnExactLocalBinding() throws {
    let model = Probe()
    let planner = NativePlanner(provider: model, mode: .background, confirmations: false)
    defer { planner.close() }
    let app = try #require(AppDestination(url: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), activate: true, bound: nil))
    planner.resolveDirect = { _, _, reply in reply(.application(app)) }
    planner.event = { model.events.append($0) }
    planner.observe(image(1))
    model.transcript?("Open TextEdit")
    let id = try #require(model.events.last?.data["cmds"]?.array?.first?["cmd_id"]?.string)
    #expect(!model.events.contains { $0.type == EventType.confirmRequest })
    guard case .application(let approved) = planner.approvedDestination(for: id, command: .open(target: "TextEdit")) else {
        Issue.record("Missing authorized app"); return
    }
    #expect(approved.activate)
    #expect(NativePolicy.decide(.open(target: "TextEdit"), mode: .background, confirmations: false) == .deny)
    #expect(NativePolicy.decide(.open(target: "Other"), mode: .background, confirmations: false, destination: .application(app)) == .deny)
    #expect(NativePolicy.decide(.open(target: "TextEdit"), mode: .guide, confirmations: false, destination: .application(app)) == .deny)
    #expect(NativePolicy.decide(.open(target: "/tmp"), mode: .background, confirmations: false, destination: .application(app)) == .deny)
    #expect(NativePolicy.decide(.click(x: 1, y: 2, button: .left, count: 1), mode: .background, confirmations: false) == .allow)
}

@Test func spokenWebsiteRequiresNoModelTurnOrScreen() throws {
    let model = Probe()
    let planner = NativePlanner(provider: model, mode: .background, confirmations: false)
    defer { planner.close() }
    planner.event = { model.events.append($0) }
    planner.receive(Envelope(type: EventType.liveStart, ts: 0))
    model.transcript?("Can you take me to Bing dot com?")
    let event = try #require(model.events.first { $0.type == EventType.commands })
    let cmd = try #require(try event.payload(CommandsEvent.self).cmds.first)
    #expect(cmd.line == #"open "https://bing.com""#)
    #expect(model.observations.isEmpty && !model.events.contains { $0.type == EventType.confirmRequest })
}

@Test func modelWebsiteMustMatchUserAndCannotRepeat() throws {
    for target in ["https://elsewhere.org", "https://example.org", "https://example.org/injected"] {
        let model = Probe()
        let planner = NativePlanner(provider: model, mode: .background, confirmations: false)
        defer { planner.close() }
        planner.event = { model.events.append($0) }
        planner.observe(image(1))
        model.transcript?("I need example.org up, then tell me the title")
        let cb = try #require(model.callbacks.first)
        cb("open \"\(target)\"")
        if target == "https://example.org" {
            let wire = try #require(model.events.first { $0.type == EventType.commands })
            let cmd = try #require(try wire.payload(CommandsEvent.self).cmds.first)
            planner.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
                ["cmd_id": .string(cmd.cmd_id), "ok": true, "observed": ["handoff": "accepted", "completed_ticks": "15"]]
            ]]))
            planner.observe(image(2))
            try #require(model.callbacks.count == 2)
            model.callbacks[1]("open \"\(target)\"")
            #expect(model.events.filter { $0.type == EventType.commands }.count == 1)
        } else { #expect(!model.events.contains { $0.type == EventType.commands }) }
        #expect(model.state == "stopped")
    }
}

@Test func authoritativeTargetReplacesInertPreviewAndCancelsItsID() throws {
    let model = Probe(), planner = model.start()
    defer { planner.close() }
    model.preview?("click 10 1")
    #expect(model.events.last?.data["target_y"] == nil)
    model.preview?("5\n")
    let provisional = try #require(model.events.last?.data["cmd_id"]?.string)
    #expect(model.events.last?.data["target_y"]?.int == 15)
    model.callbacks[0]("click 25 30")
    let confirmation = try #require(model.events.last?.data["cmd_id"]?.string)
    #expect(confirmation != provisional)
    #expect(model.events.contains { $0.data["cmd_id"]?.string == provisional && $0.data["phase"]?.string == "cancelled" })
    #expect(!model.events.contains { $0.type == EventType.commands })
    planner.observe(image(2, display: 2))
    #expect(model.state == "stopped")
}

@Test func timedPointIsScopedToItsPendingCommandAndFrame() throws {
    let model = Probe()
    let planner = NativePlanner(provider: model, mode: .background)
    defer { planner.close() }
    planner.virtualCursor = { _ in (5, 20) }
    planner.event = { model.events.append($0) }
    planner.observe(image(1))
    model.transcript?("Where is Search?")
    let cb = try #require(model.callbacks.first)
    cb("move +10,-3 2100")
    let wire = try #require(model.events.last)
    let command = try #require(try wire.payload(CommandsEvent.self).cmds.first)
    #expect(command.line == "point 15 17")
    #expect(planner.motionSpeed(for: command.cmd_id) == 2100)
    #expect(planner.motionSpeed(for: "wrong") == nil)
    model.ack(planner, command.cmd_id)
    #expect(planner.motionSpeed(for: command.cmd_id) == nil)
    #expect(model.state == "done")
}
