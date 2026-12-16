import AppKit
import Foundation
import FreefallCore

public struct SessionConfig {
    public var localModel: String?
    public var nativeVendor: String?
    /// Finding speech weights on disk never enables transcription.
    public var useLocalSpeech = false
    public var nativeKey: () -> String? = { nil }
    public var brainURL = URL(string: Freefall.defaultBrainURL)!
    /// Background (acting, pointer untouched) by default; Dry-run on request.
    public var mode: InputMode = .background
    public var driveConsent = false
    public var targetApp: String?
    /// `screen` (default): stream the whole display. `app`: Private mode.
    public var captureMode: CaptureMode = .defaultMode
    /// Ask before sending, deleting, paying or entering credentials. Off: never ask.
    public var confirmations = true
    public var capture = CaptureOptions()
    /// Private mode with a target app: frames, element tables, AX answers and
    /// the reported frontmost app stay limited to that app.
    public var isPrivate: Bool { captureMode.guardsFrames(targetApp: targetApp) }
    public var captureEnabled = true
    /// Without an overlay (freefall-client), confirmations are answered by this policy.
    public var autoConfirm: Bool? = nil
    public var staleMs: Double = 1500
    public var flyBeforeActing = true
    /// Stop a running command when the user touches the mouse or keyboard.
    /// nil = by mode: on for drive and dry-run, off for background (the user
    /// keeps working while Freefall acts inside another app; Esc twice still
    /// stops everything).
    public var interruptOnUserInput: Bool? = nil
    /// Guide never acts, so the user's own clicks (following the pointer)
    /// never stop it.
    public var interruptsOnInput: Bool { interruptOnUserInput ?? (mode != .background && mode != .guide) }
    /// How much pointer motion counts as a takeover (Settings > Safety).
    /// Applies in Drive and Dry-run; Background keeps Standard.
    public var pointerTolerance: PointerTolerance = .standard
    public var takeoverTolerance: PointerTolerance { pointerTolerance.effective(for: mode) }
    /// Live mode: play the agent's voice (brain -> client PCM). Off for freefall-client.
    public var speakLive = false
    /// Spoken `say` lines (Settings > Voice). nil = silent (freefall-client default).
    public var speech: SpeechSettings?
    /// The OpenAI key for the optional cloud voice, read only when it is picked.
    public var speechKey: () -> String? = { nil }
    public init() {}
}

/// Where Guide showed something, in global points (for logs and tests).
public struct GuideMark: Equatable, Sendable {
    public var kind: String  // point | circle | arrow | highlight | clear
    public var point: CGPoint?
    public var rect: CGRect?
    public var label: String?
    public init(kind: String, point: CGPoint? = nil, rect: CGRect? = nil, label: String? = nil) {
        self.kind = kind
        self.point = point
        self.rect = rect
        self.label = label
    }
}

/// What the UI (or freefall-client) hears about. All callbacks run on the main queue.
public struct SessionEvents {
    public var log: (String) -> Void = { _ in }
    public var connected: (SessionCreated) -> Void = { _ in }
    public var disconnected: (String) -> Void = { _ in }
    public var label: (LabelUpdated) -> Void = { _ in }
    public var task: (TaskUpdated) -> Void = { _ in }
    public var clock: (ClockReport) -> Void = { _ in }
    public var say: (String) -> Void = { _ in }
    public var error: (ErrorEvent) -> Void = { _ in }
    public var commandStarted: (WireCommand) -> Void = { _ in }
    public var progress: (CommandProgress) -> Void = { _ in }
    public var commandDone: (WireCommand, ExecOutcome) -> Void = { _, _ in }
    public var safety: (SafetyEvent, Bool) -> Void = { _, _ in }  // (event, finished)
    public var frame: (CapturedFrame) -> Void = { _ in }
    public var liveState: (LiveState) -> Void = { _ in }
    public var liveTranscript: (LiveTranscript) -> Void = { _ in }
    public var liveActivity: (LiveActivity) -> Void = { _ in }
    public var axQuery: (AXQuery, Int, Double) -> Void = { _, _, _ in }  // (query, elements, ms)
    /// A point or ink line was shown on the overlay.
    public var guide: (GuideMark) -> Void = { _ in }
    public init() {}
}

/// The client half of PROTOCOL.md: streams frames up, runs commands down,
/// acknowledges every line, NACKs on user input, releases held input on stop.
public final class ClientSession {
    public let config: SessionConfig
    public var events = SessionEvents()
    public let clock = SessionClock()
    public let executor: Executor
    public let connection: BrainConnection
    public let overlay: OverlayController?
    public private(set) var sessionID: String?
    public private(set) var supportsContinuations = false
    let ledger = SessionLedger()
    let displayControl = DisplayControl()
    private var streamed = false
    public private(set) var busy = false
    public private(set) var stopped = false
    var capturer: ScreenCapturer?
    var tap: UserInputTap?
    var history: FrameHistory
    var frames: [UInt32: Mapping] = [:]
    var latest: Mapping?
    private let simulation = Executor(mode: .dryRun)
    var generation = UUID()
    var preparedDirect: (seq: UInt32, epoch: UUID, text: String, proposal: DirectProposal, expires: Double)?
    var directTargets: [String: DirectTarget] = [:]
    private var directWork: Progress?
    private var browserTimeout: DispatchWorkItem?
    var browserDeadline: TimeInterval = 8
    var openWebsite: (URL, @escaping (Bool) -> Void) -> Void = { url, completion in
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        options.promptsUserIfNeeded = false
        NSWorkspace.shared.open(url, configuration: options) { app, error in
            DispatchQueue.main.async { completion(app != nil && error == nil) }
        }
    }

