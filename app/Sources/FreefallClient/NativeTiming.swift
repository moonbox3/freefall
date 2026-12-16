import Foundation
import FreefallCore

/// Local monotonic timings. Provider time includes network transit; no
/// inference-only or network-only duration can be inferred from the reply.
struct NativeTiming {
    private var submitted = ProcessInfo.processInfo.systemUptime
    private var speech: Double?
    private var first: Double?
    private var request = 0.0
    private var preview: Double?
    private var response = 0.0
    private var received = 0.0
    private(set) var observation: Double?
    private var awaitingPicture: String?
    private var latest: (String, [String: JSONValue])?

    mutating func begin(speech: Double?) {
        self = Self()
        self.speech = speech
        request = submitted
    }

    mutating func sent(_ frame: CapturedFrame) {
        request = ProcessInfo.processInfo.systemUptime
        preview = nil
        observation = nil
        if let ticks = frame.sampleTicks {
            var info = mach_timebase_info_data_t()
            mach_timebase_info(&info)
            let now = mach_absolute_time()
            if now >= ticks {
                observation = Double(now - ticks) * Double(info.numer) / Double(info.denom) / 1e6
            }
        }
    }

    mutating func shown() { if preview == nil { preview = ProcessInfo.processInfo.systemUptime } }
    mutating func ready() { response = ProcessInfo.processInfo.systemUptime }

    mutating func receipt(_ key: String, acting: Bool) -> JSONValue {
        received = ProcessInfo.processInfo.systemUptime
        var values: [String: JSONValue] = [
            "cmd_id": .string(key), "line": .number(1000 * (response - request)),
            "disp": .number(1000 * (received - response))
        ]
        if let observation { values["obs"] = .number(observation) }
        if let preview { values["preview_ms"] = .number(1000 * (preview - request)) }
        if acting {
            if first == nil { first = received }
            values["first_action_ms"] = .number(1000 * ((first ?? received) - submitted))
            if let speech { values["speech_to_action_ms"] = .number(1000 * ((first ?? received) - speech)) }
            awaitingPicture = key
        }
        latest = (key, values)
        return .object(values)
    }

    mutating func observed() -> JSONValue? {
        guard let (id, prior) = latest, awaitingPicture == id else { return nil }
        var values = prior
        awaitingPicture = nil
        values["app"] = .number(max(0, 1000 * (ProcessInfo.processInfo.systemUptime - received)))
        latest = (id, values)
        return .object(values)
    }

    func verified() -> JSONValue? {
        guard var values = latest?.1 else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        let arrival = values["app"]?.double ?? 0
        values["fb"] = .number(max(0, 1000 * (now - received) - arrival))
        values["verified_ms"] = .number(1000 * (now - submitted))
        return .object(values)
    }
}

enum VoiceDirective {
    case stop, steer(String), pause

    static func parse(_ text: String) -> Self {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let lower = words.lowercased()
        if ["stop", "stop now", "stop please", "cancel", "never mind", "pause", "freefall stop"].contains(lower) { return .stop }
        for prefix in ["actually", "instead", "correction", "freefall", "change that to", "no"] {
            if lower.hasPrefix(prefix), words.dropFirst(prefix.count).first.map({ $0.isWhitespace || ",:".contains($0) }) == true {
                let instruction = words.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                if !instruction.isEmpty { return .steer(instruction) }
            }
        }
        return .pause
    }
}
