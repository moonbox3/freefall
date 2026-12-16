import Foundation
import CoreVideo
import FreefallCore

/// One session over the in-process planner, WebRTC or the v1 WebSocket.
/// Envelope and media callbacks arrive on the main queue.
public final class BrainConnection: NSObject, URLSessionWebSocketDelegate {
#if FREEFALL_RUST
    public static let nativeBuild = true
#else
    public static let nativeBuild = false
#endif
    public let url: URL
    public var onEvent: ((Envelope) -> Void)?
    public var onMedia: ((MediaFrame) -> Void)?
    public var onOpen: (() -> Void)?
    public var onClose: ((String) -> Void)?
    var task: URLSessionWebSocketTask?
    lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    public private(set) var isOpen = false
    public private(set) var sentFrames = 0
    public private(set) var sentEvents = 0

    public var usesVideo: Bool { url.scheme?.lowercased() == "rtc+https" }
#if FREEFALL_RTC
    private var rtc: RTCTransport?
#endif

    func sendVideo(_ pixels: CVPixelBuffer, nanoseconds: Int64) {
#if FREEFALL_RTC
        sentFrames += 1
        rtc?.video(pixels, nanoseconds: nanoseconds)
#endif
    }

    let local: NativePlanner?
    init(url: URL, model: String?, mode: InputMode, confirmations: Bool = true, vendor: String? = nil,
         useLocalSpeech: Bool = false, key: @escaping () -> String? = { nil }) {
        self.url = url
        let provider: NativeProvider?
        switch url.absoluteString {
        case "native://ollama":
            provider = model.flatMap { $0.isEmpty ? nil : HTTPProvider(model: $0) }
        case "native://planner":
            if let vendor, let service = NativeHTTP(rawValue: vendor), let model, !model.isEmpty {
                provider = HTTPProvider(model: model, vendor: service, key: key)
            } else { provider = nil }
#if FREEFALL_RTC
        case "native://openai":
            provider = model.flatMap { $0.isEmpty ? nil : RealtimeProvider(model: $0, key: key) }
#endif
        default: provider = nil
        }
        local = provider.map { NativePlanner(provider: $0, mode: mode, confirmations: confirmations,
                                             speech: useLocalSpeech && !($0 is NativeVoice) ? LocalSpeech.installed() : nil) }
    }
    public convenience init(url: URL) { self.init(url: url, model: nil, mode: .dryRun) }

    var requestEvidence: ((UInt64) -> Void)? {
        didSet { local?.requestEvidence = requestEvidence }
    }

    func switchDisplay(to id: UInt32) -> Bool {
        local?.switchDisplay(to: id) ?? false
    }

    func observeLocal(_ frame: CapturedFrame) -> Bool {
        guard let local else { return false }
        local.observe(frame)
        return true
    }

    public func connect() {
        if url.scheme == "native" {
            guard let local else {
                onClose?("Choose a supported native planner and model. Realtime needs make native.")
                return
            }
            local.event = { [weak self] env in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.local?.canDeliver(env) == true else { return }
                    self.onEvent?(env)
                }
            }
            local.connect(ready: { [weak self] in
                self?.isOpen = true
                self?.onOpen?()
            }, failed: { [weak self] reason in
                self?.isOpen = false
                self?.onClose?(reason)
            })
            return
        }
        if usesVideo {
#if FREEFALL_RTC
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false), components.host != nil else {
                onClose?("Invalid RTC signaling URL")
                return
            }
            components.scheme = "https"
            guard let endpoint = components.url else { onClose?("Invalid RTC signaling URL"); return }
            let peer = RTCTransport()
            rtc = peer
            peer.opened = { [weak self] in
                self?.isOpen = true
                self?.onOpen?()
            }
            peer.failed = { [weak self] reason in
                self?.isOpen = false
                self?.onClose?(reason)
            }
            peer.received = { [weak self] data, binary in
                if binary, let frame = try? MediaFrame.decode(data) { self?.onMedia?(frame) }
                if !binary, let text = String(data: data, encoding: .utf8), let env = try? Envelope.decode(text) {
                    self?.onEvent?(env)
                }
            }
            peer.connect(to: endpoint)
#else
            onClose?("Use the native WebRTC build for this endpoint")
#endif
            return
        }
        let t = session.webSocketTask(with: url)
        t.maximumMessageSize = 16 << 20
        task = t
        t.resume()
        receive()
    }

    // Mic callbacks arrive on an audio thread, but the final chunk and
    // release arrive on main. Drain in microphone order before committing.
    private let audioLock = NSLock()
    private var pendingAudio = Data()

    private func drainAudio(discard: Bool = false) {
        audioLock.lock()
        let data = pendingAudio
        pendingAudio = Data()
        audioLock.unlock()
        if !discard, !data.isEmpty { local?.audio(data) }
    }

    public func close() {
        drainAudio(discard: true)
        local?.close()
#if FREEFALL_RTC
        rtc?.close()
        rtc = nil
#endif
        task?.cancel(with: .normalClosure, reason: nil)
        isOpen = false
    }

    public func send(_ env: Envelope) {
        if let local {
            if env.type == EventType.inputAudioEnd { drainAudio() }
            if [EventType.inputNack, EventType.liveStart, EventType.liveStop].contains(env.type) {
                drainAudio(discard: true)
            }
            local.receive(env)
            return
        }
        guard let text = try? env.encoded() else { return }
        sentEvents += 1
#if FREEFALL_RTC
        if let rtc { rtc.send(Data(text.utf8), binary: false); return }
#endif
        task?.send(.string(text)) { [weak self] err in
            if let err { self?.closed("send failed: \(err.localizedDescription)") }
        }
    }

    public func send(media: MediaFrame) {
        if local != nil {
            if media.kind == .pcm16 {
                audioLock.lock()
                let schedule = pendingAudio.isEmpty
                pendingAudio.append(media.payload)
                audioLock.unlock()
                if schedule { DispatchQueue.main.async { [weak self] in self?.drainAudio() } }
            }
            return
        }
        sentFrames += 1
#if FREEFALL_RTC
        if let rtc { rtc.send(media.encoded(), binary: true); return }
#endif
        task?.send(.data(media.encoded())) { [weak self] err in
            if let err { self?.closed("send failed: \(err.localizedDescription)") }
        }
    }

    func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let e):
                if (e as? URLError)?.code == .badServerResponse {
                    let status = (self.task?.response as? HTTPURLResponse).map { " (HTTP \($0.statusCode))" } ?? ""
                    let hint = self.url.absoluteString == Freefall.defaultBrainURL
                        ? "Check port 8765 or use native://planner in Settings → General."
                        : "Check the Brain URL in Settings → General."
                    self.closed("WebSocket connection refused\(status). " + hint)
                } else { self.closed(e.localizedDescription) }
            case .success(let msg):
                if case .string(let s) = msg, let env = try? Envelope.decode(s) {
                    DispatchQueue.main.async { self.onEvent?(env) }
                } else if case .data(let d) = msg, let m = try? MediaFrame.decode(d) {
                    DispatchQueue.main.async { self.onMedia?(m) }
                }
                self.receive()
            }
        }
    }

    func closed(_ why: String) {
        guard isOpen || task != nil else { return }
        isOpen = false
        task = nil
        DispatchQueue.main.async { self.onClose?(why) }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        isOpen = true
        DispatchQueue.main.async { self.onOpen?() }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
    {
        let r = reason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        closed("closed (\(closeCode.rawValue))\(r.isEmpty ? "" : ": " + r)")
    }
}