    func backend(for command: WireCommand) -> Executor? {
        guard !stopped else { return nil }
        if command.mode == InputMode.dryRun.rawValue { return simulation }
        guard command.mode == config.mode.rawValue,
              config.mode != .drive || config.driveConsent else { return nil }
        return executor
    }

    var queue: [WireCommand] = []
    var inFlight: WireCommand?
    let work = DispatchQueue(label: "freefall.exec")
    let axWork = DispatchQueue(label: "freefall.ax")
    public private(set) var live: LiveState?
    lazy var voice = VoicePlayer()
    var lastState: ClientState?
    var stateTimer: Timer?

    /// Speaks `say` lines; nil = silent. Replaceable (tests use a fake).
    public var speaker: SpeechEngine?

    public init(config: SessionConfig, overlay: OverlayController? = nil) {
        self.config = config
        self.overlay = overlay
        executor = Executor(mode: config.mode, targetApp: config.targetApp, clock: clock)
        executor.restrictClicksToTarget = config.captureMode.restrictsClicks(targetApp: config.targetApp)
        simulation.targetApp = config.targetApp  // element commands check the target even in dry-run
        connection = BrainConnection(url: config.brainURL, model: config.localModel, mode: config.mode,
                                     confirmations: config.confirmations, vendor: config.nativeVendor,
                                     useLocalSpeech: config.useLocalSpeech, key: config.nativeKey)
        history = FrameHistory(staleMs: config.staleMs)
        if let s = config.speech { setSpeech(s, key: config.speechKey) }
    }

    /// Swap the voice (Settings > Voice changed): stops the old one first.
    public func setSpeech(_ settings: SpeechSettings?, key: () -> String?) {
        speaker?.stop()
        speaker = settings.flatMap { Speech.make($0, openAIKey: key) }
        if let cloud = speaker as? OpenAISpeech {
            cloud.onError = { [weak self] m in DispatchQueue.main.async { self?.events.log(m) } }
        }
    }

    /// Silence now (talk shortcut, Esc). Queued lines are dropped too.
    public func stopSpeaking() { speaker?.stop() }

    /// One Esc: stop talking and wipe the drawings. Esc twice still stops everything.
    func escapePressed() {
        stopSpeaking()
        overlay?.model.clearInk()
    }

    // MARK: - Lifecycle

    public func start() {
        connection.local?.virtualCursor = { [weak self] mapping in
            guard let self, let model = self.overlay?.model, model.visible,
                  self.inkClip(mapping)?.contains(where: { $0.contains(model.pose.tip) }) == true else { return nil }
            return mapping.toShot(model.pose.tip.x, model.pose.tip.y)
        }
        connection.local?.resolveApplication = { [weak self] request, reply in
            self?.resolveApplication(request, reply: reply)
        }
        connection.local?.resolveDirect = { [weak self] text, frame, reply in
            self?.resolveDirect(text, frame: frame, reply: reply)
        }
        if let overlay {
            connection.local?.cursorDemo = { [weak overlay] in overlay?.model.playCursorDemo() }
        }
        connection.local?.prepareIntent = { [weak self] text, frame in self?.prepareDirect(text, frame: frame) }
        KeyboardLayout.shared.warmUp()
        connection.requestEvidence = { [weak self] ticks in self?.capturer?.requestEvidence(after: ticks) }
        connection.onOpen = { [weak self] in self?.opened() }
        connection.onEvent = { [weak self] in self?.handle($0) }
        connection.onMedia = { [weak self] m in
            guard let self, m.kind == .voice, self.config.speakLive, !self.stopped else { return }
            self.voice.play(m.payload)
        }
        connection.onClose = { [weak self] why in
            self?.events.disconnected(why)
            self?.close()
        }
        // Connect only after the takeover tap is installed in drive mode.
        let t = UserInputTap(clock: clock)
        t.tolerance = config.takeoverTolerance
        let interrupts = config.interruptsOnInput
        t.agentBusy = { [weak self] in
            guard let self, interrupts else { return false }
            return self.busy || !self.executor.held.isEmpty
        }
        t.onDecision = { [weak self] d, _ in
            DispatchQueue.main.async { self?.userInput(d) }
        }
        t.onEscape = { [weak self] in
            DispatchQueue.main.async { self?.escapePressed() }
        }
        if !t.start() {
            if config.mode == .drive {
                events.disconnected("Drive requires Input Monitoring")
                return
            }
            events.log("input tap unavailable; user takeover detection is off")
        }
        tap = t
        connection.connect()
        overlay?.model.onStop = { [weak self] in self?.userStop() }
        if let planner = connection.local {
            overlay?.model.onConfirmExpired = { [weak planner] id in planner?.expiredApproval(id) }
        } else { overlay?.model.onConfirmExpired = nil }
        overlay?.model.onConfirm = { [weak self] id, ok in
            self?.send(EventType.confirmReply, ConfirmReply(confirmID: id, approved: ok))
        }
        installCrashRelease()
    }

    public func close() {
        stopped = true
        closeDisplayControl()
        overlay?.model.resetCanvas()
        connection.onEvent = nil
        connection.onOpen = nil
        connection.onClose = nil
        halt(nack: nil)
        appObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        appObservers.removeAll()
        captureEpoch = UUID()
        capturing = true  // no more retries
        capturer?.stop()
        tap?.stop()
        stateTimer?.invalidate()
        connection.close()
    }

