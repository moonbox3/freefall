import AppKit
import CoreServices
import FreefallCore

/// A local app request. A model-selected name must also occur in the user’s words.
struct AppRequest {
    let name: String
    let activate: Bool
    let explicit: Bool

    init?(_ text: String) {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard s.count <= 140, !s.contains(where: { $0.isNewline }),
              let m = s.wholeMatch(of: #/(?i)(?:freefall,? )?(?:(?:can|could|would|will) you )?(?:please )?(go to|switch to|bring up|focus|launch|open|activate) (?:my |the )?([\p{L}\p{N}][\p{L}\p{N} ()+_-]*?)(?:,? please|, i approve)?[.?!]?/#)
        else { return nil }
        let verb = m.1.lowercased()
        let raw = String(m.2).trimmingCharacters(in: .whitespaces)
        let background = " in the background"
        let keepFocus = raw.lowercased().hasSuffix(background)
        let label = keepFocus ? String(raw.dropLast(background.count)) : raw
        let hasAppSuffix = label.lowercased().hasSuffix(" app")
        let target = hasAppSuffix ? String(label.dropLast(4)) : label
        let words = DesktopRequest.tokens(target)
        guard !words.isEmpty, words.count <= 9,
              !words.contains(where: { ["then", "and", "or", "if", "unless", "without"].contains($0) }),
              OpenTarget.folders[target.lowercased()] == nil else { return nil }
        // Reuse the vocabulary, never a partial prediction. Only an exact
        // match for the full spoken target may select an application.
        let known = SpeculativeIntentPredictor.defaultApps.first { $0.aliases.contains(words) }
        name = known?.name ?? target
        activate = !keepFocus && verb != "launch"
        explicit = known != nil || hasAppSuffix || keepFocus || ["launch", "switch to", "activate"].contains(verb)
    }

    /// A suggestion may select a mentioned app in a longer request. Neither
    /// screen text nor the model can supply an unrelated app or a path.
    init?(suggestion: String, instruction: String) {
        guard !suggestion.isEmpty, suggestion.count <= 100,
              !suggestion.contains(where: { $0.isNewline || "/:~".contains($0) }),
              OpenTarget.folders[suggestion.lowercased()] == nil else { return nil }
        let requested = DesktopRequest.tokens(suggestion)
        let words = DesktopRequest.tokens(instruction)
        let known = SpeculativeIntentPredictor.defaultApps.first { $0.aliases.contains(requested) }
        let spellings = known?.aliases ?? [requested]
        guard spellings.contains(where: { tokens in
            !tokens.isEmpty && words.indices.contains(where: { words[$0...].starts(with: tokens) })
        }) else { return nil }
        name = known?.name ?? suggestion
        activate = true
        explicit = true
    }

    // Treat speech spacing as insignificant. Ignore only recognized release
    // channels, never arbitrary prefixes (Code must not match Xcode).
    static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: #"\bt (?:three|3)\b"#, with: "t3", options: .regularExpression)
            .filter { !$0.isWhitespace && $0 != "(" && $0 != ")" }
    }

    func matches(_ urls: [URL]) -> [URL] {
        let wanted = Self.key(name)
        var exact = Set<URL>(), channels = Set<URL>()
        for url in urls where url.pathExtension.lowercased() == "app" {
            let base = url.deletingPathExtension().lastPathComponent
            if Self.key(base) == wanted { exact.insert(url); continue }
            let stem = base.replacingOccurrences(of: #"(?i)\s+(?:[-–] )?\(?(?:nightly|beta|preview|canary|insiders|dev)\)?$"#,
                                                 with: "", options: .regularExpression)
            if Self.key(stem) == wanted { channels.insert(url) }
        }
        return (exact.isEmpty ? channels : exact).sorted { $0.path < $1.path }
    }

