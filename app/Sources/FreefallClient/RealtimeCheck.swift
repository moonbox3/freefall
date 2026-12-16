import AVFoundation
import CoreImage
import FreefallCore

/// Explicit, billable diagnostic. Fixed generated input only. Never starts
/// the normal app, desktop capture, microphone, action executor or history.
@MainActor public func checkOpenAIRealtime(appLookup: Bool = false) async throws -> Bool {
#if FREEFALL_RTC
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: file) }
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-v", "Samantha", "--file-format=WAVE", "--data-format=LEI16@24000", "--channels=1",
                     "-o", file.path, appLookup ? "I need Chrome in front of me. Would you bring it up?" : "Click the search button."]
    try say.run()
    say.waitUntilExit()
    guard say.terminationStatus == 0 else { return false }
    let recording = try AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: true)
    guard recording.length > 0, recording.length < 120000,
          let buffer = AVAudioPCMBuffer(pcmFormat: recording.processingFormat,
                                        frameCapacity: AVAudioFrameCount(recording.length)) else { return false }
    try recording.read(into: buffer)
    guard let samples = buffer.int16ChannelData else { return false }
    let pcm = Data(bytes: samples[0], count: Int(buffer.frameLength) * 2)
    let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 320, heightPt: 240, scale: 1)
    let background = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
    let target = CIImage(color: .blue).cropped(to: CGRect(x: 90, y: 90, width: 140, height: 60))
    guard let jpeg = ScreenCapturer.jpeg(target.composited(over: background), quality: 0.8, context: CIContext()) else { return false }
    let frame = CapturedFrame(jpeg: jpeg, seq: 1, ts: 0, width: 320, height: 240, display: display)
    let provider = RealtimeProvider(model: "gpt-realtime-2.1", key: { KeychainStore.read(account: "OPENAI_API_KEY") })
    defer { provider.close() }
    var ready = false, heard = false, planned = false, finished = false
    var failure: String?
    let planner = appLookup ? NativePlanner(provider: provider, mode: .background, confirmations: false) : nil
    defer { planner?.close() }
    if let planner {
        planner.observe(frame)
        planner.resolveApplication = { request, reply in
            print("Realtime requested a local application lookup")
            reply(request.resolve(target: nil, bound: nil))
        }
        planner.event = { event in
            switch event.type {
            case EventType.liveTranscript:
                heard = event.data["text"]?.string?.lowercased().contains("chrome") == true
            case EventType.commands:
                // Observe only. There is deliberately no input executor.
                planned = event.data["cmds"]?.array?.first?["line"]?.string == #"open "Google Chrome""#
                finished = true
            case EventType.error, EventType.say, EventType.confirmRequest: finished = true
            default: break
            }
        }
    } else {
        provider.voiceError = { failure = $0 }
        provider.transcript = { [weak provider] text in
            heard = text.lowercased().contains("search")
            provider?.submit(instructions: "The blue rectangle is the Search button. Return only click X Y in 320x240 pixels.",
                             context: text, frame: frame) { response in
                finished = true
                guard let response, let cmd = CommandParser.parse(response.trimmingCharacters(in: .whitespacesAndNewlines))?.command,
                      cmd.verb == "click", let point = cmd.point else { return }
                planned = (90..<230).contains(point.x) && (90..<150).contains(point.y)
            }
        }
    }
    provider.connect(ready: { ready = true }, failed: { failure = $0 })
    for _ in 0..<360 where !ready && failure == nil { try await Task.sleep(for: .milliseconds(100)) }
    guard ready, failure == nil else { print(failure ?? "Handshake timeout"); return false }
    print("OpenAI Realtime connected")
    if let planner { planner.receive(Envelope(type: EventType.liveStart, ts: 0)) }
    else { provider.listen(true) }
    let audio = Data(count: 14400) + pcm + Data(count: 48000 * 4)
    for offset in stride(from: 0, to: audio.count, by: 1920) {
        if finished || failure != nil { break }
        provider.append(audio.subdata(in: offset..<min(offset + 1920, audio.count)))
        try await Task.sleep(for: .milliseconds(40))
    }
    for _ in 0..<200 where !finished && failure == nil { try await Task.sleep(for: .milliseconds(100)) }
    if let failure { print(failure) }
    print("Speech recognized:", heard, "Target correctly planned:", planned)
    return failure == nil && heard && planned
#else
    print("Build with make native first.")
    return false
#endif
}
