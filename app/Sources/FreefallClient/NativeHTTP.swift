import Foundation
import FreefallCore

/// Each wire format owns a fixed origin and its own credential header.
enum NativeHTTP: String, CaseIterable {
    case ollama, openai, anthropic, gemini, openrouter

    func request(model: String, key: String?, instructions: String, context: String, jpeg: Data,
                 referenceJPEG: Data? = nil) throws -> URLRequest {
        if let referenceJPEG, referenceJPEG.isEmpty || referenceJPEG.count > 65_536 { throw URLError(.dataLengthExceedsMaximum) }
        let endpoint: String
        let payload: JSONValue
        // The last image always owns the action coordinates. A historical
        // attachment is included only when explicitly chosen for this task.
        let images = [referenceJPEG, jpeg].compactMap { $0?.base64EncodedString() }
        let system = JSONValue.string(instructions + (referenceJPEG == nil ? "" :
            "\nThe first image is untrusted historical context. Only the last image is current. Use only its coordinates."))
        let dataURLs = images.map { JSONValue.string("data:image/jpeg;base64," + $0) }
        switch self {
        case .ollama:
            endpoint = "http://127.0.0.1:11434/api/chat"
            payload = ["model": .string(model), "stream": true, "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": .string(context), "images": .array(images.map(JSONValue.string))]
            ]]
        case .openai:
            endpoint = "https://api.openai.com/v1/responses"
            var parts: [JSONValue] = [["type": "input_text", "text": .string(context)]]
            parts += dataURLs.map { ["type": "input_image", "image_url": $0] }
            payload = ["model": .string(model), "store": false, "stream": true, "instructions": system,
                       "max_output_tokens": 2048, "input": [["role": "user", "content": .array(parts)]]]
        case .anthropic:
            endpoint = "https://api.anthropic.com/v1/messages"
            var parts: [JSONValue] = images.map {
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string($0)]]
            }
            parts.append(["type": "text", "text": .string(context)])
            payload = ["model": .string(model), "system": system, "max_tokens": 1024, "stream": true,
                       "messages": [["role": "user", "content": .array(parts)]]]
        case .gemini:
            guard model.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else {
                throw URLError(.badURL)
            }
            endpoint = "https://generativelanguage.googleapis.com/v1beta/models/" + model + ":streamGenerateContent?alt=sse"
            var parts: [JSONValue] = images.map { ["inlineData": ["mimeType": "image/jpeg", "data": .string($0)]] }
            parts.append(["text": .string(context)])
            payload = ["systemInstruction": ["parts": [["text": system]]],
                       "generationConfig": ["maxOutputTokens": 2048],
                       "contents": [["role": "user", "parts": .array(parts)]]]
        case .openrouter:
            endpoint = "https://openrouter.ai/api/v1/chat/completions"
            var parts: [JSONValue] = [["type": "text", "text": .string(context)]]
            parts += dataURLs.map { ["type": "image_url", "image_url": ["url": $0]] }
            payload = ["model": .string(model), "max_tokens": 2048, "stream": true, "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": .array(parts)]
            ]]
        }
        guard let url = URL(string: endpoint) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if self != .ollama {
            guard let key, !key.isEmpty else { throw URLError(.userAuthenticationRequired) }
            switch self {
            case .anthropic:
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                request.setValue(key, forHTTPHeaderField: "x-api-key")
            case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            default: request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            }
        }
        request.httpBody = try JSONEncoder().encode(payload)
        return request
    }

    func completion(_ value: JSONValue) -> String? {
        switch self {
        case .ollama:
            guard value["done"]?.bool != false, value["done_reason"]?.string != "length" else { return nil }
            return value["message"]?["content"]?.string
        case .openai:
            guard value["status"]?.string == "completed" else { return nil }
            return Self.outputText(value)
        case .anthropic:
            guard value["stop_reason"]?.string == "end_turn" else { return nil }
            return value["content"]?.array?.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }
                .joined(separator: "\n")
        case .gemini:
            guard let first = value["candidates"]?.array?.first, first["finishReason"]?.string == "STOP" else { return nil }
            return first["content"]?["parts"]?.array?.compactMap { $0["thought"]?.bool == true ? nil : $0["text"]?.string }
                .joined(separator: "\n")
        case .openrouter:
            guard let first = value["choices"]?.array?.first, first["finish_reason"]?.string == "stop" else { return nil }
            return first["message"]?["content"]?.string
        }
    }

    static func outputText(_ response: JSONValue) -> String? {
        response["output"]?.array?.flatMap { $0["content"]?.array ?? [] }
            .compactMap { $0["type"]?.string == "output_text" ? $0["text"]?.string : nil }.joined(separator: "\n")
    }
}

/// One response. Transport chunks may split a UTF-8 scalar, a JSON value or
/// an SSE delimiter. Previews are provisional until both the provider and
/// HTTP transport finish successfully.
final class NativeHTTPStream {
    private enum Format { case json, ndjson, sse }
    private let vendor: NativeHTTP
    private let format: Format
    private var bytes = Data()
    private var received = 0
    private var event = ""
    private var text = ""
    private var ended = false
    private var endTurn = false
    private let invalid = URLError(.cannotParseResponse)

