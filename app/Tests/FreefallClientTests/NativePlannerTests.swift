import Foundation
import CoreImage
import CoreVideo
import Testing
@testable import FreefallClient
import FreefallCore

private final class ModelFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.absoluteString == "http://127.0.0.1:11434/api/chat",
              request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"message":{"content":"click 10 15\ndone \"planned\""}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Test func nativePlannerRequiresAFrameAndSimulatesOnly() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ModelFixture.self]
    let planner = NativePlanner(provider: HTTPProvider(model: "test", configuration: configuration), mode: .dryRun)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "show the button"]))
    #expect(!events.contains { $0.type == EventType.commands })
    let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 50, heightPt: 50, scale: 1)
    planner.observe(CapturedFrame(jpeg: Data([1]), seq: 12, ts: 0, width: 50, height: 50, display: display))
    for _ in 0..<100 {
        if events.contains(where: { $0.type == EventType.commands }) { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    let event = try #require(events.first { $0.type == EventType.commands })
    let cmd = try #require(try event.payload(CommandsEvent.self).cmds.first)
    #expect(cmd.mode == "dry-run" && cmd.frame_seq == 12)
    planner.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
        ["cmd_id": .string(cmd.cmd_id), "ok": true]
    ]]))
    #expect(events.contains { $0.type == EventType.taskUpdated && $0.data["state"]?.string == "done" })
}

@Test func privateVideoHasNoPixelsOutsideMask() throws {
    let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
    let masked = ScreenCapturer.masked(image, rects: [[16, 16, 32, 32]], height: 64)
    let pb = try #require(ScreenCapturer.renderVideo(masked, width: 64, height: 64, context: CIContext()))
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let bytes = try #require(CVPixelBufferGetBaseAddress(pb)).assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(pb)
    #expect(bytes[0] == 0 && bytes[32 * stride + 32 * 4] == 255)
}

@Test func ledgerRejectsCrossFrameCommandsAndRevokedWork() {
    let ledger = SessionLedger()
    #expect(ledger.observe(1, changed: true))
    #expect(ledger.begin("a", 1))
    #expect(!ledger.ready("a", 2))
    #expect(ledger.ready("a", 1))
    #expect(ledger.consume("a", 1))
    #expect(!ledger.consume("a", 1))
    #expect(ledger.begin("b", 1))
    ledger.cancel()
    #expect(!ledger.ready("b", 1))
    #expect(ledger.observe(2, changed: true))
    #expect(!ledger.contains(1))
}

private final class ScriptedNative: NativeProvider {
    var name = "fixture"
    var frames: [UInt32] = []
    var callbacks: [(String?) -> Void] = []
    var contexts: [String] = []
    func connect(ready: @escaping () -> Void, failed: @escaping (String) -> Void) { ready() }
    func submit(instructions: String, context: String, frame: CapturedFrame, reply: @escaping (String?) -> Void) {
        frames.append(frame.seq)
        callbacks.append(reply)
        contexts.append(context)
    }
    func cancel() {}
    func close() {}
}

private func sample(_ seq: UInt32, _ ticks: UInt64?) -> CapturedFrame {
    let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1)
    return CapturedFrame(jpeg: Data([1, 2]), seq: seq, ts: 0, width: 100, height: 100, display: display, sampleTicks: ticks)
}

@Test func nativeActingNeedsApprovalAndFreshVisualProof() throws {
    let model = ScriptedNative()
    let planner = NativePlanner(provider: model, mode: .background)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    planner.observe(sample(1, 10))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "Focus the search box"]))
    model.callbacks[0]("click 10 15")
    let confirm = try #require(events.first { $0.type == EventType.confirmRequest }?.data["confirm_id"]?.string)
    planner.receive(Envelope(type: EventType.confirmReply, ts: 0, data: ["confirm_id": "old", "approved": true]))
    #expect(!events.contains { $0.type == EventType.commands })
    planner.receive(Envelope(type: EventType.confirmReply, ts: 0, data: ["confirm_id": .string(confirm), "approved": true]))
    let wire = try #require(events.first { $0.type == EventType.commands })
    let cmd = try #require(try wire.payload(CommandsEvent.self).cmds.first)
    #expect(cmd.frame_seq == 1 && cmd.mode == "background")
    planner.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
        ["cmd_id": .string(cmd.cmd_id), "ok": true, "observed": ["completed_ticks": "25"]]
    ]]))
    planner.observe(sample(2, 23))
    planner.observe(sample(3, nil))
    #expect(model.frames == [1])
    planner.observe(sample(4, 26))
    #expect(model.frames == [1, 4])
    planner.observe(sample(5, nil))  // an idle heartbeat cannot replace evidence
    model.callbacks[1]("done \"Focused\"")
    #expect(!events.contains { $0.data["state"]?.string == "done" })
    #expect(model.frames == [1, 4, 4])
    model.callbacks[2]("YES")
    #expect(events.contains { $0.data["state"]?.string == "done" })
    #expect(!planner.canDeliver(wire))
}

