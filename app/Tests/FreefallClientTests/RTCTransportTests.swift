#if FREEFALL_RTC
import Foundation
import CoreVideo
import Testing
import WebRTC
@testable import FreefallClient

private final class FrameProbe: NSObject, RTCVideoRenderer {
    private let lock = NSLock()
    private var count = 0
    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        if let frame, frame.width == 320, frame.height == 240 {
            lock.lock()
            count += 1
            lock.unlock()
        }
    }
    var decoded: Bool { lock.lock(); defer { lock.unlock() }; return count > 0 }
}

/// Two local peers, synthetic pixels, no screen, microphone or model.
@MainActor @Test func nativeH264AndControlRoundTrip() async throws {
    RTCInitializeSSL()
    let factory = RTCPeerConnectionFactory(encoderFactory: RTCVideoEncoderFactoryH264(),
                                           decoderFactory: RTCVideoDecoderFactoryH264())
    let options = RTCPeerConnectionFactoryOptions()
    options.ignoreLoopbackNetworkAdapter = false
    options.ignoreEthernetNetworkAdapter = true
    options.ignoreWiFiNetworkAdapter = true
    options.ignoreVPNNetworkAdapter = true
    options.ignoreCellularNetworkAdapter = true
    factory.setOptions(options)
    let sender = RTCTransport(factory: factory)
    let receiver = RTCTransport(factory: factory)
    let probe = FrameProbe()
    defer { sender.close(); receiver.close() }
    var failure: String?
    var opened = false
    var received = false
    var h264 = false
    var track: RTCVideoTrack?
    sender.failed = { failure = $0 }
    receiver.failed = { failure = $0 }
    sender.offer = { [weak receiver] sdp in receiver?.start(answering: sdp) }
    receiver.offer = { [weak sender] answer in
        h264 = answer.contains("H264/90000")
        sender?.accept(answer)
    }
    receiver.remoteTrack = { video in track = video; video.add(probe) }
    sender.opened = { opened = true }
    receiver.received = { bytes, binary in
        received = !binary && bytes == Data("hello".utf8)
    }
    var pixels: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &pixels)
    let pb = try #require(pixels)
    CVPixelBufferLockBaseAddress(pb, [])
    memset(CVPixelBufferGetBaseAddress(pb)!, 120, CVPixelBufferGetDataSize(pb))
    CVPixelBufferUnlockBaseAddress(pb, [])
    sender.start()
    for _ in 0..<200 {
        if failure != nil || (received && probe.decoded) { break }
        if opened {
            if !received { sender.send(Data("hello".utf8), binary: false) }
            sender.video(pb, nanoseconds: Int64(DispatchTime.now().uptimeNanoseconds))
        }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    #expect(opened, "Sender: \(sender.diagnostics), receiver: \(receiver.diagnostics)")
    #expect(failure == nil)
    #expect(h264)
    #expect(received)
    #expect(track != nil)
    #expect(probe.decoded)
}
#endif

#if FREEFALL_RTC
import FreefallCore

