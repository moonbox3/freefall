import AppKit
import FreefallClient
import FreefallCore
import UniformTypeIdentifiers

enum HistoryStore {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Freefall/history.json")
    }
    static func load(from file: URL = url) throws -> [TaskRecord] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let rows = try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: file))
        guard rows.allSatisfy({ ($0.checkpoint?.version ?? 1) == 1 }) else { throw TaskCheckpoint.Failure.unsupported }
        return rows
    }

    static func retained(_ tasks: [TaskRecord]) -> [TaskRecord] {
        // Never evict pending or unresolved work to make room for a completed run.
        var completed = 0
        return tasks.filter { task in
            if ["queued", "active", "interrupted"].contains(task.state) || task.unresolved != nil { return true }
            completed += 1
            return completed <= 200
        }
    }

    static func save(_ tasks: [TaskRecord], to file: URL = url) throws {
        try write(try JSONEncoder().encode(retained(tasks)), to: file)
    }

    private static func write(_ bytes: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static var memoryURL: URL { url.deletingLastPathComponent().appendingPathComponent("task-memory.json") }

    static func memory(scope: String, file: URL = memoryURL) throws -> String? {
        try memories(file)[scope]
    }
    private static func memories(_ file: URL) throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
    }
    static func remember(_ text: String?, scope: String, file: URL = memoryURL) throws {
        guard (text?.utf8.count ?? 0) <= 1024 else { throw TaskCheckpoint.Failure.oversized }
        var values = try memories(file)
        values[scope] = text
        try write(try JSONEncoder().encode(values), to: file)
    }
}

extension AppState {
    @discardableResult
    func persistHistory() -> Bool {
        guard historyWritable else {
            overlay.model.showError("History unreadable. File preserved.")
            return false
        }
        do {
            let retained = HistoryStore.retained(tasks)
            try HistoryStore.save(retained)
            if retained.count != tasks.count { tasks = retained }
            return true
        } catch {
            overlay.model.showError("Could not save task history")
            return false
        }
    }

    /// Called only from typed submissions in the Mac app, never by generated commands.
    func handleWorkCommand(_ text: String, session: ClientSession) -> Bool {
        guard text.first == "/" else { return false }
        let parts = text.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        let command = String(parts[0])
        let argument = parts.count == 2 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if ["/display", "/ink", "/cursor"].contains(command) { return false }
        if command == "/record" { return true }
        let commands = ["/queue", "/tasks", "/select", "/run", "/next", "/run-image", "/resume", "/resume-image",
                        "/steer", "/note", "/attach", "/snapshot", "/context", "/clear-context", "/remember",
                        "/memory", "/forget", "/resolve", "/discard"]
        guard commands.contains(command) else { return false }
        guard historyWritable else {
            overlay.model.showError("History unreadable. File preserved.")
            return true
        }
        guard let scope = connectedScope, scope == recoveryScope, disclosureAccepted,
              session.supportsContinuations else {
            overlay.model.showError("Reconnect with matching settings")
            return true
        }
        let native = session.connection.url.scheme == "native"
        guard native || command == "/resume" || command == "/steer" || command == "/resolve" ||
                command == "/tasks" || command == "/select" else {
            overlay.model.showError("Use a native planner for task files")
            return true
        }
        do {
            try work(command, argument, session: session, scope: scope, native: native)
        } catch let issue as TaskCheckpoint.Failure {
            overlay.model.showError(issue.rawValue)
        } catch {
            overlay.model.showError("Could not read or save task data")
        }
        return true
    }