    static func spotlight(in directories: [String]) -> [URL] {
        // Fixed query, scoped to application folders. User speech never
        // becomes Spotlight syntax or simulated keystrokes.
        guard let query = MDQueryCreate(nil, "kMDItemContentType == 'com.apple.application-bundle'" as CFString, nil, nil)
        else { return [] }
        MDQuerySetSearchScope(query, directories as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        return (0..<MDQueryGetResultCount(query)).compactMap { i in
            guard let ptr = MDQueryGetResultAtIndex(query, i) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(ptr).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  !path.lowercased().contains(".app/"), directories.contains(where: { path.hasPrefix($0 + "/") })
            else { return nil }
            return URL(fileURLWithPath: path)
        }
    }

    func resolve(target: String?, bound: ProcessIdentity?) -> DirectResolution {
        let urls: [URL]
        if let target {
            // A private session never searches or switches to a different app.
            guard let app = AXSearch.app(target: target, bound: bound), let url = app.bundleURL else {
                return .decline("The shared app is unavailable.")
            }
            urls = [url]
        } else {
            let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
            let fm = FileManager.default
            let dirs = OpenTarget.appDirectories(home: fm.homeDirectoryForCurrentUser.path)
            let installed = dirs.flatMap { dir in
                (try? fm.contentsOfDirectory(atPath: dir))?.filter { $0.hasSuffix(".app") }
                    .map { URL(fileURLWithPath: dir).appendingPathComponent($0) } ?? []
            }
            urls = running + installed + Self.spotlight(in: dirs)
        }
        let hits = matches(urls).map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        let unique = Set(hits)
        guard !hits.isEmpty else {
            if target != nil { return .decline("Only the shared app can be opened in Private mode.") }
            return explicit ? .decline("No matching application found in Spotlight.") : .fallback
        }
        guard unique.count == 1, let matched = unique.first else {
            return .decline("Multiple apps match. Specify the full app name, including its release channel.")
        }
        guard let app = AppDestination(url: matched, activate: activate, bound: bound) else {
            return .decline("The application could not be verified.")
        }
        return .application(app)
    }
}

/// Bind the approval to the resolved bundle, without exposing paths to the model.
struct AppDestination {
    let url: URL
    let bundleID: String
    let activate: Bool
    let bound: ProcessIdentity?
    private let fileID: NSNumber
    var name: String { url.deletingPathExtension().lastPathComponent }
    var summary: String { (activate ? "Switch to " : "Open ") + name }

    init?(url: URL, activate: Bool, bound: ProcessIdentity?) {
        guard url.isFileURL, url.pathExtension == "app",
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path),
              let inode = try? FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        else { return nil }
        self.url = url
        self.bundleID = id
        self.activate = activate
        self.bound = bound
        self.fileID = inode
    }

    var line: ParsedLine? {
        guard let data = try? JSONEncoder().encode(name),
              let parsed = CommandParser.parse("open " + String(decoding: data, as: UTF8.self)),
              parsed.command == .open(target: name) else { return nil }
        return parsed
    }

    func matches(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier == bundleID && app.bundleURL?.resolvingSymlinksInPath() == url &&
            (bound == nil || app.processIdentifier == bound?.pid)
    }

    func execute(using executor: Executor) -> ExecOutcome {
        func fail(_ reason: String) -> ExecOutcome { ExecOutcome(ok: false, error: reason, via: "none") }
        guard executor.mode != .guide else { return fail(Executor.guideRefusal) }
        guard executor.isTargetApp(url.path) else { return fail("off_target_app") }
        guard let current = AppDestination(url: url, activate: activate, bound: bound),
              current.fileID == fileID, current.bundleID == bundleID else { return fail("app_changed") }
        if let bound, !ProcessIdentity.stillBound(bound, current: ProcessIdentity.of(bound.pid)) {
            return fail("app_changed")
        }
        if executor.mode == .dryRun { return ExecOutcome(ok: true, via: "dry-run", observed: ["open": "app"]) }
        let focus = activate || executor.mode == .drive
        if let error = executor.performOpen(.app(path: url.path), focus) { return fail(error) }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        repeat {
            let verified = focus ? Apps.frontmost.map(matches) == true
                : NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: matches)
            if verified { return ExecOutcome(ok: true, via: "workspace", observed: ["local_proof": "verified"]) }
            Thread.sleep(forTimeInterval: 0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return fail("app_unverified")
    }
}
