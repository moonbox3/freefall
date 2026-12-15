import Foundation
import Testing
import FreefallCore
@testable import FreefallClient

private actor FixtureSpeechDecoder: SpeechDecoder {
    var calls = 0
    func decode(_ samples: [Float]) async throws -> String {
        try Task.checkCancellation()
        calls += 1
        return samples.first == 1 ? "open Safari" : "open Notes"
    }
}

@MainActor @Test func speechCandidateIsNotAnInstruction() async throws {
    let decoder = FixtureSpeechDecoder()
    let voice = LocalSpeech(decoder: decoder)
    voice.listen(true)
    var partial = [String](), final = [String]()
    voice.prepareIntent = { partial.append($0) }
    voice.transcript = { final.append($0) }
    voice.consume(.speechStarted)
    voice.consume(.endpointCandidate([1]))
    for _ in 0..<100 where partial.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(partial == ["open Safari"] && final.isEmpty)
    voice.consume(.utteranceCompleted(samples: [1], voiceEndMs: 0))
    for _ in 0..<100 where final.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(final == ["open Safari"])
    #expect(await decoder.calls == 1)
    voice.consume(.speechStarted)
    voice.consume(.endpointCandidate([1]))
    voice.consume(.endpointCandidateRevoked)
    voice.consume(.utteranceCompleted(samples: [2], voiceEndMs: 0))
    for _ in 0..<100 where final.count < 2 { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(final == ["open Safari", "open Notes"])
    voice.consume(.utteranceCompleted(samples: [1], voiceEndMs: 0))
    voice.clearAudio()
    try await Task.sleep(nanoseconds: 10_000_000)
    #expect(final.count == 2)
}

@Test func pcmChunkBoundariesPreserveDuration() {
    var f = SpeechFrames()
    #expect(f.convert(Data(count: 224)).isEmpty)
    let frames = f.convert(Data(count: 48000 - 224))
    #expect(frames.count == 100 && frames.allSatisfy { $0.count == 160 })
}

#if FREEFALL_RTC
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["FREEFALL_SYNTHETIC_PCM"] != nil))
func syntheticDesktopSpeech() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["FREEFALL_SYNTHETIC_PCM"])
    let samples = try Data(contentsOf: URL(fileURLWithPath: path))
    let voice = LocalSpeech(decoder: CohereDecoder(try #require(CohereDecoder.installed())))
    var received: String?
    var started = 0
    voice.listen(true)
    voice.transcript = { received = $0 }
    voice.speechBegan = { started += 1 }
    voice.append(samples + Data(count: 48000))
    for _ in 0..<500 where received == nil { try await Task.sleep(nanoseconds: 20_000_000) }
    print("Synthetic transcript", received ?? "none")
    #expect(started == 1)
    #expect(received?.lowercased().contains("search") == true)
}
#endif

@MainActor @Test func silentPushToTalkCannotGenerateAnInstruction() async {
    let decoder = FixtureSpeechDecoder()
    let speech = LocalSpeech(decoder: decoder)
    var error: String?
    speech.voiceError = { error = $0 }
    speech.append(Data(count: 48000))
    speech.commit()
    #expect(error == "No speech recorded")
    #expect(await decoder.calls == 0)
}
