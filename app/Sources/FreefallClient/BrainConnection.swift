import Foundation
import CoreVideo
import FreefallCore

/// One WebSocket to the brain (`/v1/session`). Text frames are JSON
/// envelopes, binary frames are media. Callbacks arrive on the main queue.
public final class BrainConnection: NSObject, URLSessionWebSocketDelegate {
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

    private let local: LocalPlanner?
    init(url: URL, model: String?, mode: InputMode) {
        self.url = url
        local = url.absoluteString == "native://ollama" ? LocalPlanner(model: model ?? "", mode: mode) : nil
    }
    public convenience init(url: URL) { self.init(url: url, model: nil, mode: .dryRun) }

    func observeLocal(_ frame: CapturedFrame) -> Bool {
        guard let local else { return false }
        local.observe(frame)
        return true
    }

    public func connect() {
        if url.scheme == "native" {
            guard let local else {
                onClose?("Select Local, a model, and Guide or Dry-run for native Ollama.")
                return
            }
            local.event = { [weak self] env in
                DispatchQueue.main.async { [weak self] in self?.onEvent?(env) }
            }
            isOpen = true
            onOpen?()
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

    public func close() {
        local?.close()
#if FREEFALL_RTC
        rtc?.close()
        rtc = nil
#endif
        task?.cancel(with: .normalClosure, reason: nil)
        isOpen = false
    }

    public func send(_ env: Envelope) {
        if let local { local.receive(env); return }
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
        guard local == nil else { return }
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
                self.closed(e.localizedDescription)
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
