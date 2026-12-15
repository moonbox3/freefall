import AVFoundation
import CoreImage
import Foundation

/// One independently playable segment. Invoked only by the recording queue.
final class RecordingPart {
    let url: URL
    let start: Double
    let mapping: (Int, Int, UInt32)
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let pixels: AVAssetWriterInputPixelBufferAdaptor
    private let audio: AVAssetWriterInput?
    private let format: CMAudioFormatDescription?
    private var lastAudioEnd: Int64 = 0
    private var lastTime: Int64 = -1
    private let ci: CIContext
    private let library: RecordingLibrary

    init(_ frame: CapturedFrame, start: Double, microphone: Bool, expires: Date,
         library: RecordingLibrary, context: CIContext) throws {
        self.library = library
        self.start = start
        mapping = (frame.width, frame.height, frame.display.id)
        ci = context
        url = library.provisional()
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Even dimensions for H.264. Drawing into a new buffer also releases
        // ScreenCaptureKit's source buffer as soon as the frame is appended.
        let width = (frame.width + 1) & ~1, height = (frame.height + 1) & ~1
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalDurationKey: 2]
        ])
        video.expectsMediaDataInRealTime = true
        pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(video) else { throw RecordingLibrary.Failure.unavailable }
        writer.add(video)
        if microphone {
            guard let description = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000,
                                                  channels: 1, interleaved: true)?.formatDescription else {
                throw RecordingLibrary.Failure.unavailable
            }
            format = description
            let track = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: description)
            track.expectsMediaDataInRealTime = true
            guard writer.canAdd(track) else { throw RecordingLibrary.Failure.unavailable }
            writer.add(track)
            audio = track
        } else { audio = nil; format = nil }
        guard writer.startWriting() else { throw RecordingLibrary.Failure.unavailable }
        do { try library.mark(url, expires: expires) }
        catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        writer.startSession(atSourceTime: .zero)
    }

    func append(_ frame: CapturedFrame, at time: Double) throws {
        guard writer.status == .writing else { throw RecordingLibrary.Failure.unavailable }
        guard video.isReadyForMoreMediaData else { return }
        let source = frame.videoBuffer.map { CIImage(cvPixelBuffer: $0.pixels) } ?? CIImage(data: frame.jpeg)
        guard let source, let pool = pixels.pixelBufferPool else { throw RecordingLibrary.Failure.invalidFrame }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pb else { return }
        let area = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        let canvas = CIImage(color: .black).cropped(to: area)
        ci.render(source.composited(over: canvas).cropped(to: area), to: pb)
        let ticks = max(lastTime + 1, Int64((time - start) * 600))
        guard pixels.append(pb, withPresentationTime: CMTime(value: ticks, timescale: 600)) else {
            throw RecordingLibrary.Failure.unavailable
        }
        lastTime = ticks
    }

    /// The app microphone already supplies interleaved mono PCM16 at 24 kHz.
    func microphone(_ bytes: Data, at time: Double) throws {
        guard let audio, let format, audio.isReadyForMoreMediaData, !bytes.isEmpty, bytes.count.isMultiple(of: 2) else { return }
        let samples = bytes.count / 2
        let beginning = max(lastAudioEnd, Int64((time - start) * 24_000) - Int64(samples))
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24_000),
            presentationTimeStamp: CMTime(value: beginning, timescale: 24_000), decodeTimeStamp: .invalid)
        var raw: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: 0,
            blockBufferOut: &raw) == noErr, let raw else { throw RecordingLibrary.Failure.unavailable }
        let copied = bytes.withUnsafeBytes { data in
            CMBlockBufferReplaceDataBytes(with: data.baseAddress!, blockBuffer: raw, offsetIntoDestination: 0,
                                          dataLength: bytes.count)
        }
        var buffer: CMSampleBuffer?
        var size = 2
        guard copied == noErr, CMSampleBufferCreateReady(allocator: nil, dataBuffer: raw, formatDescription: format,
            sampleCount: samples, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &buffer) == noErr, let buffer, audio.append(buffer) else {
            throw RecordingLibrary.Failure.unavailable
        }
        lastAudioEnd = beginning + Int64(samples)
    }

    func abort() {
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: url)
    }

    func finish(at time: Double, completion: @escaping (Bool) -> Void) {
        guard lastTime >= 0, writer.status == .writing else { abort(); completion(false); return }
        let duration = max(Double(lastTime + 1) / 600, Double(lastAudioEnd) / 24_000, time - start, 0.1)
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 24_000))
        video.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { [self] in
            guard writer.status == .completed, (try? library.commit(url)) != nil else {
                try? FileManager.default.removeItem(at: url)
                completion(false)
                return
            }
            completion(true)
        }
    }
}
