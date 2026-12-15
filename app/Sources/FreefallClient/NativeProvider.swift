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

protocol NativeVoice: AnyObject {
    var transcript: ((String) -> Void)? { get set }
    var voiceError: ((String) -> Void)? { get set }
    func listen(_ enabled: Bool)
    func append(_ pcm: Data)
    func commit()
    func clearAudio()
}

final class HTTPProvider: NSObject, NativeProvider, URLSessionTaskDelegate, @unchecked Sendable {
    let model: String
    let vendor: NativeHTTP
    private let key: () -> String?
    var name: String { vendor.rawValue + ":" + model }
    private let configuration: URLSessionConfiguration
    private lazy var http = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    private var request: URLSessionDataTask?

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
        guard let req = try? vendor.request(model: model, key: vendor == .ollama ? nil : key(),
                                            instructions: instructions, context: context, jpeg: frame.jpeg) else {
            reply(nil)
            return
        }
        let vendor = self.vendor
        request = http.dataTask(with: req) { data, response, _ in
            var text: String?
            if (response as? HTTPURLResponse)?.statusCode == 200, let data, data.count <= 1024 * 1024,
               let output = try? JSONDecoder().decode(JSONValue.self, from: data) {
                text = vendor.completion(output)
            }
            let result = text
            DispatchQueue.main.async { reply(result) }
        }
        request?.resume()
    }

    func cancel() { request?.cancel(); request = nil }
    func close() { cancel(); http.invalidateAndCancel() }
}