@Test func nativeCancellationAndSteeringIgnoreLateReplies() throws {
    let provider = ScriptedNative()
    let planner = NativePlanner(provider: provider, mode: .drive)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    planner.observe(sample(1, 1))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "search"]))
    let id = try #require(events.first?.data["task_id"]?.string)
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: [
        "task_id": .string(id), "text": "change query", "continuation": "steer", "after_ticks": "5"
    ]))
    provider.callbacks[0]("press return")
    #expect(!events.contains { $0.type == EventType.confirmRequest })
    planner.observe(sample(2, 6))
    #expect(provider.contexts.last?.contains("change query") == true)
    provider.callbacks[1]("click 1 1")
    let confirmation = try #require(events.first { $0.type == EventType.confirmRequest })
    planner.receive(Envelope(type: EventType.inputNack, ts: 0, data: ["scope": "escape"]))
    #expect(!planner.canDeliver(confirmation))
    planner.receive(Envelope(type: EventType.confirmReply, ts: 0, data: [
        "confirm_id": confirmation.data["confirm_id"]!, "approved": true
    ]))
    #expect(!events.contains { $0.type == EventType.commands })
}

@Test func nativeDeniesUnsafeAndMultipleCommandsEvenWithoutPrompts() {
    for plan in ["type \"sudo test\"", "click 1 2\npress return", "hold cmd", "open Safari"] {
        let provider = ScriptedNative()
        let planner = NativePlanner(provider: provider, mode: .drive, confirmations: false)
        var events: [Envelope] = []
        planner.event = { events.append($0) }
        planner.observe(sample(1, 1))
        planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "fixture"]))
        provider.callbacks[0](plan)
        #expect(events.contains { $0.data["state"]?.string == "stopped" })
        #expect(!events.contains { $0.type == EventType.commands })
        planner.close()
    }
}

@Test func nativeHTTPUsesFixedOriginsAndRejectsPartialTurns() throws {
    let fixtures: [(NativeHTTP, String, String?, JSONValue)] = [
        (.ollama, "127.0.0.1", nil, ["message": ["content": "ok"]]),
        (.openai, "api.openai.com", "Authorization", [
            "status": "completed", "output": [["content": [["type": "output_text", "text": "ok"]]]]
        ]),
        (.anthropic, "api.anthropic.com", "x-api-key", ["stop_reason": "end_turn", "content": [["type": "text", "text": "ok"]]]),
        (.gemini, "generativelanguage.googleapis.com", "x-goog-api-key", [
            "candidates": [["finishReason": "STOP", "content": ["parts": [["thought": true, "text": "skip"], ["text": "ok"]]]]]
        ]),
        (.openrouter, "openrouter.ai", "Authorization", ["choices": [["finish_reason": "stop", "message": ["content": "ok"]]]])
    ]
    for (vendor, host, header, response) in fixtures {
        let req = try vendor.request(model: "test", key: "fixture-credential", instructions: "system", context: "task", jpeg: Data([1]))
        #expect(req.url?.host == host)
        if let header {
            #expect(req.value(forHTTPHeaderField: header)?.contains("fixture-credential") == true)
            #expect(throws: URLError.self) {
                try vendor.request(model: "test", key: nil, instructions: "", context: "", jpeg: Data())
            }
        } else { #expect(req.value(forHTTPHeaderField: "Authorization") == nil) }
        #expect(!String(decoding: req.httpBody!, as: UTF8.self).contains("fixture-credential"))
        #expect(vendor.completion(response) == "ok")
        #expect(vendor.completion(["status": "incomplete", "done": false]) == nil)
    }
}

@Test func nativePlannerDeclineAndNegativeVerificationCannotComplete() throws {
    let model = ScriptedNative()
    let planner = NativePlanner(provider: model, mode: .background)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    planner.observe(sample(1, 5))
    let input = Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "select the field"])
    planner.receive(input)
    model.callbacks[0]("click 9 8")
    let confirmation = try #require(events.last?.data["confirm_id"]?.string)
    planner.receive(Envelope(type: EventType.confirmReply, ts: 0, data: ["confirm_id": .string(confirmation), "approved": false]))
    #expect(events.contains { $0.data["phase"]?.string == "cancelled" })
    planner.receive(input)
    model.callbacks[1]("done \"selected\"")
    model.callbacks[2]("NO")
    #expect(!events.contains { $0.type == EventType.commands || $0.data["state"]?.string == "done" })
    #expect(events.filter { $0.data["state"]?.string == "stopped" }.count == 2)
}

