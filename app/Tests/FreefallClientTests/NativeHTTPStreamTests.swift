import Foundation
import Testing
@testable import FreefallClient
import FreefallCore

@Suite struct NativeHTTPStreamTests {
    private func fixture(_ vendor: NativeHTTP) -> (String, [String]) {
        switch vendor {
        case .ollama:
            return ("application/x-ndjson", [
                #"{"message":{"content":"say "},"done":false}"#,
                #"{"message":{"content":"你好"},"done":false}"#,
                #"{"message":{"content":""},"done":true,"done_reason":"stop"}"#
            ])
        case .openai:
            return ("text/event-stream", [
                #"{"type":"response.output_text.delta","delta":"say "}"#,
                #"{"type":"response.output_text.delta","delta":"你好"}"#,
                #"{"type":"response.completed","response":{"status":"completed","output":[{"content":[{"type":"output_text","text":"say 你好"}]}]}}"#
            ])
        case .anthropic:
            return ("text/event-stream", [
                #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"say "}}"#,
                #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"你好"}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#,
                #"{"type":"message_stop"}"#
            ])
        case .gemini:
            return ("text/event-stream", [
                #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"ignored"},{"text":"say "}]}}]}"#,
                #"{"candidates":[{"content":{"parts":[{"text":"你好"}]}}]}"#,
                #"{"candidates":[{"finishReason":"STOP"}]}"#
            ])
        case .openrouter:
            return ("text/event-stream", [
                #"{"choices":[{"delta":{"content":"say "},"finish_reason":null}]}"#,
                #"{"choices":[{"delta":{"content":"你好"}}]}"#,
                #"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#
            ])
        }
    }

    @Test(arguments: NativeHTTP.allCases)
    func partialNetworkFragmentsNeverCompleteATurn(_ vendor: NativeHTTP) throws {
        let (mime, parts) = fixture(vendor)
        let stream = NativeHTTPStream(vendor, mime: mime)
        let partial = NativeHTTPStream(vendor, mime: mime)
        var previews: [String] = []
        for (i, part) in parts.enumerated() {
            let line = vendor == .ollama ? part + "\n" : ": ping\r\nevent: test\r\ndata: \(part)\r\n\r\n"
            for byte in line.utf8 {
                try stream.feed(Data([byte])) { previews.append($0) }
            }
            if i == 0 { #expect(previews == ["say "]) }
            if i < parts.count - 1 { try partial.feed(Data(line.utf8)) { _ in } }
        }
        if vendor == .openrouter { try stream.feed(Data("data: [DONE]\n\n".utf8)) { _ in } }
        #expect(try stream.finish { _ in } == "say 你好")
        #expect(previews == ["say ", "你好"])
        #expect(throws: URLError.self) { try partial.finish { _ in } }
    }

    @Test(arguments: NativeHTTP.allCases)
    func explicitHistoryPrecedesTheCurrentImage(_ vendor: NativeHTTP) throws {
        func body(_ prior: Data?) throws -> String {
            let req = try vendor.request(model: "fixture", key: "key", instructions: "rules", context: "goal",
                                         jpeg: Data([4, 5, 6]), referenceJPEG: prior)
            if vendor == .gemini { #expect(req.url?.absoluteString.hasSuffix(":streamGenerateContent?alt=sse") == true) }
            let bytes = try #require(req.httpBody)
            return String(decoding: bytes, as: UTF8.self)
        }
        let pair = try body(Data([1, 2, 3]))
        let old = try #require(pair.range(of: "AQID"))
        let current = try #require(pair.range(of: "BAUG"))
        #expect(old.lowerBound < current.lowerBound)
        #expect(pair.contains("historical context"))
        #expect(try !body(nil).contains("AQID"))
        #expect(throws: URLError.self) { try body(Data(count: 65_537)) }
    }

    @Test func failedOrOversizedStreamsAreNotCommands() throws {
        for bad in [
            #"{"type":"error"}"#,
            #"{"type":"response.failed"}"#,
            #"{"type":"response.incomplete"}"#,
            "[DONE]"
        ] {
            let stream = NativeHTTPStream(.openai, mime: "text/event-stream")
            #expect(throws: URLError.self) { try stream.feed(Data("data: \(bad)\n\n".utf8)) { _ in } }
        }
        let stream = NativeHTTPStream(.ollama, mime: "application/x-ndjson")
        #expect(throws: URLError.self) { try stream.feed(Data(count: 1_048_577)) { _ in } }
    }
}

private final class StreamFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/x-ndjson"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let bytes = Data("""
        {"message":{"content":"first"},"done":false}
        {"message":{"content":"second"},"done":true}

        """.utf8)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Test func nativeStreamCancellationRevokesEvenBufferedDeltas() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StreamFixture.self]
    let provider = HTTPProvider(model: "test", configuration: configuration)
    defer { provider.close() }
    let screen = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 40, heightPt: 40, scale: 1)
    let frame = CapturedFrame(jpeg: Data([1]), seq: 1, ts: 0, width: 40, height: 40, display: screen)
    var previews: [String] = []
    var completed: [String] = []
    provider.preview = { delta in
        #expect(Thread.isMainThread)
        previews.append(delta)
        if previews.count == 1 {
            provider.cancel()
            provider.submit(instructions: "", context: "", frame: frame) { completed.append($0 ?? "nil") }
        }
    }
    provider.submit(instructions: "", context: "", frame: frame) { _ in completed.append("obsolete") }
    for _ in 0..<100 where completed.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(previews == ["first", "first", "second"])
    #expect(completed == ["firstsecond"])
}