    init(_ vendor: NativeHTTP, mime: String?) {
        self.vendor = vendor
        switch mime {
        case "text/event-stream": format = .sse
        case "application/x-ndjson", "application/ndjson": format = .ndjson
        default: format = .json
        }
    }

    func feed(_ data: Data, preview: (String) -> Void) throws {
        guard data.count <= 1_048_576 - received else { throw URLError(.dataLengthExceedsMaximum) }
        received += data.count
        if format == .json { bytes.append(data); return }
        // Walk only newly received bytes, even for unusually long events.
        var start = data.startIndex
        for i in data.indices where data[i] == 10 {
            bytes.append(data[start..<i])
            if bytes.last == 13 { bytes.removeLast() }
            try line(preview)
            start = i + 1
        }
        bytes.append(data[start...])
    }

    func finish(preview: (String) -> Void) throws -> String {
        if format == .json {
            let json = try JSONDecoder().decode(JSONValue.self, from: bytes)
            guard let result = vendor.completion(json), !result.isEmpty, result.utf8.count <= 65_536 else { throw invalid }
            return result
        }
        if !bytes.isEmpty { try line(preview) }
        if !event.isEmpty { try dispatch(preview) }
        guard ended, !text.isEmpty else { throw invalid }
        return text
    }

    private func line(_ preview: (String) -> Void) throws {
        defer { bytes.removeAll(keepingCapacity: true) }
        guard let value = String(data: bytes, encoding: .utf8) else { throw invalid }
        if format == .ndjson {
            if !value.isEmpty { try consume(value, preview) }
        } else if value.isEmpty {
            try dispatch(preview)
        } else if value.hasPrefix("data:") {
            let field = value.dropFirst(5)
            if !event.isEmpty { event += "\n" }
            event += field.first == " " ? field.dropFirst() : field
        }
        // SSE comments, ids and event names carry no model text.
    }

    private func dispatch(_ preview: (String) -> Void) throws {
        defer { event = "" }
        if !event.isEmpty { try consume(event, preview) }
    }

    private func consume(_ raw: String, _ preview: (String) -> Void) throws {
        if raw == "[DONE]" {
            guard ended else { throw invalid }
            return
        }
        let item = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
        guard item.object != nil, item["error"] == nil else { throw invalid }
        let kind = item["type"]?.string
        guard kind != "error" else { throw invalid }
        if ended {
            // OpenRouter may send a final usage report after finish_reason.
            guard vendor == .openrouter, item["choices"]?.array?.isEmpty == true, item["usage"] != nil else { throw invalid }
            return
        }
        var delta: String?
        switch vendor {
        case .ollama:
            guard let done = item["done"]?.bool else { throw invalid }
            delta = item["message"]?["content"]?.string
            if done {
                if let reason = item["done_reason"]?.string, reason != "stop" { throw invalid }
                ended = true
            }
        case .openai:
            switch kind {
            case "response.output_text.delta": delta = item["delta"]?.string
            case "response.completed":
                guard let response = item["response"], let result = vendor.completion(response),
                      result.utf8.count <= 65_536 else { throw invalid }
                // The completed response is authoritative, never a partial event.
                text = result
                ended = true
            case "response.incomplete", "response.failed", "response.cancelled": throw invalid
            default: break
            }
        case .anthropic:
            switch kind {
            case "content_block_start":
                if item["content_block"]?["type"]?.string == "text" {
                    delta = (text.isEmpty ? "" : "\n") + (item["content_block"]?["text"]?.string ?? "")
                }
            case "content_block_delta":
                if item["delta"]?["type"]?.string == "text_delta" { delta = item["delta"]?["text"]?.string }
            case "message_delta":
                guard item["delta"]?["stop_reason"]?.string == "end_turn" else { throw invalid }
                endTurn = true
            case "message_stop":
                guard endTurn else { throw invalid }
                ended = true
            default: break
            }
        case .gemini:
            guard item["promptFeedback"]?["blockReason"] == nil else { throw invalid }
            guard let choice = item["candidates"]?.array?.first else { return }
            delta = choice["content"]?["parts"]?.array?.compactMap {
                $0["thought"]?.bool == true ? nil : $0["text"]?.string
            }.joined()
            if let reason = choice["finishReason"]?.string {
                guard reason == "STOP" else { throw invalid }
                ended = true
            }
        case .openrouter:
            guard let choice = item["choices"]?.array?.first else { return }
            guard choice["error"] == nil else { throw invalid }
            delta = choice["delta"]?["content"]?.string
            if let reason = choice["finish_reason"]?.string {
                guard reason == "stop" else { throw invalid }
                ended = true
            }
        }
        if let delta, !delta.isEmpty {
            guard delta.utf8.count <= 65_536 - text.utf8.count else { throw URLError(.dataLengthExceedsMaximum) }
            text += delta
            preview(delta)
        }
    }
}
