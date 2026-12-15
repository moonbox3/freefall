import AppKit
import AVFoundation
import CoreImage
import Foundation

/// An app-only, local recorder. It consumes the exact post-mask media used by
/// the session. It has no access to screen or microphone capture APIs.
public final class TaskRecordings: @unchecked Sendable {
    struct Options: Equatable {
        var mic = false
        var split = 300
        var tail = 0
        var days = 7

        init?(_ arguments: [String]) {
            for arg in arguments {
                if arg == "mic" { mic = true; continue }
                let pair = arg.split(separator: "=", omittingEmptySubsequences: false)
                guard pair.count == 2, let value = Int(pair[1]) else { return nil }
                switch pair[0] {
                case "split" where (1...3600).contains(value): split = value
                case "tail" where (0...30).contains(value): tail = value
                case "days" where (1...365).contains(value): days = value
                default: return nil
                }
            }
        }
    }

    private let queue = DispatchQueue(label: "freefall.recording", qos: .utility)
    private let frames = DispatchSemaphore(value: 2)
    private let audio = DispatchSemaphore(value: 25)
    private let finishing = DispatchGroup()
    private let library: RecordingLibrary
    private lazy var ci = CIContext(options: [.cacheIntermediates: false])
    private var options: Options?
    private var task: String?
    private var part: RecordingPart?
    private var tail: DispatchWorkItem?
    private var notify: ((String) -> Void)?
    private var notice: ((String) -> Void)?
    private let clock: () -> Double

    public convenience init() { self.init(library: .standard) }

    init(library: RecordingLibrary, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.library = library
        self.clock = clock
        queue.async { _ = try? library.movies() }
    }

    /// Returns false for unrelated text. The app handles every /record command
    /// locally, including invalid arguments, before forwarding any task.
    public func command(_ text: String, connected: Bool, current: String?, scope: String,
                        indicator: @escaping (String) -> Void = { _ in }, report: @escaping (String) -> Void) -> Bool {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() }
        guard words.first == "/record" else { return false }
        let args = Array(words.dropFirst())
        queue.async { [self] in
            func reply(_ message: String) { DispatchQueue.main.async { report(message) } }
            do {
                switch args.first ?? "status" {
                case "next", "start":
                    guard connected else { reply("Connect before recording."); return }
                    guard options == nil else { reply("Use /record stop first."); return }
                    guard let requested = Options(Array(args.dropFirst())) else {
                        reply("Use /record next [mic] [days=7] [split=300] [tail=0]")
                        return
                    }
                    guard current == nil || args.first == "start" else { reply("Use /record start for this task."); return }
                    try library.prepare()
                    _ = try library.movies()
                    options = requested
                    notify = report
                    notice = indicator
                    if let current { begin(current) }
                    else { DispatchQueue.main.async { indicator(requested.mic ? "Armed + mic · " : "Armed · ") } }
                    reply("\(current == nil ? "Next task" : "Recording") · \(scope)\(requested.mic ? " + mic" : "") · \(requested.days)d")
                case "stop":
                    let armed = options != nil
                    end()
                    reply(armed ? "Recording stopped." : "Recording is off.")
                case "folder":
                    try library.prepare()
                    _ = try library.movies()
                    DispatchQueue.main.async { [library] in NSWorkspace.shared.open(library.directory) }
                case "play" where args.count <= 2:
                    let movie = try library.select(args.count == 1 ? "latest" : args[1])
                    DispatchQueue.main.async {
                        guard let player = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.QuickTimePlayerX") else {
                            NSWorkspace.shared.activateFileViewerSelecting([movie.url])
                            return
                        }
                        NSWorkspace.shared.open([movie.url], withApplicationAt: player, configuration: .init()) { _, error in
                            if error != nil { reply("Could not play this movie.") }
                        }
                    }
                case "delete" where args.count == 2 && args[1] != "latest":
                    try library.delete(args[1])
                    reply("Deleted that recording segment.")
                case "status":
                    let movies = try library.movies()
                    let state = task != nil ? "Recording" : (options == nil ? "Off" : "Armed")
                    let latest = movies.first.map { " · latest " + $0.name.prefix(8) } ?? ""
                    reply("\(state) · \(movies.count) clips\(latest)")
                default:
                    reply("Use /record next, stop, status, folder, play or delete ID.")
                }
            } catch RecordingLibrary.Failure.missingMovie { reply("No unique matching movie.") }
            catch { reply("Cannot access local recordings.") }
        }
        return true
    }

    private func begin(_ id: String) {
        task = id
        let text = options?.mic == true ? "Recording + mic · " : "Recording · "
        DispatchQueue.main.async { [notice] in notice?(text) }
    }

    public func update(task id: String, state: String) {
        queue.async { [self] in
            guard let options else { return }
            if state == "active" {
                if task == nil { begin(id) }
                else if task != id { end() }  // never carry consent to a new task
                return
            }
            guard task == id else { return }
            if state != "done" || options.tail == 0 { end(); return }
            guard tail == nil else { return }
            let item = DispatchWorkItem { [weak self] in self?.end() }
            tail = item
            queue.asyncAfter(deadline: .now() + .seconds(options.tail), execute: item)
        }
    }

    public func append(_ frame: CapturedFrame) {
        guard frames.wait(timeout: .now()) == .success else { return }
        let now = clock()
        queue.async { [self] in
            defer { frames.signal() }
            guard let options, task != nil else { return }
            do {
                if let part, now - part.start >= Double(options.split) ||
                    part.mapping != (frame.width, frame.height, frame.display.id) {
                    finalize(at: now)
                }
                if part == nil {
                    part = try RecordingPart(frame, start: now, microphone: options.mic,
                                             expires: Date().addingTimeInterval(Double(options.days) * 86400),
                                             library: library, context: ci)
                }
                try part?.append(frame, at: now)
            } catch { abort() }
        }
    }

    public func appendMicrophone(_ pcm: Data) {
        guard audio.wait(timeout: .now()) == .success else { return }
        let now = clock()
        queue.async { [self] in
            defer { audio.signal() }
            guard options?.mic == true else { return }
            do { try part?.microphone(pcm, at: now) } catch { abort() }
        }
    }

    private func finalize(at time: Double) {
        guard let part else { return }
        self.part = nil
        finishing.enter()
        part.finish(at: time) { [finishing, notify] ok in
            defer { finishing.leave() }
            if !ok { DispatchQueue.main.async { notify?("Recording could not be saved.") } }
        }
    }

    private func abort() {
        part?.abort()
        part = nil
        let report = notify
        end()
        DispatchQueue.main.async { report?("Recording failed. Check storage.") }
    }

    private func end() {
        tail?.cancel()
        tail = nil
        finalize(at: clock())
        options = nil
        task = nil
        notify = nil
        DispatchQueue.main.async { [notice] in notice?("") }
        notice = nil
    }

    public func stop() { queue.async { [self] in end() } }

    public func shutdown() {
        let drained = DispatchSemaphore(value: 0)
        let until = DispatchTime.now() + .seconds(2)
        queue.async { [self] in end(); drained.signal() }
        if drained.wait(timeout: until) == .success { _ = finishing.wait(timeout: until) }
    }
}
