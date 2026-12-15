import Foundation
import Darwin

/// The library owns only locally marked regular files in its private directory.
/// No user text, account IDs, task titles, or caller-provided paths become filenames.
struct RecordingLibrary {
    struct Segment {
        let url: URL
        let name: String
        let expires: Date
        let complete: Bool
    }

    enum Failure: Error { case unsafeDirectory, missingMovie, unavailable, invalidFrame }
    let directory: URL
    static let marker = "ai.freefall.task-recording"
    static var standard: RecordingLibrary {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return RecordingLibrary(directory: base.appendingPathComponent("Freefall/Recordings", isDirectory: true))
    }

    func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { throw Failure.unsafeDirectory }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    func provisional() -> URL {
        directory.appendingPathComponent(UUID().uuidString + ".partial.mov")
    }

    func mark(_ url: URL, expires: Date) throws {
        var seconds = Int64(expires.timeIntervalSince1970).bigEndian
        let ok = withUnsafeBytes(of: &seconds) { buffer in
            setxattr(url.path, Self.marker, buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW)
        }
        guard ok == 0 else { throw Failure.unavailable }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func commit(_ url: URL) throws {
        guard let segment = inspect(url), !segment.complete else { throw Failure.missingMovie }
        let destination = directory.appendingPathComponent(segment.name + ".mov")
        try FileManager.default.moveItem(at: url, to: destination)
    }

    private func inspect(_ url: URL) -> Segment? {
        let complete = !url.lastPathComponent.hasSuffix(".partial.mov")
        let stem = String(url.lastPathComponent.prefix(36))
        guard UUID(uuidString: stem)?.uuidString == stem,
              url.lastPathComponent == stem + (complete ? ".mov" : ".partial.mov"),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return nil }
        var raw: Int64 = 0
        let length = withUnsafeMutableBytes(of: &raw) { buffer in
            getxattr(url.path, Self.marker, buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW)
        }
        guard length == MemoryLayout<Int64>.size else { return nil }
        return Segment(url: url, name: stem, expires: Date(timeIntervalSince1970: Double(Int64(bigEndian: raw))), complete: complete)
    }

    func movies(now: Date = Date()) throws -> [Segment] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        try prepare()
        let urls = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])
        var result: [(Date, Segment)] = []
        for url in urls {
            guard let segment = inspect(url) else { continue }
            if segment.expires <= now {
                try fm.removeItem(at: url)
            } else if segment.complete {
                let date = try url.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast
                result.append((date, segment))
            }
        }
        return result.sorted { $0.0 > $1.0 }.map(\.1)
    }

    func select(_ name: String) throws -> Segment {
        let files = try movies()
        if name == "latest", let first = files.first { return first }
        let choices = files.filter { name.count >= 8 && $0.name.hasPrefix(name.uppercased()) }
        guard choices.count == 1 else { throw Failure.missingMovie }
        return choices[0]
    }

    func delete(_ name: String) throws {
        let movie = try select(name)
        try FileManager.default.removeItem(at: movie.url)
    }
}
