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
    private(set) var failure: String?

    static func failureMessage(status: Int, vendor: NativeHTTP) -> String {
        let service = vendor == .openai ? "OpenAI" : vendor.rawValue
        let hint: String
        switch status {
        case 401: hint = "Check the API key in Settings → Models."
        case 403, 404: hint = "Check model access and the model name in Settings → Models."
        case 400, 422: hint = "Check that the model supports image input and streaming."
        case 429: hint = "Check API quota or retry later."
        default: hint = "Try again or check the provider status."
        }
        return "\(service) HTTP \(status). " + hint
    }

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
        failure = nil
        let apiKey = vendor == .ollama ? nil : key()
        guard let req = try? vendor.request(model: model, key: apiKey,
                                            instructions: instructions, context: context, jpeg: frame.jpeg,
                                            referenceJPEG: referenceJPEG) else {
            failure = vendor != .ollama && (apiKey ?? "").isEmpty
                ? "Missing API key. Check Settings → Models." : "Check the model in Settings → Models."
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
        guard dataTask === request else { completionHandler(.cancel); return }
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            failure = Self.failureMessage(status: status, vendor: vendor)
            completionHandler(.cancel)
            return
        }
        guard response is HTTPURLResponse else {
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
