import AppKit
import AVFoundation
import Combine
import CryptoKit
import FreefallClient
import FreefallCore
import Security

/// One executed line and its six clocks (ms), for the popover and History.
struct Step: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case done, active, waiting, todo, failed }
    var id: String  // cmd_id
    var line: String
    var text: String  // plain words: "Typed \"Jev\""
    var status: Status
    var ok = true
    var via = ""
    var see: Double?, send: Double?, think: Double?, act: Double?, app: Double?, check: Double?
    var first_action_ms: Double?, speech_to_action_ms: Double?, verified_ms: Double?, preview_ms: Double?
    var waitedMs: Double?  // confirmation wait inside Act
    var totalMs: Double { [see, send, think, act, app, check].compactMap { $0 }.reduce(0, +) }
}

struct TaskRecord: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var state: String  // active | queued | done | stopped
    var started: Date
    var ended: Date?
    var mode: String
    var notes: [String] = []
    var steps: [Step] = []
    var recoveryScope: String?
    var checkpoint: TaskCheckpoint?
    var receipts: String { journal.suffix(12).joined(separator: ", ") }
    var duration: Double { (ended ?? Date()).timeIntervalSince(started) }
    var landed: Bool { state == "done" }
}

enum ConnectionStatus: Equatable { case off, connecting, connected, unreachable(String) }