@Test func directMatchRejectsAmbiguityAndPreservesLiteralSelection() {
    let button = AXElementInfo(role: "AXButton", title: "Search", x: 1, y: 1, w: 4, h: 4, n: 1)
    let other = AXElementInfo(role: "AXButton", title: "Search", x: 6, y: 1, w: 4, h: 4, n: 2)
    #expect(DirectMatch.candidates("search", hint: .button, in: [button, other]) == [1, 2])
    #expect(DirectMatch.candidates("sea", hint: .any, in: [button]).isEmpty)
    #expect(DirectMatch.candidates("search", hint: .checkbox, in: [button]).isEmpty)
    #expect(DesktopRequest.parse("Click the search button.") == .click(target: "search", hint: .button))
    #expect(DesktopRequest.requestedCheckState("uncheck the box Notifications") == false)
    #expect(DesktopRequest.requestedCheckState("marca la casilla Noticias") == true)
    #expect(DesktopRequest.requestedCheckState("click Notifications") == nil)
    #expect(DesktopRequest.parse("type Hello  there!") == .typeText("Hello  there!"))
    #expect(DesktopRequest.parse("escribe Hola") == .typeText("Hola"))
    #expect(DesktopRequest.parse("type hello and press enter") == nil)
    #expect(DirectMatch.replacement(before: "a🙂c", location: 1, length: 2, text: "XY") == "aXYc")
    #expect(DirectMatch.replacement(before: "a🙂c", location: 2, length: 1, text: "X") == nil)
    #expect(DirectMatch.provesTyping(before: "a", expected: "b", actual: "b"))
    #expect(!DirectMatch.provesTyping(before: "a", expected: "b", actual: "aa"))
    #expect(!DirectMatch.provesTyping(before: "a", expected: "a", actual: "a"))
    #expect(NativePolicy.decide(.typeElement(n: 1, text: "sudo example"), mode: .drive, confirmations: false) == .deny)
}

@Test(arguments: [true, false])
func directReceiptNeverReplaysAction(_ proven: Bool) throws {
    let model = ScriptedNative()
    let planner = NativePlanner(provider: model, mode: .drive)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    let proposal = DirectProposal(line: try #require(CommandParser.parse("press #1")),
                                  ref: .init(table: "direct-test", n: 1), description: "Search")
    planner.resolveDirect = { _, _, reply in reply(.proposal(proposal)) }
    planner.observe(sample(1, 10))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "click Search"]))
    let confirm = try #require(events.first { $0.type == EventType.confirmRequest }?.data["confirm_id"]?.string)
    #expect(!events.contains { $0.type == EventType.commands })
    planner.receive(Envelope(type: EventType.confirmReply, ts: 0, data: ["confirm_id": .string(confirm), "approved": true]))
    let wire = try #require(events.first { $0.type == EventType.commands })
    let cmd = try #require(try wire.payload(CommandsEvent.self).cmds.first)
    #expect(cmd.element?.table == "direct-test" && model.frames.isEmpty)
    planner.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
        ["cmd_id": .string(cmd.cmd_id), "ok": true, "observed": [
            "completed_ticks": "25", "local_proof": .string(proven ? "verified" : "")]]
    ]]))
    planner.observe(sample(2, 24))
    #expect(model.frames.isEmpty)
    planner.observe(sample(3, 26))
    if !proven {
        try #require(model.frames == [3])
        model.callbacks[0]("click 10 15")
    }
    #expect(events.filter { $0.type == EventType.commands }.count == 1)
    #expect(events.contains { $0.data["state"]?.string == "done" } == proven)
    #expect(model.frames.count == (proven ? 0 : 1))
}

@Test func interruptedLookupCannotAuthorizeInput() throws {
    let provider = ScriptedNative()
    let planner = NativePlanner(provider: provider, mode: .drive, confirmations: false)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    var pending: ((DirectResolution) -> Void)?
    planner.resolveDirect = { _, _, reply in pending = reply }
    planner.observe(sample(1, 10))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "click Search"]))
    let reply = try #require(pending)
    planner.receive(Envelope(type: EventType.inputNack, ts: 0, data: ["scope": "escape"]))
    reply(.proposal(DirectProposal(line: try #require(CommandParser.parse("press #1")),
                                   ref: .init(table: "direct-test", n: 1), description: "Search")))
    #expect(provider.frames.isEmpty && !events.contains { $0.type == EventType.commands })
}

