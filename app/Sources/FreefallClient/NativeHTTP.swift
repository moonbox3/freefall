import Foundation
import FreefallCore

/// Each wire format owns a fixed origin and its own credential header.
enum NativeHTTP: String, CaseIterable {
    case ollama, openai, anthropic, gemini, openrouter

    func request(model: String, key: String?, instructions: String, context: String, jpeg: Data) throws -> URLRequest {
        let endpoint: String
        let payload: JSONValue
        let image = jpeg.base64EncodedString()
        let dataURL = JSONValue.string("data:image/jpeg;base64," + image)
        switch self {
        case .ollama:
            endpoint = "http://127.0.0.1:11434/api/chat"
            payload = ["model": .string(model), "stream": false, "messages": [
                ["role": "system", "content": .string(instructions)],
                ["role": "user", "content": .string(context), "images": [.string(image)]]
            ]]
        case .openai:
            endpoint = "https://api.openai.com/v1/responses"
            payload = ["model": .string(model), "store": false, "instructions": .string(instructions),
                       "max_output_tokens": 2048, "input": [["role": "user", "content": [
                        ["type": "input_text", "text": .string(context)], ["type": "input_image", "image_url": dataURL]
                       ]]]]
        case .anthropic:
            endpoint = "https://api.anthropic.com/v1/messages"
            payload = ["model": .string(model), "system": .string(instructions), "max_tokens": 1024,
                       "messages": [["role": "user", "content": [
                        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(image)]],
                        ["type": "text", "text": .string(context)]
                       ]]]]
        case .gemini:
            guard model.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else {
                throw URLError(.badURL)
            }
            endpoint = "https://generativelanguage.googleapis.com/v1beta/models/" + model + ":generateContent"
            payload = ["systemInstruction": ["parts": [["text": .string(instructions)]]],
                       "generationConfig": ["maxOutputTokens": 2048],
                       "contents": [["role": "user", "parts": [
                        ["inlineData": ["mimeType": "image/jpeg", "data": .string(image)]], ["text": .string(context)]
                       ]]]]
        case .openrouter:
            endpoint = "https://openrouter.ai/api/v1/chat/completions"
            payload = ["model": .string(model), "max_tokens": 2048, "messages": [
                ["role": "system", "content": .string(instructions)],
                ["role": "user", "content": [["type": "text", "text": .string(context)],
                                              ["type": "image_url", "image_url": ["url": dataURL]]]]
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