    func opened() {
        let displays = Displays.all().map(Displays.info)
        let create = SessionCreate(displays: displays, mode: config.mode, inputBackend: executor.inputBackend, targetApp: config.targetApp,
                                   capture: config.captureMode, confirmations: config.confirmations)
        var data = (try? JSONValue.from(create)) ?? [:]
        if case .object(var o) = data {
            o["drive_consent"] = .bool(config.driveConsent)
            data = .object(o)
        }
        connection.send(Envelope(type: EventType.sessionCreate, ts: clock.now(), data: data))
        events.log("connected to brain, mode \(config.mode.rawValue)")
        if config.captureEnabled { startDisplayMonitoring(); startCapture() }
        stateTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.publishState() }
    }

    func startCapture() {
        let epoch = UUID()
        captureEpoch = epoch
        connection.local?.captureStarted()
        readingElements = false
        pendingElements = nil
        lastTable = nil
        tables = ElementTableStore<AXNode>()
        let c = ScreenCapturer(options: configCapture(), clock: clock) { [weak self] f in
            DispatchQueue.main.async {
                guard let self, self.captureEpoch == epoch else { return }
                self.sendFrame(f)
            }
        }
        frames.removeAll()
        latest = nil
        c.seq = lastFrameSequence
        c.onLog = { [weak self] m in DispatchQueue.main.async { self?.events.log(m) } }
        c.onError = { [weak self] e in
            DispatchQueue.main.async {
                guard let self, self.captureEpoch == epoch else { return }
                self.captureStopped(e)
            }
        }
        capturer = c
        capturing = true
        Task {
            do { try await c.start() } catch {
                await MainActor.run {
                    guard self.captureEpoch == epoch else { return }
                    self.captureStopped("Capture failed: " + error.localizedDescription)
                }
            }
        }
        watchTargetApp()
    }

    private func captureStopped(_ detail: String) {
        captureEpoch = UUID() // queued frames from the failed stream cannot restart planning
        capturing = false
        events.log(detail)
        guard let planner = connection.local else { return }
        let message: String
        if !ScreenCapturer.hasPermission {
            message = "Allow Freefall in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Freefall."
        } else if config.captureMode == .app {
            message = "Open the shared app’s window and check Settings → Privacy, then retry."
        } else {
            message = "Screen capture stopped. Reconnect Freefall and check the selected display."
        }
        planner.captureFailed(message)
    }

    /// False when target-app capture refused (app not on screen yet) or the
    /// bound process exited.
    var capturing = false
    var captureEpoch = UUID()
    private var lastFrameSequence: UInt32 = 0
    var appObservers: [NSObjectProtocol] = []

    /// Private mode: when the target app launches (or relaunches) after the
    /// session started, or the user switches Space, try capture again. Each
    /// start() binds to the new process instance (pid + start time) from scratch.
    func watchTargetApp() {
        guard config.isPrivate, appObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let retry: (Notification) -> Void = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let self, self.connection.isOpen, !self.capturing else { return }
                self.capturer?.stop()
                self.events.log("capture: retrying target app")
                self.startCapture()
            }
        }
        appObservers = [
            ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: retry),
            ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: retry),
        ]
    }

    func configCapture() -> CaptureOptions {
        var o = config.capture
        o.nativeVideo = connection.usesVideo
        if o.targetApp == nil { o.targetApp = config.targetApp }
        o.mode = config.captureMode
        // Screen mode: the display the user is working on (the pointer's).
        if o.mode == .screen, let d = Displays.containing(Displays.pointer) { o.displayID = d.id }
        return displayCaptureOptions(o)
    }

    func prepareDisplaySwitch(to id: UInt32) -> Bool {
        guard config.captureEnabled, connection.isOpen, inFlight == nil, queue.isEmpty,
              executor.held.isEmpty, connection.switchDisplay(to: id) else { return false }
        halt(nack: nil)
        captureEpoch = UUID()
        frames.removeAll()
        latest = nil
        tables = ElementTableStore<AXNode>()
        pendingElements = nil
        lastTable = nil
        readingElements = false
        overlay?.model.resetCanvas()
        return true
    }

    // MARK: - Outgoing

    func send<T: Encodable>(_ type: String, _ payload: T) {
        guard let data = try? JSONValue.from(payload) else { return }
        connection.send(Envelope(type: type, session: sessionID, ts: clock.now(), data: data))
    }

    public func resumeInput() {
        stopped = false
        tap?.resetKillSwitch()
    }

    public func continueTask(text: String, receipts: String, steering taskID: String?, referenceJPEG: Data? = nil) {
        guard supportsContinuations else { return }
        var data = ["text": text, "receipts": receipts, "continuation": taskID == nil ? "resume" : "steer"]
        if let referenceJPEG {
            guard connection.url.scheme == "native", referenceJPEG.count <= 65_536 else {
                events.log("Reference images require native mode and at most 64 KiB.")
                return
            }
            data["reference_jpeg"] = referenceJPEG.base64EncodedString()
        }
        if let taskID {
            halt(nack: nil)
            data["task_id"] = taskID
        }
        let ticks = mach_absolute_time()
        capturer?.requestEvidence(after: ticks)
        data["after_ticks"] = String(ticks)
        resumeInput()
        send(EventType.inputTextAppend, data)
    }

    public func sendText(_ text: String) {
        if handleDisplayCommand(text) || handleCanvasCommand(text) { return }
        resumeInput()
        send(EventType.inputTextAppend, ["text": text])
    }

    public func sendAudio(_ chunk: Data, seq: UInt32) {
        connection.send(media: MediaFrame(kind: .pcm16, ts: clock.now(), seq: seq, payload: chunk))
    }

    /// Push to talk released. Carries the pointer at that moment, so a spoken
    /// "click" (an instant command) lands where the user points. Typed text
    /// carries none: the pointer is then on the popover, not on the app.
    public func endAudio() {
        let p = Displays.pointer
        send(EventType.inputAudioEnd, ["pointer": ClientState.Point(x: Double(p.x).rounded(), y: Double(p.y).rounded())])
    }

    public func taskAction(_ type: String, id: String) { send(type, ["task_id": id]) }

    /// Start the always-on live session (voice + screen). Audio then goes to
    /// the live model continuously via `sendAudio`; no `endAudio` needed.
    public func startLive(provider: String? = nil) {
        stopped = false
        tap?.resetKillSwitch()
        send(EventType.liveStart, LiveStart(provider: provider))
    }

    public func stopLive() {
        send(EventType.liveStop, [String: String]())
        voice.flush()
    }

    func answerAX(_ q: AXQuery) {
        // A session with a target app answers about that target only (in
        // Private mode, the process the capture is bound to); the query's own
        // `app` is ignored.
        let target = config.targetApp ?? q.app
        let bound = config.isPrivate ? capturer?.bound : nil
        let mapping = latest
        let t0 = Date()
        axWork.async { [weak self] in
            let app = AXSearch.app(target: target, bound: bound)
            let (name, els) = AXSearch.elements(of: app, mapping: mapping)
            let wins = AXSearch.windowRects(of: app, mapping: mapping)
            DispatchQueue.main.async {
                guard let self else { return }
                self.send(EventType.axResult, AXResult(queryID: q.query_id, app: name, elements: els, windows: wins,
                                                          frame: mapping.map { [$0.shotW, $0.shotH] }))
                self.events.axQuery(q, els.count, Date().timeIntervalSince(t0) * 1000)
            }
        }
    }

    func sendFrame(_ f: CapturedFrame) {
        guard connection.isOpen else { return }
        guard ledger.observe(f.seq, changed: latest != f.mapping) else { return }
        lastFrameSequence = f.seq
        var meta = f.meta
        if connection.usesVideo {
            guard let video = f.videoBuffer else { return }
            let stamp = Int64(f.ts * 1_000_000_000)
            meta.video_time_ns = stamp
            connection.sendVideo(video.pixels, nanoseconds: stamp)
        } else if !connection.observeLocal(f) {
            connection.send(media: MediaFrame(kind: .jpeg, ts: f.ts, seq: f.seq, payload: f.jpeg))
        }
        send(EventType.mediaFrameMeta, meta)
        if latest != f.mapping {
            // Returning to the same display later must not revive old coordinates.
            frames.removeAll()
        }
        history.record(seq: f.seq, ts: f.ts, changedRect: f.changedRect)
        frames[f.seq] = f.mapping
        if frames.count > 64, let oldest = frames.keys.min() { frames[oldest] = nil }
        latest = f.mapping
        if overlay?.model.hasCanvas == true {
            overlay?.model.refreshCanvas(mapping: f.mapping, clip: inkClip(f.mapping))
        }
        events.frame(f)
        // Native plans request a value-free AX lookup on demand. Only the
        // remote brain consumes continuous ax.elements tables.
        if connection.local == nil { refreshElements(seq: f.seq, mapping: f.mapping) }
    }

    // MARK: element tables (ax.elements)

    var tables = ElementTableStore<AXNode>()
    var lastTable: (id: String, entries: [ElementEntry<AXNode>], size: [Int])?
    var readingElements = false
    var pendingElements: (seq: UInt32, mapping: Mapping)?
    public private(set) var elementReads: [Double] = []  // ms per table read, for logs and benches

    /// After each frame, read the target app's element table for it and send
    /// it when it changed (else a short `unchanged` note, so the brain knows
    /// the table it has still holds for this frame). Only with a target app:
    /// the table holds that app's elements and nothing else (in Private mode,
    /// of the process instance the capture is bound to). One read at a time;
    /// the newest frame waiting goes next.
    func refreshElements(seq: UInt32, mapping: Mapping) {
        guard config.targetApp != nil, !stopped else { return }
        let bound = capturer?.bound
        if config.isPrivate && bound == nil { return }
        if readingElements {
            pendingElements = (seq, mapping)
            return
        }
        readingElements = true
        let epoch = captureEpoch
        let target = config.targetApp
        axWork.async { [weak self] in
            let t0 = Date()
            let app = AXSearch.app(target: target, bound: bound)
            let (entries, truncated) = ElementReader.table(of: app, mapping: mapping)
            let ms = Date().timeIntervalSince(t0) * 1000
            DispatchQueue.main.async {
                guard let self, self.captureEpoch == epoch else { return }
                self.readingElements = false
                self.elementReads.append(ms)
                if self.elementReads.count > 200 { self.elementReads.removeFirst(100) }
                self.publishTable(seq: seq, mapping: mapping, entries: entries, truncated: truncated)
                if let next = self.pendingElements {
                    self.pendingElements = nil
                    self.refreshElements(seq: next.seq, mapping: next.mapping)
                }
            }
        }
    }

    func publishTable(seq: UInt32, mapping: Mapping, entries: [ElementEntry<AXNode>], truncated: Bool) {
        guard connection.isOpen else { return }
        let size = [mapping.shotW, mapping.shotH]
        if let last = lastTable, last.size == size, ElementOrdering.sameTable(last.entries, entries) {
            send(EventType.axElements, AXElements(table: last.id, frameSeq: seq, frame: size, elements: nil, unchanged: true))
            return
        }
        let id = tables.add(entries)
        lastTable = (id, entries, size)
        send(EventType.axElements, AXElements(table: id, frameSeq: seq, frame: size, elements: entries.map(\.info),
                                              truncated: truncated ? true : nil))
    }

    /// The frontmost app name the brain may see (it goes into the planner's
    /// context): in Private mode only the target's own name, never another
    /// app's; on the whole screen, whichever app is in front.
    static func reportedFrontmost(name: String?, pid: pid_t?, hasTarget: Bool, targetPID: pid_t?) -> String? {
        guard hasTarget else { return name }
        guard let pid, let targetPID, pid == targetPID else { return nil }
        return name
    }

    func publishState() {
        let front = Apps.frontmost
        let p = Displays.pointer
        guard !busy else { return }
        let targetPID = config.targetApp.flatMap { t in capturer?.bound?.pid ?? ScreenCapturer.targetProcess(t)?.processIdentifier }
        let frontName = Self.reportedFrontmost(name: front?.localizedName, pid: front?.processIdentifier,
                                               hasTarget: config.isPrivate, targetPID: targetPID)
        let s = ClientState(held: executor.held.names, frontmostApp: frontName, pointerX: p.x.rounded(), pointerY: p.y.rounded())
        // Only on change, and the pointer only coarsely, to keep traffic low.
        var coarse = s
        coarse.pointer = .init(x: (p.x / 50).rounded() * 50, y: (p.y / 50).rounded() * 50)
        guard coarse != lastState else { return }
        lastState = coarse
        var data = (try? JSONValue.from(s)) ?? [:]
        if case .object(var o) = data {
            o["drive_consent"] = .bool(config.driveConsent)
            data = .object(o)
        }
        connection.send(Envelope(type: EventType.clientState, session: sessionID, ts: clock.now(), data: data))
    }

    // MARK: - Incoming

    func handle(_ env: Envelope) {
        switch env.type {
        case EventType.sessionCreated:
            if let c = try? env.payload(SessionCreated.self) {
                sessionID = c.session
                supportsContinuations = c.continuations == true
                events.connected(c)
            }
        case EventType.labelUpdated:
            if let l = try? env.payload(LabelUpdated.self) {
                if l.label == "Paused" || l.label == "Listening" { halt(nack: nil) }
                overlay?.model.setLabel(l.label, detail: l.detail)
                events.label(l)
            }
        case EventType.commandProgress:
            guard env.session == sessionID, let p = try? env.payload(CommandProgress.self) else { return }
            streamed = true
            switch p.phase {
            case "begin": guard ledger.begin(p.cmd_id, p.frame_seq) else { return }
            case "delta":
                guard ledger.delta(p.cmd_id, p.frame_seq) else { return }
            case "ready":
                guard ledger.ready(p.cmd_id, p.frame_seq) else { return }
            case "cancelled", "unknown", "failed", "acknowledged":
                guard ledger.end(p.cmd_id, p.frame_seq) else { return }
                if inFlight?.cmd_id == p.cmd_id { halt(nack: nil) }
                queue.removeAll { $0.cmd_id == p.cmd_id }
            default: return
            }
            overlay?.model.commandPreview(p, mapping: frames[p.frame_seq], clip: p.target_x == nil ? nil : inkClip(frames[p.frame_seq]))
            events.progress(p)
        case EventType.commands:
            guard env.session == sessionID else { return }
            if let c = try? env.payload(CommandsEvent.self) {
                for var cmd in c.cmds {
                    if cmd.frame_seq == nil { cmd.frame_seq = c.frame_seq }
                    if streamed {
                        guard let seq = cmd.frame_seq, ledger.consume(cmd.cmd_id, seq) else {
                            if inFlight?.cmd_id != cmd.cmd_id && !queue.contains(where: { $0.cmd_id == cmd.cmd_id }) {
                                connection.local?.invalidBasis(cmd.cmd_id)
                            }
                            continue
                        }
                    }
                    queue.append(cmd)
                }
                pump()
            }
        case EventType.safetyStarted, EventType.safetyFinished:
            if let s = try? env.payload(SafetyEvent.self) {
                events.safety(s, env.type == EventType.safetyFinished)
                if s.outcome == "block" { overlay?.model.showError(s.reason.map { String($0.prefix(40)) } ?? "Blocked for safety") }
            }
        case EventType.confirmRequest:
            if let r = try? env.payload(ConfirmRequest.self) { confirm(r) }
        case EventType.inkDraw:
            if let i = try? env.payload(InkDraw.self) { ink(i) }
        case EventType.say:
            if let s = try? env.payload(SayEvent.self) { say(s.text) }
        case EventType.taskUpdated:
            if let t = try? env.payload(TaskUpdated.self) {
                if t.state == "done", overlay?.model.state != .error { overlay?.model.set(state: .done) }
                events.task(t)
            }
        case EventType.axQuery:
            if let q = try? env.payload(AXQuery.self) { answerAX(q) }
        case EventType.liveState:
            if let l = try? env.payload(LiveState.self) {
                live = l.on ? l : nil
                if !l.on { voice.flush() }
                overlay?.model.set(state: l.on ? .listening : .idle)
                if let e = l.error { overlay?.model.showError(e) }
                events.liveState(l)
            }
        case EventType.liveTranscript:
            if let t = try? env.payload(LiveTranscript.self) {
                // Speech belongs to the session, never to the on-screen pointer.
                events.liveTranscript(t)
            }
        case EventType.liveActivity:
            if let a = try? env.payload(LiveActivity.self) {
                if a.interrupted == true { voice.flush() }
                if a.who == "user", a.active, !busy { overlay?.model.set(state: .listening) }
                events.liveActivity(a)
            }
        case EventType.clockReport:
            if let c = try? env.payload(ClockReport.self) { events.clock(c) }
        case EventType.error:
            if let e = try? env.payload(ErrorEvent.self) {
                if live == nil { overlay?.model.showError(e.message) }
                events.error(e)
            }
        default:
            events.log("unhandled event \(env.type)")
        }
    }

    func confirm(_ r: ConfirmRequest) {
        if let o = overlay {
            if let (seq, command, ref) = connection.local?.pendingTarget(r),
               ledger.contains(seq), let mapping = frames[seq], mapping == latest {
                let target: CGPoint?
                if let ref, let center = directTargets[ref.table]?.snapshot.center {
                    target = CGPoint(x: center.x, y: center.y)
                } else if let point = command.point {
                    let p = mapping.toGlobal(Double(point.x), Double(point.y))
                    target = CGPoint(x: p.x, y: p.y)
                } else { target = nil }
                if let target, inkClip(mapping)?.contains(where: { $0.contains(target) }) == true {
                    o.model.previewTarget(target)
                }
            }
            o.model.requestConfirm(id: r.confirm_id, summary: r.summary, countdown: min(r.countdown_s, 10))
        } else {
            let ok = config.autoConfirm ?? false
            events.log("confirmation \(ok ? "approved" : "denied") by --confirm policy")
            send(EventType.confirmReply, ConfirmReply(confirmID: r.confirm_id, approved: ok))
        }
    }

    func ink(_ i: InkDraw) {
        if i.shape == "canvas" { showGuideCanvas(i); return }
        guard let o = overlay, let m = latest else { return }
        let x = i.params["x"]?.double ?? 0, y = i.params["y"]?.double ?? 0
        let w = i.params["w"]?.double ?? i.params["r"].map { ($0.double ?? 10) * 2 } ?? 40
        let h = i.params["h"]?.double ?? w
        let a = m.toGlobal(x, y), b = m.toGlobal(x + w, y + h)
        let color = Theme.Palette.canopy
        o.model.draw(.init(shape: i.shape, rect: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), color: color,
                           until: BuddyModel.now + Double(i.ttl_ms ?? 1200) / 1000, text: i.params["text"]?.string,
                           clip: inkClip(m)))
    }

    /// A `say` line: the bubble, and the voice unless Live is talking itself.
    func say(_ text: String) {
        if live == nil { overlay?.model.say(text) }
        if (live == nil || connection.url.scheme == "native"), !stopped, let speaker {
            connection.local?.speakingReply(text)
            speaker.speak(text)
        }
        events.say(text)
    }

    /// Where ink may land: the target app's windows (the process the capture
    /// is bound to), else the frame's area. Global points.
    func inkClip(_ m: Mapping?) -> [CGRect]? {
        if config.targetApp != nil {
            guard let pid = capturer?.bound?.pid else { return m.map { [Self.area($0)] } ?? [] }
            return ScreenCapturer.windowBounds(pid: pid).map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
        }
        return m.map { [Self.area($0)] }
    }

    static func area(_ m: Mapping) -> CGRect {
        CGRect(x: m.display.x, y: m.display.y, width: m.display.widthPt, height: m.display.heightPt)
    }

    /// Point and ink lines: what they show, in global points (pure, testable).
    static func mark(for c: Command, mapping m: Mapping?, area: CGRect? = nil, at center: CGPoint? = nil) -> GuideMark? {
        func g(_ x: Int, _ y: Int) -> CGPoint? { m.map { let p = $0.toGlobal(Double(x), Double(y)); return CGPoint(x: p.x, y: p.y) } }
        switch c {
        case .pointAt(let x, let y, let label):
            guard let p = g(x, y) else { return nil }
            return GuideMark(kind: "point", point: p, rect: CGRect(origin: p, size: .zero), label: label)
        case .pointElement(_, let label):
            guard let p = center else { return nil }
            return GuideMark(kind: "point", point: p, rect: area ?? CGRect(origin: p, size: .zero), label: label)
        case .circle(let x, let y, let r):
            guard let mm = m, let p = g(x, y) else { return nil }
            let rad = Double(r) * mm.display.widthPt / Double(mm.shotW)
            return GuideMark(kind: "circle", point: p, rect: CGRect(x: p.x - rad, y: p.y - rad, width: 2 * rad, height: 2 * rad))
        case .arrow(let x1, let y1, let x2, let y2):
            guard let a = g(x1, y1), let b = g(x2, y2) else { return nil }
            return GuideMark(kind: "arrow", point: b, rect: CGRect(origin: a, size: CGSize(width: b.x - a.x, height: b.y - a.y)))
        case .highlight(let x, let y, let w, let h):
            guard let a = g(x, y), let b = g(x + w - 1, y + h - 1) else { return nil }
            return GuideMark(kind: "highlight", rect: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
        case .clearInk:
            return GuideMark(kind: "clear")
        default:
            return nil
        }
    }

    /// Draw a point or ink line. The overlay flies, the real pointer never moves.
    func show(_ c: Command, mapping: Mapping?, outcome out: ExecOutcome) {
        guard let mark = Self.mark(for: c, mapping: mapping, area: out.area, at: out.cursor) else { return }
        events.guide(mark)
        guard let o = overlay else { return }
        let until = BuddyModel.now + BuddyModel.guideInkSeconds
        let color = Theme.Palette.canopy
        let clip = inkClip(mapping)
        switch mark.kind {
        case "clear":
            o.model.clearInk()
        case "point":
            if let p = mark.point {
                let speed = inFlight.flatMap { connection.local?.motionSpeed(for: $0.cmd_id) }
                o.model.point(to: p, speed: speed)
            }
            if let label = mark.label, !label.isEmpty, let r = mark.rect {
                o.model.draw(.init(shape: "label", rect: r, color: color, until: until, text: label))
            }
            if let r = mark.rect, r.width > 2, r.height > 2 {  // an element: outline it too
                o.model.draw(.init(shape: "highlight", rect: r, color: color, until: until, clip: clip))
            }
        case "arrow":
            if let r = mark.rect, let p = mark.point {
                o.model.draw(.init(shape: "arrow", rect: CGRect(origin: r.origin, size: .zero), color: color, until: until, end: p, clip: clip))
            }
        default:
            if let r = mark.rect { o.model.draw(.init(shape: mark.kind, rect: r, color: color, until: until, clip: clip)) }
        }
    }

    // MARK: - Commands

    func staleTarget(_ cmd: WireCommand, _ command: Command) -> Bool {
        guard let seq = cmd.frame_seq else { return false }
        if connection.url.scheme == "native", command.point == nil, !command.isGuideSafe {
            guard ledger.contains(seq), let mapping = frames[seq], mapping == latest else { return true }
            return history.entries.contains { $0.seq > seq && $0.changedRect?.isEmpty != true }
        }
        guard let point = command.point else { return false }
        guard ledger.contains(seq), let mapping = frames[seq], mapping == latest else { return true }
        let now = clock.now()
        if history.isStale(seq: seq, now: now, point: point) { return true }
        if case .drag(_, _, let x, let y) = command {
            return history.isStale(seq: seq, now: now, point: (x, y))
        }
        return false
    }

    private func openInBrowser(_ site: WebDestination, command: WireCommand, backend: Executor, ticket: UUID) {
        // A default browser may be outside the shared application's scope.
        guard config.captureMode == .screen, config.targetApp == nil, backend.mode != .guide else {
            finish(command, ExecOutcome(ok: false, error: "off_target_app", via: "none"))
            return
        }
        guard backend.mode != .dryRun else {
            finish(command, ExecOutcome(ok: true, via: "dry-run"))
            return
        }
        let complete: (Bool?) -> Void = { [weak self] accepted in
            guard let self, self.generation == ticket, self.inFlight?.cmd_id == command.cmd_id else { return }
            self.browserTimeout?.cancel()
            self.browserTimeout = nil
            let error = accepted == nil ? "handoff_timeout" : "browser_rejected"
            self.finish(command, ExecOutcome(ok: accepted == true, error: accepted == true ? nil : error,
                                           via: "workspace", observed: accepted == true ? ["handoff": "accepted"] : [:]))
        }
        let timeout = DispatchWorkItem { complete(nil) }
        browserTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + browserDeadline, execute: timeout)
        openWebsite(site.url) { complete($0) }
    }

    /// Run queued commands one at a time; acknowledge each.
    func pump() {
        guard inFlight == nil, !queue.isEmpty else { return }
        let cmd = queue.removeFirst()
        inFlight = cmd
        busy = true
        guard let backend = backend(for: cmd) else {
            finish(cmd, ExecOutcome(ok: false, error: "mode_unavailable", via: "none"))
            return
        }
        events.commandStarted(cmd)
        let ticket = generation
        let mapping = cmd.frame_seq.flatMap { frames[$0] } ?? latest
        let parsed = CommandParser.parse(cmd.line, width: mapping?.shotW, height: mapping?.shotH)
        guard let p = parsed, let command = p.command else {
            var reason = "unparsed"
            if case .rejected(let r)? = parsed?.result { reason = r }
            finish(cmd, ExecOutcome(ok: false, error: "bad_command: \(reason)", via: "none"))
            return
        }
        // Both kinds of open require the locally bound destination, not a pixel target.
        if let destination = connection.local?.approvedDestination(for: cmd.cmd_id, command: command) {
            switch destination {
            case .web(let site):
                openInBrowser(site, command: cmd, backend: backend, ticket: ticket)
            case .application(let app):
                work.async { [weak self] in
                    let outcome = app.execute(using: backend)
                    DispatchQueue.main.async {
                        guard let self, self.generation == ticket else { return }
                        self.finish(cmd, outcome)
                    }
                }
            }
            return
        }
        if command.element != nil {
            runElement(cmd, command, backend: backend, ticket: ticket)
            return
        }
        if staleTarget(cmd, command) {
            finish(cmd, ExecOutcome(ok: false, error: "stale_target", via: "none"))
            return
        }
        // Never block the serial input queue (and therefore Stop) on a wait.
        if case .wait(let ms) = command {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { [weak self] in
                guard let self, self.generation == ticket else { return }
                self.finish(cmd, ExecOutcome(ok: true, via: "noop", postedAt: self.clock.now()))
            }
            return
        }
        if command.isShow {
            // Point and ink: the executor checks the mode (and posts nothing),
            // then the overlay shows it; the ack does not wait for the flight.
            let out = backend.execute(command, mapping: mapping)
            if out.ok { show(command, mapping: mapping, outcome: out) }
            finish(cmd, out)
            return
        }
        // The Drop flies to the target first; the action fires on landing.
        var target: CGPoint?
        if let pt = command.point, let m = mapping {
            let g = m.toGlobal(Double(pt.x), Double(pt.y))
            target = CGPoint(x: g.x, y: g.y)
        }
        let run = { [weak self] in
            guard let self, self.generation == ticket else { return }
            if self.staleTarget(cmd, command) {
                self.finish(cmd, ExecOutcome(ok: false, error: "stale_target", via: "none"))
                return
            }
            self.work.async {
                let out = backend.execute(command, mapping: mapping, modifier: cmd.modifier)
                DispatchQueue.main.async {
                    if self.generation == ticket { self.finish(cmd, out) }
                }
            }
        }
        if let o = overlay, let t = target, config.flyBeforeActing {
            o.model.fly(to: t) { run() }
        } else {
            run()
        }
    }

    /// What the brain gets for one command: `error` and `observed` only,
    /// never `localNote`.
    /// `press #N` and friends: resolve N in the table the brain named, then
    /// re-read and act on the executor's queue (never on the main thread).
    func runElement(_ cmd: WireCommand, _ command: Command, backend: Executor, ticket: UUID) {
        if connection.url.scheme == "native", let ref = cmd.element, ref.n == command.element,
           let direct = directTargets.removeValue(forKey: ref.table) {
            guard !staleTarget(cmd, command), let seq = cmd.frame_seq, ledger.contains(seq),
                  let m = frames[seq], m == latest else {
                finish(cmd, ExecOutcome(ok: false, error: "stale_target", via: "none"))
                return
            }
            // Direct AX actions need no simulated mouse movement or wait.
            if config.flyBeforeActing, !command.isShow, let center = direct.snapshot.center {
                overlay?.model.fly(to: CGPoint(x: center.x, y: center.y))
            }
            let cancellation = Progress(totalUnitCount: 1)
            directWork = cancellation
            work.async { [weak self] in
                let out = direct.execute(command, using: backend, mapping: m, cancellation: cancellation)
                DispatchQueue.main.async {
                    guard let self, self.generation == ticket else { return }
                    self.directWork = nil
                    if out.ok, command.isShow { self.show(command, mapping: m, outcome: out) }
                    self.finish(cmd, out)
                }
            }
            return
        }
        guard let ref = cmd.element, ref.n == command.element, let entry = tables.lookup(table: ref.table, n: ref.n) else {
            // An unknown or dropped table: the brain replans on a newer one.
            finish(cmd, ExecOutcome(ok: false, error: "stale_target", via: "none"))
            return
        }
        let mapping = latest
        let run = { [weak self] in
            guard let self, self.generation == ticket else { return }
            self.work.async {
                let out = backend.executeElement(command, node: entry.ref, expected: entry.snapshot, mapping: mapping)
                DispatchQueue.main.async {
                    guard self.generation == ticket else { return }
                    if out.ok, command.isShow { self.show(command, mapping: mapping, outcome: out) }
                    self.finish(cmd, out)
                }
            }
        }
        if let o = overlay, let c = entry.snapshot.center, config.flyBeforeActing, !command.isShow {
            o.model.fly(to: CGPoint(x: c.x, y: c.y)) { run() }
        } else {
            run()
        }
    }

    func commandResult(_ cmd: WireCommand, _ out: ExecOutcome) -> CommandResult {
        var obs = out.observedJSON
        if case .object(var o) = obs, !out.planned.isEmpty, config.mode == .dryRun {
            o["planned"] = .array(out.planned.prefix(12).map { .string($0.describe) })
            obs = .object(o)
        }
        if case .object(var o) = obs, out.ok {
            let ticks = mach_absolute_time()
            o["completed_ticks"] = .string(String(ticks))
            if out.via != "dry-run" && out.via != "noop" { capturer?.requestEvidence(after: ticks) }
            obs = .object(o)
        }
        return CommandResult(cmdID: cmd.cmd_id, ok: out.ok, at: out.postedAt ?? clock.now(), error: out.error, observed: obs)
    }

    func finish(_ cmd: WireCommand, _ out: ExecOutcome) {
        guard inFlight?.cmd_id == cmd.cmd_id else { return }  // NACKed meanwhile
        inFlight = nil
        busy = !queue.isEmpty
        send(EventType.commandResults, CommandResults(results: [commandResult(cmd, out)]))
        // The local note may name another app: log and show it, never send it.
        // While the model may see Freefall the pill can land in a frame, so
        // it then shows the error without the name.
        if let note = out.localNote {
            events.log("cmd \(cmd.cmd_id): \(note)")
            if let o = overlay { o.model.showError(o.visibleToCapture ? "Blocked by another app" : note) }
        }
        events.commandDone(cmd, out)
        if !queue.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.pump() }
        }
    }

    // MARK: - Stop paths

    func userInput(_ d: InputArbiter.Decision) {
        switch d {
        case .ignore: return
        case .interrupt: halt(nack: .userInput)
        case .killAll:
            halt(nack: .escape)
            stopped = true
            overlay?.model.set(state: .paused, text: "Stopped")
        }
    }

    public func userStop() {
        stopped = true
        halt(nack: .escape)
    }

    /// Cancel pending work, release held input, tell the brain.
    func halt(nack scope: NackScope?) {
        let ids = ([inFlight] + queue.map { Optional($0) }).compactMap { $0?.cmd_id }
        queue.removeAll()
        ledger.cancel()
        browserTimeout?.cancel()
        browserTimeout = nil
        directWork?.cancel()
        directWork = nil
        directTargets.removeAll()
        preparedDirect = nil
        overlay?.model.clearCommandPreview()
        if scope == .escape {
            voice.flush()
            escapePressed()
        }
        if scope != nil || inFlight != nil { overlay?.model.cancelFlight() }
        inFlight = nil
        busy = false
        generation = UUID()
        let released = work.sync {
            simulation.releaseAll()
            return executor.releaseAll()
        }
        guard let scope else { return }
        if !ids.isEmpty || scope == .escape || !released.isEmpty || connection.url.scheme == "native" {
            send(EventType.inputNack, InputNack(scope: scope, cmdIDs: ids, released: released))
            events.log("nack \(scope.rawValue) cmds=\(ids) released=\(released)")
        }
    }

    /// Release held keys and buttons if the process dies with them down.
    func installCrashRelease() {
        ClientSession.current = self
        atexit { ClientSession.current?.executor.releaseAll() }
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig) { s in
                ClientSession.current?.executor.releaseAll()
                signal(s, SIG_DFL)
                raise(s)
            }
        }
    }

    nonisolated(unsafe) static weak var current: ClientSession?
}
