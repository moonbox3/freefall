import AVFoundation
import Foundation
import CoreImage
import Testing
import FreefallCore
@testable import FreefallClient

@Suite struct RecordingTests {
    private func temporaryLibrary() -> RecordingLibrary {
        RecordingLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    private func image(_ seq: UInt32 = 1, video: Bool = false) throws -> CapturedFrame {
        let source = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let masked = ScreenCapturer.masked(source, rects: [[16,16,32,32]], height: 64)
        let ci = CIContext()
        let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 64, heightPt: 64, scale: 1)
        var frame = CapturedFrame(jpeg: Data(), seq: seq, ts: Double(seq), width: 64, height: 64, display: display)
        if video {
            let buffer = try #require(ScreenCapturer.renderVideo(masked, width: 64, height: 64, context: ci))
            frame.videoBuffer = .init(pixels: buffer)
        } else {
            frame.jpeg = try #require(ScreenCapturer.jpeg(masked, quality: 0.9, context: ci))
        }
        return frame
    }

    @Test func explicitScopeAndRotation() {
        #expect(TaskRecordings.Options([])?.mic == false)
        #expect(TaskRecordings.Options(["mic", "split=30", "days=2"])?.mic == true)
        #expect(TaskRecordings.Options(["split=0"]) == nil)
        #expect(TaskRecordings.Options(["tail=-3"]) == nil)
        #expect(TaskRecordings.Options(["days=0"]) == nil)
        #expect(TaskRecordings.Options(["../../tmp"]) == nil)
    }

    @Test func retentionAndDeletionOnlyAffectMarkedRegularFiles() throws {
        let library = temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: library.directory) }
        try library.prepare()
        let stray = library.directory.appendingPathComponent(UUID().uuidString + ".mov")
        try Data("unrelated".utf8).write(to: stray)
        let stale = library.provisional()
        try Data("expired".utf8).write(to: stale)
        try library.mark(stale, expires: Date().addingTimeInterval(-2))
        let keep = library.provisional()
        try Data("saved".utf8).write(to: keep)
        try library.mark(keep, expires: Date().addingTimeInterval(100))
        try library.commit(keep)
        let link = library.directory.appendingPathComponent(UUID().uuidString + ".mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: stray)
        let movies = try library.movies()
        #expect(movies.count == 1)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(throws: Error.self) { try library.delete("../../tmp") }
        let id = try #require(movies.first?.name)
        try library.delete(String(id.prefix(8)))
        #expect(try library.movies().isEmpty)
        #expect(try String(contentsOf: link, encoding: .utf8) == "unrelated")
    }

    @Test func recordingIsOffUntilRequestedAndDisarmsAfterOneTask() async throws {
        let library = temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: library.directory) }
        let recorder = TaskRecordings(library: library)
        let f = try image()
        recorder.update(task: "a", state: "active")
        recorder.append(f)
        recorder.shutdown()
        #expect(!FileManager.default.fileExists(atPath: library.directory.path))
        #expect(!recorder.command("regular request", connected: true, current: nil, scope: "private app") { _ in })
        #expect(recorder.command("/record next", connected: true, current: nil, scope: "private app") { _ in })
        recorder.update(task: "b", state: "active")
        recorder.append(f)
        recorder.appendMicrophone(Data(repeating: 0, count: 1920))
        recorder.update(task: "b", state: "done")
        recorder.update(task: "c", state: "active")
        recorder.append(f)
        recorder.shutdown()
        let files = try library.movies()
        try #require(files.count == 1)
        let movie = AVURLAsset(url: files[0].url)
        #expect(try await movie.loadTracks(withMediaType: .video).count == 1)
        #expect(try await movie.loadTracks(withMediaType: .audio).isEmpty)
        let snapshot = try await AVAssetImageGenerator(asset: movie).image(at: .zero).image
        #expect(snapshot.width == 64 && snapshot.height == 64)
        var bitmap = [UInt8](repeating: 0, count: 64 * 64 * 4)
        let context = try #require(CGContext(data: &bitmap, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(snapshot, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        #expect(bitmap[0] < 25)
        #expect(bitmap[(32 * 64 + 32) * 4] > 225)
    }

    @Test func newTaskEndsTheTailBeforeItsFrames() async throws {
        let library = temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: library.directory) }
        let recorder = TaskRecordings(library: library)
        let f = try image()
        #expect(recorder.command("/record next tail=30", connected: true, current: nil, scope: "private app") { _ in })
        recorder.update(task: "a", state: "active")
        recorder.append(f)
        recorder.update(task: "a", state: "done")
        recorder.update(task: "b", state: "active")
        var next = f
        next.display.id = 2
        recorder.append(next)
        recorder.shutdown()
        #expect(try library.movies().count == 1)
    }

    @Test func nativePixelsAndExistingPCMBecomePlayableRotatedSegments() async throws {
        let library = temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: library.directory) }
        var time = 0.0
        let recorder = TaskRecordings(library: library, clock: { time })
        let a = try image(video: true), b = try image(2, video: true)
        #expect(recorder.command("/record next mic split=2", connected: true, current: nil, scope: "private app") { _ in })
        recorder.update(task: "a", state: "active")
        recorder.append(a)
        time = 0.04
        recorder.appendMicrophone(Data(repeating: 0, count: 1920))
        time = 2.08
        recorder.append(b)
        time = 2.12
        recorder.appendMicrophone(Data(repeating: 0, count: 1920))
        recorder.shutdown()
        let movies = try library.movies()
        try #require(movies.count == 2)
        for file in movies {
            let asset = AVURLAsset(url: file.url)
            #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
            #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        }
    }
}