/// App-wide state. Settings persist in UserDefaults, history in Application
/// Support, API keys in the Keychain (never in files).
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var mode: InputMode {
        didSet {
            defaults.set(mode.rawValue, forKey: "mode")
            guard mode != oldValue else { return }
            endLive(notify: true)
            guard let active = session else { return }
            // A request queued in Guide must never run under a more permissive mode.
            let reconnect = status == .connected || status == .connecting
            pendingText.removeAll()
            interruptHistory()
            active.close()
            session = nil
            status = .off
            label = .idle
            brainNote = nil
            if reconnect { connect() }
        }
    }
    @Published private var savedBrainURL: String?
    var brainURL: String {
        get { BrainLaunch.sessionAddress(saved: savedBrainURL, provider: provider, nativeBuild: BrainConnection.nativeBuild) }
        set {
            savedBrainURL = newValue
            defaults.set(newValue, forKey: "brainURL")
        }
    }
    @Published var provider: String { didSet { defaults.set(provider, forKey: "provider") } }
    @Published var model: String { didSet { defaults.set(model, forKey: "model") } }
    @Published var driveConsent: Bool { didSet { defaults.set(driveConsent, forKey: "driveConsent"); if !driveConsent && mode == .drive { mode = .background } } }
    /// Ask before sending, deleting, paying or entering credentials (default
    /// on). Off: Freefall never asks. Sent to the brain in session.create.
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky"); captureChanged(oldValue != confirmRisky) } }
    @Published var countdown: Int { didSet { defaults.set(countdown, forKey: "countdown") } }
    @Published var showBuddy: Bool { didSet { defaults.set(showBuddy, forKey: "showBuddy"); overlay.model.visible = showBuddy } }
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "speed"); overlay.model.setCursorSpeed(speed) } }
    @Published var letModelSeeFreefall: Bool { didSet { defaults.set(letModelSeeFreefall, forKey: "seeFreefall") } }
    // Disclosure is the final setup step. The exercises that follow are optional.
    // A change of recipients still goes through connect()'s separate consent gate.
    var onboarded: Bool { setup.isComplete(consent: consent) }
    let setup = SetupProgress(defaults: .standard)
    /// `screen` (default): the whole display goes to the model. `app`: Private
    /// mode, only `privateApp`'s windows.
    @Published var captureMode: CaptureMode { didSet { defaults.set(captureMode.rawValue, forKey: "captureMode"); captureChanged(oldValue != captureMode) } }
    @Published var privateApp: String { didSet { defaults.set(privateApp, forKey: "privateApp"); captureChanged(oldValue != privateApp && captureMode == .app) } }
    /// The companies the user accepted in the disclosure (what Freefall
    /// sends, and to whom). Stored as a set, so turning Live on or switching
    /// the model to a company not in it asks again before any frame or audio
    /// goes there.
    @Published var consent: Disclosure.Consent {
        didSet { defaults.set(consent.stored, forKey: "disclosureRecipients") }
    }
    /// Live was asked for, but its company is not accepted yet: the
    /// disclosure names it, and accepting turns Live on.
    @Published var wantsLive = false
    /// Who receives data right now (with the Live model while Live is on or asked for).
    var shownRecipients: [String] { recipients(includeLive: live || wantsLive) }
    /// Accepted, and the acceptance covers everyone who would receive data now.
    /// No frame is sent before this (connect() waits for it).
    var disclosureAccepted: Bool { consent.covers(shownRecipients) }
    /// Set when something wanted to connect before the disclosure was accepted.
    @Published var needsDisclosure = false
    /// Shows the disclosure window (set by the app delegate).
    var showDisclosure: () -> Void = {}

    @Published var autoStartBrain: Bool { didSet { defaults.set(autoStartBrain, forKey: "autoStartBrain") } }
    /// How much pointer motion counts as "you took control" in Drive and Dry-run.
    @Published var pointerTolerance: PointerTolerance {
        didSet {
            defaults.set(pointerTolerance.rawValue, forKey: "pointerTolerance")
            if pointerTolerance != oldValue, session != nil { connect() }  // the input tap reads it at session start
        }
    }

    // Spoken replies (Settings > Voice). Applied to the next session.
    @Published var voiceOn: Bool { didSet { defaults.set(voiceOn, forKey: "voiceOn"); speechChanged() } }
    @Published var voiceEngine: SpeechSettings.Engine { didSet { defaults.set(voiceEngine.rawValue, forKey: "voiceEngine"); speechChanged() } }
    @Published var voiceName: String { didSet { defaults.set(voiceName, forKey: "voiceName"); speechChanged() } }
    @Published var voiceRate: Double { didSet { defaults.set(voiceRate, forKey: "voiceRate"); speechChanged() } }

    var speechSettings: SpeechSettings {
        SpeechSettings(enabled: voiceOn, engine: voiceEngine, voice: voiceName.isEmpty ? nil : voiceName, rate: voiceRate)
    }

    /// The running session keeps its engine; swap it for the new settings.
    func speechChanged() {
        session?.setSpeech(speechSettings, key: { KeychainStore.read(account: "OPENAI_API_KEY") })
    }

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle
    @Published var tasks: [TaskRecord] = []
    @Published var draft = ""
    @Published var listening = false
    @Published var useLocalSpeech: Bool {
        didSet {
            defaults.set(useLocalSpeech, forKey: "useLocalSpeech")
            guard oldValue != useLocalSpeech, usesHTTPPlanner else { return }
            endLive(notify: true)
            brainSettingsChanged()
        }
    }
    var usesHTTPPlanner: Bool {
        guard let url = BrainLaunch.sessionURL(brainURL) else { return false }
        return ["native://planner", "native://ollama"].contains(url.absoluteString)
    }
    var realtimeModel: String { model.hasPrefix("gpt-realtime") ? model : "gpt-realtime-2.1" }
    var voiceRoute: String {
        if brainURL.trimmingCharacters(in: .whitespacesAndNewlines) == "native://openai" {
            return "OpenAI Realtime · " + realtimeModel
        }
        if usesHTTPPlanner { return useLocalSpeech ? "Cohere · on this Mac" : "Voice off · Settings → Voice" }
        return LiveProviders.forApp(liveProvider)
    }
    @Published var live = false
    @Published var liveDetail: String?
    @Published var voiceFeedback: String?
    @Published var activityDetail: String?
    @Published var liveProvider: String { didSet { defaults.set(liveProvider, forKey: "liveProvider") } }
    /// One line about the brain: who runs it, or what went wrong, in plain words.
    @Published var brainNote: String?
    /// "Use my ChatGPT plan": is the user's Codex CLI there and signed in (category only).
    @Published var chatgptSignIn: ChatGPTPlan.SignIn = .unchecked
    /// The first-run dry run: nil = not run, else what happened.
    @Published var demo: DemoState = .idle

    enum DemoState: Equatable { case idle, running, done(planned: Int, said: String), failed(String) }

    let defaults = UserDefaults.standard
    let overlay = OverlayController()
    let brain = BrainProcess()
    var pendingText: [String] = []
    @Published var recordingNotice = ""
    let recordings = TaskRecordings()
    var historyWritable = true
    var selectedWork: String?
    var pendingWork: (id: String, expectedTitle: String)?
    var recentPicture: Data?
    var connectedScope: String?
    private var connectedModel: [String] = []
    private var scopeSettings: [String] {
        [brainURL, providerSpec, effectiveMode.rawValue, captureMode.rawValue, captureMode == .app ? privateApp : ""]
    }
    private func scopeDigest(_ settings: [String]) -> String {
        // Preserve the digest format of pre-checkpoint history.
        Data(SHA256.hash(data: (try? JSONEncoder().encode(connectedModel + settings)) ?? Data())).base64EncodedString()
    }
    var recoveryScope: String { scopeDigest(scopeSettings) }

    func interruptHistory() {
        recordings.stop()
        recordingNotice = ""
        pendingWork = nil
        recentPicture = nil
        for i in tasks.indices where tasks[i].state == "active" {
            tasks[i].changed()
            tasks[i].state = "interrupted"
            tasks[i].ended = Date()
        }
        persistHistory()
    }
    var forcedMode: InputMode?
    var session: ClientSession?
    let mic = MicStreamer()
    var audioSeq: UInt32 = 0
    var confirmStarted: [String: Date] = [:]

    init() {
        let d = UserDefaults.standard
        mode = InputMode(rawValue: d.string(forKey: "mode") ?? "") ?? .background
        savedBrainURL = d.string(forKey: "brainURL")
        provider = d.string(forKey: "provider") ?? "OpenAI"
        model = d.string(forKey: "model") ?? BrainLaunch.provider(named: d.string(forKey: "provider") ?? "OpenAI").defaultModel
        driveConsent = d.bool(forKey: "driveConsent")
        confirmRisky = d.object(forKey: "confirmRisky") as? Bool ?? true
        countdown = d.object(forKey: "countdown") as? Int ?? 3
        showBuddy = d.object(forKey: "showBuddy") as? Bool ?? true
        speed = d.object(forKey: "speed") as? Double ?? 0.5
        letModelSeeFreefall = d.bool(forKey: "seeFreefall")
        captureMode = CaptureMode(rawValue: d.string(forKey: "captureMode") ?? "") ?? .defaultMode
        privateApp = d.string(forKey: "privateApp") ?? ""
        consent = Disclosure.Consent()
        useLocalSpeech = d.bool(forKey: "useLocalSpeech")
        liveProvider = LiveProviders.forApp(d.string(forKey: "liveProvider"))
        autoStartBrain = d.object(forKey: "autoStartBrain") as? Bool ?? true
        voiceOn = d.object(forKey: "voiceOn") as? Bool ?? true
        voiceEngine = SpeechSettings.Engine(rawValue: d.string(forKey: "voiceEngine") ?? "") ?? .system  // cloud is opt-in
        voiceName = d.string(forKey: "voiceName") ?? ""
        voiceRate = d.object(forKey: "voiceRate") as? Double ?? 0.5
        pointerTolerance = PointerTolerance(rawValue: d.string(forKey: "pointerTolerance") ?? "") ?? .standard
        do { tasks = try HistoryStore.load() }
        catch { historyWritable = false }
        if current != nil { interruptHistory() }
        // Before the set existed a plain flag was stored. An old `true`
        // counts as accepted for the current recipients (Live off): turning
        // Live on, or a new company, asks again.
        consent = Disclosure.Consent.load(stored: d.stringArray(forKey: "disclosureRecipients"),
                                          legacyAccepted: d.bool(forKey: "disclosureAccepted"),
                                          legacyRecipients: { self.recipients(includeLive: false) })
        if d.object(forKey: "disclosureAccepted") != nil {
            d.set(consent.stored, forKey: "disclosureRecipients")
            d.removeObject(forKey: "disclosureAccepted")
        }
    }

    var providerSpec: String { BrainLaunch.spec(provider: provider, model: model) }

    // MARK: - What leaves the Mac

    /// Who receives data: the model's company, the Live model's (only while
    /// Live is on), and OpenAI when its key is saved (speech-to-text and the
    /// safety check).
    func recipients(includeLive: Bool) -> [String] {
        if let url = BrainLaunch.sessionURL(brainURL), url.scheme == "native" {
            if url.host == "openai" { return ["OpenAI"] }
            return Disclosure.recipients(provider: provider, model: model, liveProvider: nil,
                                         openAIKey: voiceOn && voiceEngine == .openai)
        }
        if let url = BrainLaunch.sessionURL(brainURL), url.scheme == "rtc+https", let host = url.host {
            return ["WebRTC peer at " + host]
        }
        return Disclosure.recipients(provider: provider, model: model, liveProvider: includeLive ? LiveProviders.forApp(liveProvider) : nil,
                              openAIKey: KeychainStore.has(account: "OPENAI_API_KEY"), localBaseURL: localBaseURL)
    }

    /// Where the Local (Ollama) model runs, as the brain will read it.
    var localBaseURL: String? {
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/freefall/config.toml")
        return Disclosure.ollamaBaseURL(env: ProcessInfo.processInfo.environment,
                                        configText: try? String(contentsOf: config, encoding: .utf8))
    }

    var disclosureText: String { Disclosure.firstRun(recipients: shownRecipients) }

    /// The app Private mode shares, nil when none is picked.
    var sharedApp: String? { privateApp.isEmpty ? nil : privateApp }

    /// Something is going out right now: a task or a confirmation, push to
    /// talk, or Live. Otherwise frames stay with the brain on this Mac.
    var isSharingNow: Bool { session?.connection.usesVideo == true || live || listening || label != .idle }

    /// The streaming indicator line, while connected.
    var sendingText: String {
        Disclosure.indicator(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: live),
                             active: isSharingNow)
    }

    /// Apps Private mode can share: running apps with a Dock icon, not Freefall.
    static func shareableApps() -> [String] {
        let own = ProcessInfo.processInfo.processIdentifier
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .compactMap(\.localizedName)
        return Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// A capture change takes effect on a fresh session.
    func captureChanged(_ changed: Bool) {
        guard changed, session != nil else { return }
        connect()
    }

    func acceptDisclosure() {
        let wanted = needsDisclosure  // something tried to connect before
        let liveWanted = wantsLive
        consent.accept(shownRecipients)
        setup.clearCheckpoint()
        needsDisclosure = false
        wantsLive = false
        if liveWanted {
            setLive(true)  // connects too when needed
        } else if wanted || !pendingText.isEmpty || demo == .running {
            connect()
        }
    }

    /// Shown under the disclosure when it comes back: the companies added
    /// since the user last agreed (nil on the first run).
    var disclosureNewLine: String? {
        consent.accepted == nil ? nil : Disclosure.newRecipientsLine(consent.unaccepted(shownRecipients))
    }

    var menuBarTitle: String {
        recordingNotice + Disclosure.menuBarTitle(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: live),
                                active: isSharingNow)
    }

    /// What the session gets: Demo forces dry run whatever the mode switch says.
    var effectiveMode: InputMode {
        BrainLaunch.effectiveMode(requested: forcedMode ?? mode, provider: provider, driveConsent: driveConsent)
    }

    /// Keychain accounts handed to the brain we start, as environment variables
    /// of that process only: the selected provider's, the Live model's, and
    /// OpenAI's (speech-to-text, safety checker). Read only for our own brain.
    var keyAccountsForBrain: [String] {
        BrainLaunch.brainKeyAccounts(provider: provider, liveProvider: LiveProviders.forApp(liveProvider))
    }

    /// What to say when the app uses a brain it did not start.
    var externalBrainNote: String {
        let account = BrainLaunch.provider(named: provider).keyAccount
        return BrainLaunch.externalBrainNote(brainURL: brainURL, provider: provider,
                                             keySaved: account.map { KeychainStore.has(account: $0) } ?? false)
    }

    /// Plain-words check before a real run: does the picked provider have a key?
    var missingKey: String? {
        let p = BrainLaunch.provider(named: provider)
        guard let account = p.keyAccount, !KeychainStore.has(account: account) else { return nil }
        return "\(p.name) needs a key. Paste it in Settings > Models."
    }

    var current: TaskRecord? { tasks.first { $0.state == "active" } }
    var recent: [TaskRecord] { Array(tasks.filter { $0.state != "active" }.prefix(3)) }

    // MARK: - Session

    private var connectionAttempt = UUID()

    /// Start the local brain if needed (and allowed), then open the session.
    func connect() {
        recordings.stop()
        recordingNotice = ""
        pendingWork = nil
        recentPicture = nil
        let attempt = UUID()
        connectionAttempt = attempt
        if current != nil { interruptHistory() }
        session?.close()
        session = nil
        // Nothing is captured or sent before the user accepted the disclosure.
        guard disclosureAccepted else {
            endLive(notify: false)
            status = .off
            needsDisclosure = true
            showDisclosure()
            return
        }
        guard let url = BrainLaunch.sessionURL(brainURL) else {
            let why = "Check the server address in Settings > Brain."
            status = .unreachable(why)
            brainNote = why
            failPending(why)
            return
        }
        status = .connecting
        if url.scheme == "native" {
            brainNote = url.host == "openai" ? "Using OpenAI Realtime over WebRTC." : "Using the built-in task planner."
            openSession(at: url)
            return
        }
        guard autoStartBrain, BrainLaunch.localEndpoint(url.absoluteString) != nil else {
            brainNote = brain.running ? nil : externalBrainNote  // keys are never pushed to a brain we did not start
            openSession(at: url)
            return
        }
        brainNote = brain.running ? nil : "Starting the brain"
        let accounts = keyAccountsForBrain
        brain.ensure(brainURL: url.absoluteString, providerSpec: providerSpec, keys: { KeychainStore.keys(for: accounts) }) { [weak self] outcome in
            // A newer connect() owns the session now; this completion is stale.
            guard let self, self.connectionAttempt == attempt else { return }
            switch outcome {
            case .started:
                self.brainNote = nil
                self.openSession(at: url)
            case .alreadyRunning:
                self.brainNote = self.brain.running ? nil : self.externalBrainNote
                self.openSession(at: url)
            case .failed(let why):
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
            }
        }
    }

    /// A key or the model changed: restart the brain we started so it picks them up.
    func brainSettingsChanged() {
        // A new provider needs a new explicit mic click.
        endLive(notify: true)
        guard brain.running else {
            if session != nil { connect() }  // re-apply the effective mode (Demo = dry run)
            return
        }
        DispatchQueue.global().async { [self] in
            brain.stop()
            DispatchQueue.main.async { self.connect() }
        }
    }

    func failPending(_ why: String) {
        endLive(notify: false)
        pendingText.removeAll()
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil  // the next session uses the mode the user picked
        }
    }

    func openSession(at url: URL) {
        session?.close()
        connectedScope = nil
        var cfg = SessionConfig()
        cfg.brainURL = url
        if provider == "Local", url.absoluteString == "native://ollama" {
            cfg.localModel = model.isEmpty ? BrainLaunch.provider(named: provider).defaultModel : model
        }
        if provider == "OpenAI", url.absoluteString == "native://openai" {
            cfg.localModel = realtimeModel
            cfg.nativeKey = { KeychainStore.read(account: "OPENAI_API_KEY") }
        }
        if url.absoluteString == "native://planner" {
            let selection = BrainLaunch.provider(named: provider)
            cfg.nativeVendor = selection.vendor
            cfg.localModel = model.isEmpty ? selection.defaultModel : model
            if let account = selection.keyAccount {
                cfg.nativeKey = { KeychainStore.read(account: account) }
            }
        }
        cfg.useLocalSpeech = usesHTTPPlanner && useLocalSpeech
        cfg.mode = effectiveMode
        cfg.driveConsent = driveConsent
        cfg.captureMode = captureMode
        cfg.targetApp = captureMode == .app ? sharedApp : nil  // Private mode: input and capture stay in that app
        cfg.confirmations = confirmRisky
        cfg.captureEnabled = disclosureAccepted
        cfg.pointerTolerance = pointerTolerance
        cfg.capture.includeOwnWindows = letModelSeeFreefall
        overlay.setVisibleToCapture(letModelSeeFreefall)
        cfg.speakLive = true
        cfg.speech = speechSettings
        // Read only when the cloud voice is picked; it stays in this process.
        cfg.speechKey = { KeychainStore.read(account: "OPENAI_API_KEY") }
        overlay.model.setCursorSpeed(speed)
        let boundSettings = scopeSettings
        let s = ClientSession(config: cfg, overlay: overlay)
        s.events.connected = { [weak self, weak s] created in
            guard let self, let s, self.session === s else { return }
            self.connectedModel = [created.provider ?? "", created.decider ?? ""]
            let boundScope = self.scopeDigest(boundSettings)
            if self.connectedScope != boundScope { self.selectedWork = nil }
            self.connectedScope = boundScope
            self.status = .connected
            let queued = self.pendingText
            self.pendingText.removeAll()
            queued.forEach { self.submit($0, to: s) }
            if self.live { s.startLive(provider: LiveProviders.forApp(self.liveProvider)) }  // a reconnect keeps Live on
        }
        s.events.disconnected = { [weak self, weak s] why in
            // A session we closed on purpose (reconnect, demo) reports late; ignore it.
            guard let self, let s, self.session === s else { return }
            self.interruptHistory()
            self.status = .unreachable(why)
            self.brainNote = why
            self.failPending(why)
        }
        s.events.liveState = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.liveDetail = l.error ?? l.provider.map { provider in
                let name = String(provider.split(separator: ":").last ?? "")
                return name + (l.fps.map { " · \(Int($0.rounded())) fps" } ?? "")
            }
            if !l.on && self.live { self.endLive(notify: false) }
        }
        s.events.say = { [weak self, weak s] text in
            guard let self, self.session === s else { return }
            self.demoSaid = text
            if self.live { self.voiceFeedback = text }
        }
        s.events.liveTranscript = { [weak self, weak s] transcript in
            guard let self, self.session === s, self.live else { return }
            self.voiceFeedback = transcript.role == "agent" ? transcript.text : nil
        }
        s.events.label = { [weak self, weak s] l in
            guard let self, self.session === s else { return }
            self.activityDetail = l.detail
            let next = BuddyState(label: l.label)
            self.label = next == .listening && !self.live && !self.listening ? .idle : next
        }
        s.events.task = { [weak self, weak s] t in
            guard let self, let s, self.session === s, let id = s.sessionID else { return }
            var local = t
            local.task_id = id + "/" + t.task_id
            local.parent_task_id = s.connection.url.scheme == "native" ? t.parent_task_id.map { id + "/" + $0 } : nil
            self.taskUpdated(local)
        }
        s.events.frame = { [weak self, weak s] f in
            guard let self, self.session === s else { return }
            self.recentPicture = f.jpeg.isEmpty ? nil : f.jpeg
            self.recordings.append(f)
        }
        s.events.error = { [weak self, weak s] error in
            guard let self, self.session === s else { return }
            self.pendingWork = nil
            if self.live { self.voiceFeedback = error.message }
        }
        s.events.commandStarted = { [weak self, weak s] c in
            guard let self, self.session === s, let i = self.tasks.firstIndex(where: { $0.state == "active" }) else { return }
            self.tasks[i].changed()
            self.tasks[i].steps.append(Step(id: c.cmd_id, line: c.line, text: "Awaiting result", status: .waiting, ok: false))
            self.persistHistory()
        }
        s.events.commandDone = { [weak self, weak s] c, out in
            guard let self, self.session === s else { return }
            self.commandDone(c, out)
        }
        s.events.clock = { [weak self, weak s] c in
            guard let self, self.session === s else { return }
            self.clock(c)
        }
        s.events.log = { NSLog("Freefall: %@", $0) }
        status = .connecting
        session = s
        s.start()
    }

    func submit(_ text: String, to session: ClientSession) {
        if !handleWorkCommand(text, session: session) { session.sendText(text) }
    }

    /// History can include model-supplied titles. They must never run a local
    /// slash command, open a file picker, or change recording state on replay.
    func replay(_ title: String) {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else {
            overlay.model.showError("Type this request manually")
            return
        }
        ask(title)
    }

    func ask(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if current == nil, CursorTour.requested(by: t) {
            previewCursor()
            draft = ""
            return
        }
        if handleRecordingCommand(t) { draft = ""; return }
        if effectiveMode == .dryRun, t.lowercased() == Self.instantDemoText, current == nil, !live, demo != .running {
            runInstantDemo()
            draft = ""
            return
        }
        if effectiveMode == .dryRun && !t.hasPrefix("/") {
            guard demo != .running else { return }
            demo = .idle
            if !ScreenCapturer.hasPermission && WebDestination.directRequest(t) == nil {
                demo = .failed(Self.screenAccessHint)
                return
            }
        }
        if let session, status == .connected, disclosureAccepted {
            submit(t, to: session)
        } else {
            // Sent once the session is up (the brain may take a few seconds to start).
            pendingText.append(t)
            if status != .connecting { connect() }
        }
        draft = ""
    }

    // MARK: - First-run dry run

    var demoSaid = ""
    var demoTaskID: String?

    static let screenAccessHint = "Allow Screen Recording for this Freefall build in System Settings, then reopen Freefall."

    func runDemo() {
        guard current == nil, demo != .running, !live else { return }
        demoInstant = false
        if !ScreenCapturer.hasPermission {
            demo = .failed(Self.screenAccessHint)
            return
        }
        if let missing = missingKey {
            demo = .failed(missing)
            return
        }
        demo = .running
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = ["Find the most obvious button on screen and say what it does. Dry run: do not change anything."]
        connect()
    }

    /// A local preview has no screenshot or model dependency. The display
    /// bounds suffice to plan the fixed scroll with the recording executor.
    var demoInstant = false
    static let instantDemoText = "scroll down"

    static func previewScroll(on display: DisplayGeometry) -> ExecOutcome {
        let w = max(1, Int(display.widthPt)), h = max(1, Int(display.heightPt))
        let mapping = Mapping(shotW: w, shotH: h, display: display)
        return Executor(mode: .dryRun).execute(.scroll(x: w / 2, y: h / 2, dx: 0, dy: -120), mapping: mapping)
    }

    func previewCursor() {
        guard current == nil, demo != .running else { return }
        if !showBuddy { showBuddy = true }
        overlay.model.playCursorDemo()
    }

    func runInstantDemo() {
        guard current == nil, demo != .running, !live else { return }
        demoInstant = true
        let result = Self.previewScroll(on: Displays.containing(Displays.pointer) ?? Displays.main)
        guard result.ok, result.via == "dry-run", !result.planned.isEmpty, let point = result.cursor else {
            demo = .failed("Could not plan the scroll on this display.")
            return
        }
        overlay.model.point(to: point, hold: 2)
        overlay.model.say("Scroll down here · Dry-run")
        demo = .done(planned: 1, said: showBuddy ? "Scroll simulated. No input sent." : "Scroll simulated. The virtual cursor is hidden in Settings.")
    }

    /// Called from task updates; finishes the demo and returns to the chosen mode.
    func demoProgress(_ t: TaskUpdated) {
        guard demo == .running else { return }
        if demoTaskID == nil { demoTaskID = t.task_id }
        guard t.task_id == demoTaskID, t.state == "done" || t.state == "stopped" else { return }
        let planned = tasks.first { $0.id == t.task_id }?.steps.count ?? 0
        demo = t.state == "done" ? .done(planned: planned, said: demoSaid)
            : .failed(t.notes?.last ?? "The dry run stopped before it finished.")
        forcedMode = nil
        // Keep the tested session in Dry-run. Reconnect only if the user's
        // chosen mode differs, and never loop back into a failed capture.
        if effectiveMode != .dryRun || t.state == "stopped" {
            session?.close()
            session = nil
            status = .off
            brainNote = nil
        }
    }

    func stop() {
        overlay.model.stopCursorDemo()
        recordings.stop()
        recordingNotice = ""
        pendingWork = nil
        pendingText.removeAll()  // a request still waiting for the brain is dropped too
        session?.userStop()
    }

    // MARK: - Live

    private var voiceConfigured: Bool {
        guard !usesHTTPPlanner || useLocalSpeech else {
            overlay.model.showError("Voice is off. Choose a voice provider in Settings → Voice.")
            return false
        }
        return true
    }

    /// Live on: the mic streams continuously to the live model, which watches
    /// the screen and acts through the same safety gate and modes.
    func setLive(_ on: Bool) {
        if !on { wantsLive = false; endLive(notify: true); return }
        guard !live, voiceConfigured else { return }
        // The Live model's company must be in what the user accepted; if it
        // is new, ask first (accepting turns Live on). No audio or frame before.
        guard consent.covers(recipients(includeLive: true)) else {
            wantsLive = true
            needsDisclosure = true
            showDisclosure()
            return
        }
        guard !listening, demo != .running else { return }
        session?.stopSpeaking()
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        mic.onChunk = { [weak self] c in
            guard let self, self.live else { return }
            self.recordings.appendMicrophone(c)
            self.audioSeq &+= 1
            self.session?.sendAudio(c, seq: self.audioSeq)
        }
        do { try mic.start() } catch {
            overlay.model.showError("Microphone unavailable")
            return
        }
        live = true
        overlay.model.setLiveCursor(true)
        if label == .idle { label = .listening }
        liveDetail = "Starting"
        if let session, status == .connected { session.startLive(provider: LiveProviders.forApp(liveProvider)) } else if status != .connecting { connect() }
        overlay.model.set(state: .listening)
    }

    func endLive(notify: Bool) {
        guard live else { return }
        live = false
        overlay.model.setLiveCursor(false)
        if label == .listening { label = .idle }
        liveDetail = nil
        voiceFeedback = nil
        mic.stop()
        if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .idle)
    }

    /// Push to talk: hold ⌃Space. In Live mode the mic is already open.
    func startListening() {
        session?.stopSpeaking()  // the talk shortcut silences Freefall at once
        guard !listening, !live, voiceConfigured else { return }
        guard disclosureAccepted else { needsDisclosure = true; showDisclosure(); return }
        if session == nil || status != .connected {
            if status != .connecting { connect() }
            if brainURL == "native://openai" {
                overlay.model.showError("Wait for Realtime, then hold to talk")
                return
            }
        }
        session?.resumeInput()
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        mic.onChunk = { [weak self] c in
            guard let self else { return }
            self.recordings.appendMicrophone(c)
            self.audioSeq &+= 1
            self.session?.sendAudio(c, seq: self.audioSeq)
        }
        do {
            try mic.start()
            listening = true
            overlay.model.set(state: .listening)
        } catch {
            overlay.model.showError("Microphone unavailable")
        }
    }

    func stopListening() {
        guard listening, !live else { return }
        mic.stop()
        listening = false
        session?.endAudio()
        overlay.model.set(state: .thinking)
    }

    // MARK: - Task bookkeeping

    func taskUpdated(_ t: TaskUpdated) {
        recordings.update(task: t.task_id, state: t.state)
        if let i = tasks.firstIndex(where: { $0.id == t.task_id }) {
            tasks[i].changed()
            tasks[i].state = t.state
            tasks[i].title = t.title
            if let n = t.notes { tasks[i].notes = n }
            if t.state == "done" || t.state == "stopped" { tasks[i].ended = tasks[i].ended ?? Date() }
            if t.state == "done" && selectedWork == tasks[i].shortID { selectedWork = nil }
        } else {
            var row = TaskRecord(id: t.task_id, title: t.title, state: t.state, started: Date(), mode: effectiveMode.rawValue,
                                 notes: t.notes ?? [], recoveryScope: connectedScope, checkpoint: TaskCheckpoint())
            if t.state == "active" {
                let requested = pendingWork.flatMap { $0.expectedTitle == t.title ? $0.id : nil }
                pendingWork = nil
                if let parent = t.parent_task_id ?? requested,
                   TaskSelection.inherit(parent: parent, into: &row, history: &tasks) {
                    selectedWork = row.shortID
                }
            }
            tasks.insert(row, at: 0)
        }
        persistHistory()
        if demo != .running, effectiveMode == .dryRun, t.state == "stopped", let reason = t.notes?.last {
            demo = .failed(reason)
        }
        demoProgress(t)
    }

    func commandDone(_ c: WireCommand, _ out: ExecOutcome) {
        guard let i = tasks.firstIndex(where: { $0.state == "active" }) else { return }
        tasks[i].changed()
        var s = Step(id: c.cmd_id, line: c.line, text: Step.words(for: c.line), status: out.ok ? .done : .failed, ok: out.ok, via: out.via)
        if let w = confirmStarted.removeValue(forKey: c.cmd_id) { s.waitedMs = Date().timeIntervalSince(w) * 1000 }
        if let j = tasks[i].steps.firstIndex(where: { $0.id == c.cmd_id }) { tasks[i].steps[j] = s } else { tasks[i].steps.append(s) }
        persistHistory()
    }

    func clock(_ c: ClockReport) {
        guard let sessionID = session?.sessionID else { return }
        for i in tasks.indices where tasks[i].id.hasPrefix(sessionID + "/") {
            if let j = tasks[i].steps.firstIndex(where: { $0.id == c.cmd_id }) {
                tasks[i].steps[j].first_action_ms = c.first_action_ms
                tasks[i].steps[j].speech_to_action_ms = c.speech_to_action_ms
                tasks[i].steps[j].verified_ms = c.verified_ms
                tasks[i].steps[j].preview_ms = c.preview_ms
                tasks[i].steps[j].see = c.obs
                tasks[i].steps[j].send = c.net
                tasks[i].steps[j].think = c.inf ?? c.line
                tasks[i].steps[j].act = c.disp
                tasks[i].steps[j].app = c.app
                tasks[i].steps[j].check = c.fb
                persistHistory()
                return
            }
        }
    }
}