@MainActor @Test func realtimeWebRTCProviderAgainstLocalPeer() async throws {
    RTCInitializeSSL()
    let factory = RTCPeerConnectionFactory(encoderFactory: RTCVideoEncoderFactoryH264(),
                                           decoderFactory: RTCVideoDecoderFactoryH264())
    let options = RTCPeerConnectionFactoryOptions()
    options.ignoreLoopbackNetworkAdapter = false
    options.ignoreEthernetNetworkAdapter = true
    options.ignoreWiFiNetworkAdapter = true
    options.ignoreVPNNetworkAdapter = true
    options.ignoreCellularNetworkAdapter = true
    factory.setOptions(options)
    let client = RTCTransport(factory: factory)
    let server = RTCTransport(factory: factory)
    let provider = RealtimeProvider(model: "gpt-realtime-2.1", key: { "test-only" }, transport: client)
    defer { provider.close(); server.close() }
    var ready = false
    var failure: String?
    var gotRequest = false
    var gotAudio = false
    var answer: String?
    var speech: String?
    var image: String?
    var previews: [String] = []
    var referencedAudio = false
    var turnDetection: JSONValue?
    client.signal = { [weak server] request in
        guard request.url?.absoluteString == "https://api.openai.com/v1/realtime/calls",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only",
              let data = request.httpBody, let body = String(data: data, encoding: .utf8),
              let start = body.range(of: "v=0\r\n"), let end = body.range(of: "\r\n--Freefall-", range: start.upperBound..<body.endIndex)
        else { failure = "Bad signaling request"; return }
        let sdp = String(body[start.lowerBound..<end.lowerBound])
        gotRequest = body.contains("gpt-realtime-2.1") && !body.contains("test-only") &&
            sdp.contains("m=audio") && !sdp.contains("m=video")
        server?.start(answering: sdp, realtime: true)
    }
    server.offer = { [weak client] in client?.accept($0) }
    server.failed = { failure = $0 }
    let send: (JSONValue) -> Void = { value in
        server.send(try! JSONEncoder().encode(value), binary: false)
    }
    server.opened = { send(["type": "session.created"]) }
    server.received = { bytes, _ in
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: bytes) else { return }
        switch json["type"]?.string {
        case "response.create":
            let response = json["response"]!
            image = response["input"]?.array?.last?["content"]?.array?.last?["image_url"]?.string
            referencedAudio = response["input"]?.array?.first?["id"]?.string == "utt"
            send(["type": "response.created", "response": ["id": "turn1", "metadata": response["metadata"]!]])
            send(["type": "response.output_text.delta", "response_id": "old", "delta": "ignored"])
            send(["type": "response.output_text.delta", "response_id": "turn1", "delta": "done"])
            func done(_ token: JSONValue, _ text: String) {
                send(["type": "response.done", "response": [
                    "status": "completed", "metadata": ["turn": token],
                    "output": [["type": "message", "content": [["type": "output_text", "text": .string(text)]]]]
                ]])
            }
            done("old", "stale")
            done(response["metadata"]!["turn"]!, "done \"checked\"")
        case "session.update":
            turnDetection = json["session"]?["audio"]?["input"]?["turn_detection"]
        case "input_audio_buffer.append":
            gotAudio = json["audio"]?.string == Data(repeating: 0, count: 4800).base64EncodedString()
        case "input_audio_buffer.commit":
            send(["type": "input_audio_buffer.committed", "item_id": "utt"])
            send(["type": "conversation.item.input_audio_transcription.completed", "item_id": "utt", "transcript": "hello"])
        default: break
        }
    }
    provider.preview = { previews.append($0) }
    provider.connect(ready: { ready = true }, failed: { failure = $0 })
    for _ in 0..<200 {
        if ready || failure != nil { break }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    defer { server.received = nil; server.opened = nil }
    try #require(ready && gotRequest && failure == nil)
    let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 10, heightPt: 10, scale: 1)
    let frame = CapturedFrame(jpeg: Data([1, 2]), seq: 1, ts: 0, width: 10, height: 10, display: display)
    provider.transcript = { [weak provider] text in
        speech = text
        provider?.submit(instructions: "test", context: text, frame: frame) { answer = $0 }
    }
    provider.append(Data(repeating: 0, count: 4800))
    provider.commit()
    for _ in 0..<100 {
        if answer != nil && speech != nil { break }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    #expect(gotAudio && referencedAudio)
    #expect(previews == ["done"])
    #expect(speech == "hello")
    #expect(image == "data:image/jpeg;base64,AQI=")
    #expect(answer == "done \"checked\"")
    provider.listen(true)
    for _ in 0..<100 where turnDetection == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(turnDetection?["type"]?.string == "semantic_vad")
    #expect(turnDetection?["eagerness"]?.string == "low")
    #expect(turnDetection?["create_response"]?.bool == false)
    #expect(turnDetection?["interrupt_response"]?.bool == false)
    provider.listen(false)
    #expect(failure == nil)
}
#endif
