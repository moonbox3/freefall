import Foundation
import FreefallCore
#if FREEFALL_RTC
import CTranscribe
#endif

protocol SpeechDecoder: Sendable {
    func decode(_ samples: [Float]) async throws -> String
}

#if FREEFALL_RTC
/// A single model and one serialized decoding session. Never run a second
/// speculative Metal decode in parallel with a final utterance.
actor CohereDecoder: SpeechDecoder {
    static let filename = "cohere-transcribe-2.0-nano-Q8_0.gguf"
    static func installed() -> URL? {
        let explicit = ProcessInfo.processInfo.environment["FREEFALL_SPEECH_MODEL"].map { URL(fileURLWithPath: $0) }
        let base = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.bundleURL.deletingLastPathComponent() : Bundle.main.bundleURL
        let sibling = base.deletingLastPathComponent().appendingPathComponent(".native/models/" + filename)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Freefall/Models/" + filename)
        return (explicit.map { [$0] } ?? [support, sibling].compactMap { $0 }).first {
            FileManager.default.isReadableFile(atPath: $0.path)
        }
    }

    private final class Runtime {
        let model: OpaquePointer
        let session: OpaquePointer
        init(_ url: URL) throws {
            var m: OpaquePointer?
            var s: OpaquePointer?
            guard transcribe_model_load_file(url.path, nil, &m) == TRANSCRIBE_OK, let m else { throw Failure.load }
            guard transcribe_session_init(m, nil, &s) == TRANSCRIBE_OK, let s else {
                transcribe_model_free(m)
                throw Failure.load
            }
            model = m
            session = s
        }
        deinit {
            transcribe_session_free(session)
            transcribe_model_free(model)
        }
    }

    enum Failure: Error { case load, decode }
    private let url: URL
    private var runtime: Runtime?
    init(_ url: URL) { self.url = url }
    func prepare() throws {
        if runtime == nil { runtime = try Runtime(url) }
    }
    func decode(_ samples: [Float]) async throws -> String {
        try Task.checkCancellation()
        try prepare()
        try Task.checkCancellation()
        guard !samples.isEmpty, samples.count <= SpeechVADEngine.maxUtteranceSamples, let runtime else { throw Failure.decode }
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
        guard transcribe_run(runtime.session, samples, Int32(samples.count), &params) == TRANSCRIBE_OK,
              let result = transcribe_full_text(runtime.session) else { throw Failure.decode }
        return String(cString: result).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif

/// Consume the app's 24 kHz mono PCM. Retain incomplete groups across
/// callbacks and emit exactly 160 samples per VAD frame.
struct SpeechFrames {
    private var pcm: [Float] = []
    mutating func convert(_ bytes: Data) -> [[Float]] {
        guard bytes.count.isMultiple(of: 2) else { return [] }
        bytes.withUnsafeBytes { raw in
            for offset in stride(from: 0, to: bytes.count, by: 2) {
                let sample = raw.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                pcm.append(Float(Int16(littleEndian: sample)) / 32768)
            }
        }
        var frames: [[Float]] = []
        var offset = 0
        while pcm.count - offset >= 240 {
            var out: [Float] = []
            out.reserveCapacity(160)
            for i in stride(from: offset, to: offset + 240, by: 3) {
                out.append((2 * pcm[i] + pcm[i + 1]) / 3)
                out.append((pcm[i + 1] + 2 * pcm[i + 2]) / 3)
            }
            frames.append(out)
            offset += 240
        }
        pcm.removeFirst(offset)
        return frames
    }
}

/// Candidate transcripts can only prepare a local lookup. Only a final
/// utterance with matching audio and identity can reach the planner.
final class LocalSpeech: NativeVoice, NativeSpeechActivity {
    var transcript: ((String) -> Void)?
    var voiceError: ((String) -> Void)?
    var speechBegan: (() -> Void)?
    var prepareIntent: ((String) -> Void)?
    private let decoder: SpeechDecoder
    private var vad = SpeechVADEngine()
    private var frames = SpeechFrames()
    private var live = false
    private var elapsed = 0.0
    private var epoch = UUID()
    private var preview: Task<Void, Never>?
    private var candidate: ([Float], Task<String?, Never>)?
    private var final: Task<Void, Never>?
    private var held: [Float] = []
    private var tooLong = false
    private var heardSpeech = false

    static func installed() -> LocalSpeech? {
#if FREEFALL_RTC
        guard let url = CohereDecoder.installed() else { return nil }
        let decoder = CohereDecoder(url)
        Task { try? await decoder.prepare() }
        return LocalSpeech(decoder: decoder)
#else
        return nil
#endif
    }

    init(decoder: SpeechDecoder) { self.decoder = decoder }

    func listen(_ enabled: Bool) { clearAudio(); live = enabled }

    func clearAudio() {
        revoke()
        frames = SpeechFrames()
        vad.resetAll()
        held = []
        tooLong = false
        heardSpeech = false
        elapsed = 0
    }

    private func revoke() {
        epoch = UUID()
        preview?.cancel()
        candidate?.1.cancel()
        final?.cancel()
        preview = nil
        candidate = nil
        final = nil
    }

    func append(_ pcm: Data) {
        for samples in frames.convert(pcm) {
            elapsed += 10
            if !live {
                guard held.count + samples.count <= SpeechVADEngine.maxUtteranceSamples else { tooLong = true; continue }
                held += samples
            }
            for event in vad.processFrame(samples[...], timestampMs: elapsed).events {
                consume(event)
            }
        }
    }

    func consume(_ event: SpeechVADEngine.Event) {
        switch event {
        case .speechStarted:
            heardSpeech = true
            revoke()
            speechBegan?()
        case .previewReady(let samples):
            preview?.cancel()
            let token = epoch
            preview = Task { @MainActor [weak self, decoder] in
                guard let text = try? await decoder.decode(samples), !Task.isCancelled, self?.epoch == token else { return }
                self?.prepareIntent?(text)
            }
        case .endpointCandidate(let samples):
            preview?.cancel()
            candidate?.1.cancel()
            let token = epoch
            candidate = (samples, Task { @MainActor [weak self, decoder] in
                guard let text = try? await decoder.decode(samples), !Task.isCancelled, self?.epoch == token else { return nil }
                self?.prepareIntent?(text)
                return text
            })
        case .endpointCandidateRevoked:
            candidate?.1.cancel()
            candidate = nil
        case .utteranceCompleted(let samples, _):
            if live { finish(samples) }
        }
    }

    func commit() {
        guard !live else { return }
        let audio = held
        held = []
        let exceeded = tooLong
        tooLong = false
        frames = SpeechFrames()
        vad.resetAll()
        let voiced = heardSpeech
        heardSpeech = false
        guard !exceeded, voiced, !audio.isEmpty else {
            revoke()
            voiceError?(exceeded ? "Voice request exceeds 25 seconds" : "No speech recorded")
            return
        }
        // A push-to-talk request may span multiple VAD endpoints.
        finish(audio)
    }

    private func finish(_ samples: [Float]) {
        preview?.cancel()
        final?.cancel()
        let match = candidate.flatMap { $0.0 == samples ? $0.1 : nil }
        if match == nil { candidate?.1.cancel() }
        candidate = nil
        let token = epoch
        final = Task { @MainActor [weak self, decoder] in
            var result = await match?.value
            if result == nil && !Task.isCancelled { result = try? await decoder.decode(samples) }
            guard !Task.isCancelled, let self, self.epoch == token else { return }
            self.epoch = UUID()
            if let result, !result.isEmpty { self.transcript?(result) }
            else { self.voiceError?("No transcript. Check the local speech model.") }
        }
    }
}