private final class OpenAIDryRunFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://api.openai.com/v1/responses",
              request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let ok = request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture"
        let response = HTTPURLResponse(url: url, statusCode: ok ? 200 : 404, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = #"data: {"type":"response.completed","response":{"status":"completed","output":[{"content":[{"type":"output_text","text":"click 10 15\ndone \"Search\""}]}]}}"#
        client?.urlProtocol(self, didLoad: Data(((ok ? body : "sensitive server text") + "\n\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Test(arguments: [true, false])
func openAIDryRunReportsStatusAndNeverPosts(_ ok: Bool) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [OpenAIDryRunFixture.self]
    let provider = HTTPProvider(model: "test", vendor: .openai, key: { ok ? "fixture" : "rejected" }, configuration: config)
    let planner = NativePlanner(provider: provider, mode: .dryRun)
    defer { planner.close() }
    var events = [Envelope]()
    planner.event = { events.append($0) }
    planner.observe(sample(1, 10))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "Find the most obvious button"]))
    for _ in 0..<100 {
        if events.contains(where: { $0.type == EventType.commands || $0.data["state"]?.string == "stopped" }) { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    if ok {
        let event = try #require(events.first { $0.type == EventType.commands })
        let cmd = try #require(try event.payload(CommandsEvent.self).cmds.first)
        #expect(cmd.mode == "dry-run" && cmd.line == "click 10 15")
        planner.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
            ["cmd_id": .string(cmd.cmd_id), "ok": true]
        ]]))
        #expect(events.contains { $0.data["state"]?.string == "done" })
    } else {
        #expect(!events.contains { $0.type == EventType.commands })
        let stopped = try #require(events.first { $0.data["state"]?.string == "stopped" })
        let message = try #require(try stopped.payload(TaskUpdated.self).notes?.last)
        #expect(message.contains("OpenAI HTTP 404") && !message.contains("sensitive"))
    }
}

@Test func keylessExerciseStaysOffline() throws {
    let model = ScriptedNative()
    let planner = NativePlanner(provider: model, mode: .dryRun)
    defer { planner.close() }
    var events = [Envelope]()
    planner.event = { events.append($0) }
    planner.observe(sample(1, 10))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "scroll down"]))
    let event = try #require(events.first { $0.type == EventType.commands })
    let cmd = try #require(try event.payload(CommandsEvent.self).cmds.first)
    #expect(model.frames.isEmpty && cmd.mode == "dry-run" && cmd.line.hasPrefix("scroll "))
}

@MainActor @Test(arguments: [true, false])
func failedCaptureEndsDryRunWithoutSubmittingStaleFrames(_ beforeRequest: Bool) throws {
    let provider = ScriptedNative()
    let planner = NativePlanner(provider: provider, mode: .dryRun)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    if beforeRequest {
        planner.observe(sample(1, 1))
        planner.captureFailed("Screen Recording required")
    }
    let request = Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "Find the button"])
    planner.receive(request)
    if !beforeRequest { planner.captureFailed("Screen Recording required") }
    let failure = try #require(events.first { $0.data["state"]?.string == "stopped" })
    #expect(try failure.payload(TaskUpdated.self).notes == ["Screen Recording required"])
    #expect(provider.frames.isEmpty)
    planner.captureStarted()
    planner.receive(request)
    planner.observe(sample(2, 2))
    #expect(provider.frames == [2])
}

@MainActor @Test func missingFirstFrameHasItsOwnDeadline() async throws {
    let provider = ScriptedNative()
    let planner = NativePlanner(provider: provider, mode: .dryRun)
    defer { planner.close() }
    var events: [Envelope] = []
    planner.event = { events.append($0) }
    planner.firstFrameWait = 0.01
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "Find a button"]))
    for _ in 0..<100 where !events.contains(where: { $0.data["state"]?.string == "stopped" }) {
        try await Task.sleep(for: .milliseconds(5))
    }
    let failure = try #require(events.first { $0.data["state"]?.string == "stopped" })
    #expect(try failure.payload(TaskUpdated.self).notes?.first?.contains("No screen frame") == true)
    planner.observe(sample(1, 3))
    #expect(provider.frames.isEmpty)
}

