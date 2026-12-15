import Foundation
import FreefallCore

/// Providers return untrusted text. Only NativePlanner can authorize a line.
/// All callbacks arrive on the main queue and cancellation revokes a turn.
protocol NativeProvider: AnyObject {
    var name: String { get }
    func connect(ready: @escaping () -> Void, failed: @escaping (String) -> Void)
    func submit(instructions: String, context: String, frame: CapturedFrame, reply: @escaping (String?) -> Void)
    func cancel()
    func close()
}

/// Per-turn preview text is presentation only. It never authorizes input.
protocol NativeStreaming: AnyObject {
    var preview: ((String) -> Void)? { get set }
    var referenceJPEG: Data? { get set }
}

protocol NativeSpeechActivity: AnyObject {
    var speechBegan: (() -> Void)? { get set }
}

protocol NativeVoice: AnyObject {
    var transcript: ((String) -> Void)? { get set }
    var voiceError: ((String) -> Void)? { get set }
    func listen(_ enabled: Bool)
    func append(_ pcm: Data)
    func commit()
    func clearAudio()
}

final class HTTPProvider: NSObject, NativeProvider, NativeStreaming, URLSessionDataDelegate, @unchecked Sendable {
    var preview: ((String) -> Void)?
    var referenceJPEG: Data?
    let model: String
    let vendor: NativeHTTP
    private let key: () -> String?
    var name: String { vendor.rawValue + ":" + model }
    private let configuration: URLSessionConfiguration
    private lazy var http = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    private var request: URLSessionDataTask?
    private var stream: NativeHTTPStream?
    private var completion: ((String?) -> Void)?

    init(model: String, vendor: NativeHTTP = .ollama, key: @escaping () -> String? = { nil }, configuration: URLSessionConfiguration = .ephemeral) {
        self.vendor = vendor
        self.key = key
        self.model = model
        self.configuration = configuration
    }

    func connect(ready: @escaping () -> Void, failed: @escaping (String) -> Void) { ready() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func submit(instructions: String, context: String, frame: CapturedFrame, reply: @escaping (String?) -> Void) {
        cancel()
        guard let req = try? vendor.request(model: model, key: vendor == .ollama ? nil : key(),
                                            instructions: instructions, context: context, jpeg: frame.jpeg,
                                            referenceJPEG: referenceJPEG) else {
            reply(nil)
            return
        }
        completion = reply
        request = http.dataTask(with: req)
        request?.resume()
    }

    // Delegate callbacks and planner cancellation are serialized on the main
    // queue. A cancelled task can still deliver data or a final callback.
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === request, (response as? HTTPURLResponse)?.statusCode == 200 else {
            completionHandler(.cancel)
            return
        }
        stream = NativeHTTPStream(vendor, mime: response.mimeType)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === request, let stream else { return }
        do {
            try stream.feed(data) { if self.request === dataTask { self.preview?($0) } }
        } catch {
            dataTask.cancel()
            complete(dataTask, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === request else { return }
        let result = error == nil ? try? stream?.finish { if self.request === task { self.preview?($0) } } : nil
        complete(task, result)
    }

    private func complete(_ task: URLSessionTask, _ result: String?) {
        guard task === request else { return }
        let reply = completion
        request = nil
        completion = nil
        stream = nil
        reply?(result)
    }

    func cancel() {
        request?.cancel()
        request = nil
        stream = nil
        completion = nil
    }

    func close() {
        cancel()
        referenceJPEG = nil
        preview = nil
        http.invalidateAndCancel()
    }
}