    private func work(_ command: String, _ argument: String, session: ClientSession, scope: String, native: Bool) throws {
        typealias Failure = TaskCheckpoint.Failure
        let selector = argument.isEmpty ? nil : argument
        switch command {
        case "/queue":
            guard !argument.isEmpty, argument.utf8.count <= 8192,
                  tasks.filter({ $0.state == "queued" }).count < 100 else { throw Failure.invalid }
            let task = TaskRecord(id: "local/" + UUID().uuidString, title: argument, state: "queued",
                                  started: Date(), mode: effectiveMode.rawValue, recoveryScope: scope, checkpoint: TaskCheckpoint())
            try HistoryStore.save([task] + tasks)
            tasks.insert(task, at: 0)
            selectedWork = task.shortID
            overlay.model.say("Queued " + task.shortID)
        case "/tasks":
            let rows = tasks.filter { $0.recoveryScope == scope }.map { task in
                let selected = selectedWork == task.shortID ? "› " : ""
                let unknown = task.unresolved == nil ? "" : " · needs review"
                return "\(selected)\(task.shortID) · \(task.state)\(unknown) · \(task.title.prefix(80))"
            }
            showWork("Tasks for this session scope", lines: rows)
        case "/memory":
            showWork("Saved context for this scope", lines: [try HistoryStore.memory(scope: scope) ?? "No saved context"])
        case "/remember", "/forget":
            guard command == "/forget" || !argument.isEmpty else { throw Failure.invalid }
            try HistoryStore.remember(command == "/forget" ? nil : argument, scope: scope)
            overlay.model.say(command == "/forget" ? "Cleared saved context" : "Saved for queued and resumed tasks")
        case "/select":
            guard let selector else { throw Failure.invalid }
            let i = try TaskSelection.index(in: tasks, scope: scope, selector: selector)
            selectedWork = tasks[i].shortID
            overlay.model.say("Selected " + tasks[i].shortID)
        case "/steer", "/run", "/run-image", "/next", "/resume", "/resume-image":
            guard pendingWork == nil else { throw Failure.invalid }
            let steering = command == "/steer"
            let resume = command.hasPrefix("/resume")
            let queue = !steering && !resume
            guard steering ? (current != nil && !argument.isEmpty) : current == nil else { throw Failure.invalid }
            let id = steering || command == "/next" ? nil : selector ?? selectedWork
            if command.hasSuffix("-image") && id == nil { throw Failure.wrongScope }
            let states: Set<String> = steering ? ["active"] : queue ? ["queued"] :
                id == nil ? ["interrupted"] : ["interrupted", "stopped"]
            let i = try TaskSelection.index(in: tasks, scope: scope, selector: id, states: states, oldest: queue)
            let row = tasks[i]
            if row.unresolved != nil {
                if steering { stop() }
                selectedWork = row.shortID
                throw Failure.unknown
            }
            let memory = native ? try HistoryStore.memory(scope: scope) : nil
            let (data, jpeg) = try row.continuation(scope: scope, memory: memory, withImage: command.hasSuffix("-image"), steering: steering)
            let goal = steering ? argument : row.title
            if native && !steering { pendingWork = (row.id, row.title) }
            let steeringID = steering ? row.id.split(separator: "/").last.map(String.init) : nil
            session.continueTask(text: goal, receipts: native ? data : row.receipts, steering: steeringID, referenceJPEG: jpeg)
        default:
            let i = try TaskSelection.index(in: tasks, scope: scope, selector: selectedWork)
            var task = tasks[i]
            guard task.state != "continued" else { throw Failure.invalid }
            let checkpoint = task.checkpoint ?? TaskCheckpoint()
            switch command {
            case "/context":
                var lines = ["\(task.shortID) · revision \(checkpoint.revision) · \(task.state)", task.title,
                             "Recent actions: " + task.journal.joined(separator: ", ")]
                if let unknown = task.unresolved { lines.append("Check this action: " + unknown.line) }
                lines += checkpoint.notes
                lines += checkpoint.files.keys.sorted().map { "\($0)\n\(checkpoint.files[$0] ?? "")" }
                showWork("Task context", lines: lines, image: checkpoint.referenceJPEG)
                return
            case "/discard":
                guard task.state == "queued" else { throw Failure.invalid }
                task.state = "discarded"
                task.ended = Date()
                task.checkpoint = nil
                selectedWork = nil
            case "/resolve":
                guard let choice = TaskCheckpoint.Resolution(rawValue: argument) else { throw Failure.invalid }
                try task.resolve(choice)
            case "/clear-context":
                task.changed()
                task.checkpoint?.notes = []
                task.checkpoint?.files = [:]
                task.checkpoint?.referenceJPEG = nil
            case "/attach":
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.plainText, .json, .commaSeparatedText, .sourceCode]
                panel.message = "Choose a UTF-8 file up to 4 KiB. The next continuation sends a copy of its text to your model."
                panel.allowsMultipleSelection = false
                panel.resolvesAliases = false
                guard panel.runModal() == .OK, let url = panel.url else { return }
                // An AppKit panel may run a nested event loop and allow a session change.
                guard self.session === session, scope == recoveryScope, connectedScope == scope,
                      tasks.indices.contains(i), tasks[i] == task else { throw Failure.wrongScope }
                let body = try TaskCheckpoint.textFile(url)
                task.changed()
                task.checkpoint?.files[url.lastPathComponent] = body
            case "/note":
                guard !argument.isEmpty else { throw Failure.invalid }
                task.changed()
                task.checkpoint?.notes.append(argument)
            case "/snapshot":
                guard let jpeg = recentPicture else { throw Failure.notImage }
                task.changed()
                task.checkpoint?.referenceJPEG = try TaskCheckpoint.reference(from: jpeg)
            default: throw Failure.invalid
            }
            if command == "/attach" || command == "/note" {
                guard let work = task.checkpoint, work.files.count <= 8, work.notes.count <= 32,
                      (work.notes + Array(work.files.values)).reduce(0, { $0 + $1.utf8.count }) <= 5632 else {
                    throw Failure.oversized
                }
            }
            var edited = tasks
            edited[i] = task
            try HistoryStore.save(edited)
            tasks = edited
            overlay.model.say("Updated " + task.shortID)
        }
    }

    /// Local review only. Never mirror these contents in the buddy, which
    /// can itself be shared, or put them into the clipboard automatically.
    private func showWork(_ title: String, lines: [String], image: Data? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 280))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.contentView.bounds)
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.string = lines.isEmpty ? "No matching tasks" : lines.joined(separator: "\n\n")
        if let image, let thumbnail = NSImage(data: image) {
            thumbnail.size = NSSize(width: 420, height: 420 * thumbnail.size.height / max(1, thumbnail.size.width))
            let attachment = NSTextAttachment()
            let cell = NSTextAttachmentCell(imageCell: thumbnail)
            attachment.attachmentCell = cell
            text.textStorage?.append(NSAttributedString(attachment: attachment))
        }
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.runModal()
    }
}
