#if FREEFALL_RTC
import Foundation
import WebRTC

/// A Freefall peer accepts one complete SDP offer, then speaks the existing
/// control protocol on an ordered channel. Only video uses a native RTP track.
final class RTCTransport: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCVideoEncoderFactoryH264(),
                                        decoderFactory: RTCVideoDecoderFactoryH264())
    }()
    private let factory: RTCPeerConnectionFactory
    init(factory: RTCPeerConnectionFactory? = nil) {
        self.factory = factory ?? Self.factory
        super.init()
    }
    private let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var source: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private var timeout: DispatchWorkItem?
    private var exchange: URLSessionDataTask?
    private var signaling: URLSession?
    private var offered = false
    private var realtime = false
    var signal: ((URLRequest) -> Void)?
    var diagnostics: String {
        guard let pc = peer else { return "closed" }
        return "ice=\(pc.iceConnectionState.rawValue), remote=\(pc.remoteDescription != nil), channel=\(channel?.readyState.rawValue ?? -1), candidates=\(pc.localDescription?.sdp.components(separatedBy: "a=candidate:").count ?? 0)"
    }
    var offer: ((String) -> Void)?
    var opened: (() -> Void)?
    var received: ((Data, Bool) -> Void)?
    var failed: ((String) -> Void)?
    var remoteTrack: ((RTCVideoTrack) -> Void)?

    func connect(to url: URL) {
        offer = { [weak self] sdp in self?.post(sdp, to: url) }
        start()
    }

    private func post(_ sdp: String, to url: URL) {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.httpBody = Data(sdp.utf8)
        request.setValue("application/sdp", forHTTPHeaderField: "Content-Type")
        exchangeSDP(request)
    }

    func exchangeSDP(_ request: URLRequest) {
        if let signal { signal(request); return }
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        signaling = session
        exchange = session.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self, self.peer != nil else { return }
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      let data, data.count <= 1024 * 1024, let sdp = String(data: data, encoding: .utf8) else {
                    self.fail("WebRTC offer rejected")
                    return
                }
                self.accept(sdp)
            }
        }
        exchange?.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func start(answering remote: String? = nil, realtime: Bool = false) {
        self.realtime = realtime
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        guard let pc = factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else {
            failed?("Cannot create WebRTC peer")
            return
        }
        peer = pc
        let deadline = DispatchWorkItem { [weak self] in self?.fail("WebRTC handshake timed out") }
        timeout = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: deadline)
        if let remote {
            pc.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: remote)) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, let peer = self.peer else { return }
                    guard error == nil else { self.fail("Invalid offer"); return }
                    peer.answer(for: self.constraints, completionHandler: self.localDescription)
                }
            }
            return
        }
        let options = RTCRtpTransceiverInit()
        if realtime {
            // The app owns microphone consent, capture and PCM framing.
            // Never let WebRTC start a second microphone.
            options.direction = .recvOnly
            guard pc.addTransceiver(of: .audio, init: options) != nil else { fail("Cannot negotiate audio"); return }
        } else {
            let video = factory.videoSource(forScreenCast: true)
            source = video
            capturer = RTCVideoCapturer(delegate: video)
            let track = factory.videoTrack(with: video, trackId: "screen")
            options.direction = .sendOnly
            guard pc.addTransceiver(with: track, init: options) != nil else { fail("Cannot negotiate video"); return }
        }
        guard let data = pc.dataChannel(forLabel: realtime ? "oai-events" : "freefall.v1", configuration: RTCDataChannelConfiguration()) else {
            fail("Cannot create screen or control stream")
            return
        }
        channel = data
        data.delegate = self
        pc.offer(for: constraints, completionHandler: localDescription)
    }

    private func localDescription(_ sdp: RTCSessionDescription?, _ error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let pc = self.peer else { return }
            guard error == nil, let sdp else { self.fail("Cannot create local description"); return }
            pc.setLocalDescription(sdp) { [weak self] error in
                DispatchQueue.main.async {
                    if error != nil { self?.fail("Cannot apply local description") }
                    else { self?.gathered() }
                }
            }
        }
    }

    private func gathered() {
        guard !offered, let pc = peer, pc.iceGatheringState == .complete, let sdp = pc.localDescription else { return }
        offered = true
        offer?(sdp.sdp)
    }

    func accept(_ answer: String) {
        guard realtime || answer.contains("H264/90000") else { fail("Peer did not negotiate H.264"); return }
        peer?.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer)) { [weak self] error in
            if error != nil { DispatchQueue.main.async { self?.fail("Invalid WebRTC answer") } }
        }
    }

    func send(_ bytes: Data, binary: Bool) {
        guard let channel, channel.readyState == .open, channel.bufferedAmount < 1024 * 1024,
              channel.sendData(RTCDataBuffer(data: bytes, isBinary: binary)) else {
            fail("WebRTC control channel unavailable or congested")
            return
        }
    }

    func video(_ buffer: CVPixelBuffer, nanoseconds: Int64) {
        guard let capturer, channel?.readyState == .open else { return }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: nanoseconds)
        source?.capturer(capturer, didCapture: frame)
    }

    private func fail(_ reason: String) {
        guard peer != nil else { return }
        close()
        failed?(reason)
    }

    func close() {
        timeout?.cancel()
        exchange?.cancel()
        signaling?.invalidateAndCancel()
        signaling = nil
        channel?.delegate = nil
        channel?.close()
        channel = nil
        peer?.delegate = nil
        peer?.close()
        peer = nil
        source = nil
        capturer = nil
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        DispatchQueue.main.async { [weak self] in
            guard let self, dataChannel === self.channel else { return }
            switch dataChannel.readyState {
            case .open:
                guard self.timeout != nil else { return }
                self.timeout?.cancel()
                self.timeout = nil
                self.opened?()
            case .closed, .closing: self.fail("WebRTC channel closed")
            default: break
            }
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.channel === dataChannel else { return }
            self.received?(buffer.data, buffer.isBinary)
        }
    }
    func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceGatheringState) {
        DispatchQueue.main.async { [weak self] in self?.gathered() }
    }
    func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceConnectionState) {
        if state == .failed || state == .closed {
            DispatchQueue.main.async { [weak self] in self?.fail("WebRTC peer disconnected") }
        }
    }
    func peerConnection(_ pc: RTCPeerConnection, didOpen data: RTCDataChannel) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer != nil, self.channel == nil, data.label == (self.realtime ? "oai-events" : "freefall.v1") else { return }
            self.channel = data
            data.delegate = self
            self.dataChannelDidChangeState(data)
        }
    }
    func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {
    }
    func peerConnection(_ pc: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
        if let track = rtpReceiver.track as? RTCVideoTrack {
            DispatchQueue.main.async { [weak self] in self?.remoteTrack?(track) }
        }
    }
    func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCSignalingState) {}
    func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}
#endif
