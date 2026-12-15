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
