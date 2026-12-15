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
    #expect(LocalPlanner(model: "test", mode: .background) == nil)
    #expect(LocalPlanner(model: "test", mode: .drive) == nil)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ModelFixture.self]
    let planner = try #require(LocalPlanner(model: "test", mode: .dryRun, configuration: configuration))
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
