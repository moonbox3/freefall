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
