import AppKit
import CryptoKit
import FreefallCore
import ImageIO
import UniformTypeIdentifiers

/// This history extension is optional so existing records remain readable.
/// Every attempt keeps its own History row. Only the newest attempt owns
/// user attachments. Only a user command can create or select a reference.
struct TaskCheckpoint: Codable, Equatable {
    var version = 1
    var revision = 1
    var parent: String?
    var priorReceipts: [String] = []
    var notes: [String] = []
    var files: [String: String] = [:]
    var referenceJPEG: Data?
    var resolved: [String: Resolution] = [:]
    enum Resolution: String, Codable { case applied, skipped }

    static let contextLimit = 8192
    static let imageLimit = 65_536
    static let fileLimit = 4096

    enum Failure: String, Error {
        case unknown = "Resolve unfinished input first"
        case unsupported = "Unsupported checkpoint version"
        case wrongScope = "Select a task for these settings"
        case oversized = "Shorten notes or remove a file"
        case notText = "Choose a UTF-8 text file up to 4 KiB"
        case notImage = "Could not prepare a reference image"
        case noImage = "Select an image first"
        case noReceipt = "No unresolved action in this task"
        case invalid = "Choose an eligible task"
    }

    /// Never follow an alias to a device, directory, socket or pipe. Only
    /// a snapshot of the chosen text and its basename leave this function.
    static func textFile(_ url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.notText }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= fileLimit,
              let data = try file.read(upToCount: fileLimit + 1), data.count == info.st_size,
              !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw Failure.notText }
        return text
    }

    /// Re-encode pixels only, never EXIF, the original image path or a URL.
    static func reference(from data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.notImage }
        for edge in [640, 480, 320, 240] {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { throw Failure.notImage }
            let bytes = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw Failure.notImage
            }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
            if CGImageDestinationFinalize(dest), bytes.length <= imageLimit { return bytes as Data }
        }
        throw Failure.notImage
    }
}

extension TaskRecord {
    var shortID: String { SHA256.hash(data: Data(id.utf8)).prefix(5).map { String(format: "%02x", $0) }.joined() }

    mutating func changed() {
        if checkpoint == nil { checkpoint = TaskCheckpoint() }
        else { checkpoint?.revision += 1 }
    }

    var unresolved: Step? {
        steps.first { $0.status == .waiting && checkpoint?.resolved[$0.id] == nil }
    }

    mutating func resolve(_ resolution: TaskCheckpoint.Resolution) throws {
        guard state != "active", let step = unresolved else { throw TaskCheckpoint.Failure.noReceipt }
        changed()
        checkpoint?.resolved[step.id] = resolution
    }

    var journal: [String] {
        let recent = steps.suffix(32).map { step in
            let verb = CommandParser.parse(step.line)?.command?.verb ?? "action"
            let outcome = step.status == .waiting
                ? checkpoint?.resolved[step.id].map { "user-verified-" + $0.rawValue } ?? "unknown"
                : (step.ok ? "acknowledged" : "failed")
            return verb + " " + outcome
        }
        return Array(((checkpoint?.priorReceipts ?? []) + recent).suffix(32))
    }

    struct Context: Encodable {
        let receipts: [String]
        let notes: [String]
        let files: [String: String]
        let memory: String?
    }

    func continuation(scope: String, memory: String?, withImage: Bool, steering: Bool = false) throws -> (String, Data?) {
        guard recoveryScope == scope else { throw TaskCheckpoint.Failure.wrongScope }
        let work = checkpoint ?? TaskCheckpoint()
        guard work.version == 1 else { throw TaskCheckpoint.Failure.unsupported }
        guard steering ? state == "active" : ["queued", "interrupted", "stopped"].contains(state) else {
            throw TaskCheckpoint.Failure.invalid
        }
        guard unresolved == nil else { throw TaskCheckpoint.Failure.unknown }
        if withImage {
            guard let data = work.referenceJPEG, !data.isEmpty, data.count <= TaskCheckpoint.imageLimit else {
                throw TaskCheckpoint.Failure.noImage
            }
        }
        let context = Context(receipts: journal, notes: work.notes, files: work.files, memory: memory)
        let data = try JSONEncoder().encode(context)
        guard data.count <= TaskCheckpoint.contextLimit else { throw TaskCheckpoint.Failure.oversized }
        return (String(decoding: data, as: UTF8.self), withImage ? work.referenceJPEG : nil)
    }

    /// A successor references its parent attempt. Never copy command
    /// arguments, user input coordinates or approval grants into planner state.
    mutating func transfer(to successor: inout TaskRecord) {
        var work = checkpoint ?? TaskCheckpoint()
        work.parent = id
        work.priorReceipts = journal
        work.revision += 1
        work.resolved = [:]
        successor.checkpoint = work
        changed()
        checkpoint?.notes = []
        checkpoint?.files = [:]
        checkpoint?.referenceJPEG = nil
        state = "continued"
        ended = ended ?? Date()
    }
}

enum TaskSelection {
    static func inherit(parent: String, into child: inout TaskRecord, history: inout [TaskRecord]) -> Bool {
        guard child.state == "active", let scope = child.recoveryScope,
              let i = history.firstIndex(where: { $0.id == parent && $0.recoveryScope == scope }),
              ["queued", "stopped", "interrupted"].contains(history[i].state),
              history[i].unresolved == nil, (history[i].checkpoint?.version ?? 1) == 1 else { return false }
        history[i].transfer(to: &child)
        return true
    }

    static func index(in tasks: [TaskRecord], scope: String, selector: String?, states: Set<String>? = nil,
                      oldest: Bool = false) throws -> Int {
        let matches = tasks.indices.filter { i in
            let t = tasks[i]
            return t.recoveryScope == scope && (states?.contains(t.state) ?? true) &&
                (selector == nil || t.shortID == selector?.lowercased())
        }
        guard let index = oldest ? matches.last : matches.first,
              selector == nil || matches.count == 1 else { throw TaskCheckpoint.Failure.wrongScope }
        guard (tasks[index].checkpoint?.version ?? 1) == 1 else { throw TaskCheckpoint.Failure.unsupported }
        return index
    }
}