@MainActor @Test func dryRunDispatchesThroughRealSessionWithSyntheticFrame() async throws {
    var config = SessionConfig()
    config.mode = .dryRun
    config.captureEnabled = false
    config.brainURL = try #require(URL(string: "native://planner"))
    config.localModel = "fixture"
    config.nativeVendor = "openai"
    config.nativeKey = { Issue.record("Unexpected provider request"); return nil }
    let session = ClientSession(config: config)
    defer { session.close() }
    var outcomes: [ExecOutcome] = []
    var states: [String] = []
    session.events.task = { states.append($0.state) }
    session.events.commandDone = { _, outcome in outcomes.append(outcome) }
    session.connection.onEvent = { [weak session] in session?.handle($0) }
    session.connection.onOpen = { [weak session] in session?.opened() }
    session.connection.connect()
    session.sendText("scroll down")
    session.sendFrame(sample(1, 10))
    for _ in 0..<100 where !states.contains("done") { try await Task.sleep(for: .milliseconds(5)) }
    #expect(states == ["active", "done"])
    #expect(outcomes.count == 1 && outcomes.first?.via == "dry-run")
}

@Test func modelAppChoiceMustBeNamedAndReceivesVerifiedFeedback() throws {
    let model = ScriptedNative()
    let planner = NativePlanner(provider: model, mode: .background, confirmations: false)
    defer { planner.close() }
    let app = try #require(AppDestination(url: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), activate: true, bound: nil))
    var events = [Envelope]()
    planner.event = { events.append($0) }
    planner.resolveApplication = { request, reply in
        #expect(request.name == "TextEdit")
        reply(.application(app))
    }
    planner.observe(sample(1, 10))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0,
        data: ["text": "I need TextEdit in front of me. Where is the File menu?"]))
    model.callbacks[0](#"open "TextEdit""#)
    let wire = try #require(events.first { $0.type == EventType.commands })
    let cmd = try #require(try wire.payload(CommandsEvent.self).cmds.first)
    #expect(!events.contains { $0.type == EventType.confirmRequest })
    planner.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
        ["cmd_id": .string(cmd.cmd_id), "ok": true, "observed": ["local_proof": "verified", "completed_ticks": "20"]]
    ]]))
    planner.observe(sample(2, 19))
    #expect(model.frames == [1])
    planner.observe(sample(3, 21))
    try #require(model.frames == [1, 3])
    #expect(model.contexts[1].contains("macOS confirmed"))
    #expect(!model.contexts[1].contains("/System/Applications"))
    model.callbacks[1](#"open "TextEdit""#)
    #expect(events.filter { $0.type == EventType.commands }.count == 1)
    #expect(events.contains { $0.data["state"]?.string == "stopped" })
}

@Test func modelCannotOpenAnAppNamedOnlyOnScreen() {
    let model = ScriptedNative()
    let planner = NativePlanner(provider: model, mode: .background, confirmations: false)
    defer { planner.close() }
    var events = [Envelope]()
    planner.event = { events.append($0) }
    planner.resolveApplication = { _, _ in Issue.record("Unexpected lookup") }
    planner.observe(sample(1, 10))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "What is on my screen?"]))
    model.callbacks[0](#"open "Safari""#)
    #expect(!events.contains { $0.type == EventType.commands })
    #expect(events.contains { $0.data["state"]?.string == "stopped" })
    #expect(AppRequest(suggestion: "Google Chrome", instruction: "Put Chrome in front")?.name == "Google Chrome")
    #expect(AppRequest(suggestion: "Chrome", instruction: "What is chromebook?") == nil)
}

@Test func nextTurnUsesFrameMetadataAndConfirmedReceiptWithoutEchoingPayload() throws {
    let provider = ScriptedNative()
    let planner = NativePlanner(provider: provider, mode: .background, confirmations: false)
    defer { planner.close() }
    var events = [Envelope]()
    planner.event = { events.append($0) }
    planner.virtualCursor = { _ in (15, 21) }
    planner.observe(sample(1, 10))
    planner.receive(Envelope(type: EventType.inputTextAppend, ts: 0, data: ["text": "Use the fixture"]))
    #expect(provider.contexts.first?.contains("Virtual cursor: 15,21") == true)
    #expect(provider.contexts.first?.contains("Acknowledged inputs") == false)
    provider.callbacks[0]("type \"fixture payload\"")
    let id = try #require(events.last?.data["cmds"]?.array?.first?["cmd_id"]?.string)
    planner.receive(Envelope(type: EventType.commandResults, ts: 0, data: ["results": [
        ["cmd_id": .string(id), "ok": true, "observed": ["completed_ticks": "25"]]
    ]]))
    planner.observe(sample(2, 26))
    try #require(provider.contexts.count == 2)
    #expect(provider.contexts[1].contains("Frame 2"))
    #expect(provider.contexts[1].contains("typed 15 bytes"))
    #expect(!provider.contexts[1].contains("fixture payload"))
}