extension Step {
    /// Plain words for a command line ("click 712 116" -> "Clicked").
    static func words(for line: String) -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        switch c {
        case .type(let t): return "Typed \"\(t)\""
        case .click: return "Clicked"
        case .double: return "Double-clicked"
        case .press(let k): return "Pressed \(k.joined(separator: "+"))"
        case .scroll: return "Scrolled"
        case .drag: return "Dragged"
        case .move: return "Moved"
        case .wait(let ms): return "Waited \(ms) ms"
        case .say(let t): return "Said \"\(t)\""
        case .done(let t): return t.isEmpty ? "Done" : t
        case .inspect: return "Looked closer"
        case .pressElement: return "Pressed"
        case .typeElement(_, let t): return "Typed \"\(t)\""
        case .focusElement: return "Focused"
        case .open(let name): return "Opened \(name)"
        case .pointAt(_, _, let l), .pointElement(_, let l): return l.isEmpty ? "Pointed" : "Pointed at \"\(l)\""
        case .circle: return "Circled"
        case .arrow: return "Drew an arrow"
        case .highlight: return "Highlighted"
        case .clearInk: return "Cleared the drawings"
        default: return line
        }
    }
}

/// Permission checks; none of these prompt.
final class PermissionsModel: ObservableObject {
    @Published private(set) var screen: Bool
    @Published private(set) var accessibility: Bool
    private let checkScreen: () -> Bool
    private let checkAccessibility: () -> Bool

    init(checkScreen: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         checkAccessibility: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.checkScreen = checkScreen
        self.checkAccessibility = checkAccessibility
        screen = checkScreen()
        accessibility = checkAccessibility()
    }

    var idleStatus: String {
        if !screen { return "Screen access needed" }
        if !accessibility { return "Accessibility needed" }
        return "Not connected"
    }

    // Microphone state lives in MicrophonePermission (FreefallClient/Audio.swift).
    private var timer: Timer?

    func poll() {
        stopPolling()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
    func refresh() {
        let currentScreen = checkScreen()
        let currentAccessibility = checkAccessibility()
        if screen != currentScreen { screen = currentScreen }
        if accessibility != currentAccessibility { accessibility = currentAccessibility }
    }
    static func open(_ pane: String) {
        // macOS lists an app under a privacy setting only after the app has asked for it.
        switch pane {
        case "Privacy_Microphone":
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
        case "Privacy_ScreenCapture":
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case "Privacy_Accessibility":
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        default: break
        }
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }
}
