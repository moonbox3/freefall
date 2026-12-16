import FreefallClient
import FreefallCore
import SwiftUI

/// Menu-bar popover: ask, pick a mode, watch the steps. Width 360.
struct PopoverView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var openHistory: () -> Void = {}
    @FocusState var askFocused: Bool
    @StateObject private var permissions = PermissionsModel()

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            if let note = state.brainNote, state.status != .connected {
                brainProblem(note).padding(.horizontal, 14).padding(.bottom, 10)
            }
            if state.status == .connected {
                sending.padding(.horizontal, 14).padding(.bottom, 10)
            }
            askField.padding(.horizontal, 14)
            talkHint.padding(.horizontal, 14).padding(.top, 6)
            mode.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 12)
            if let t = state.current {
                Divider().overlay(P.hairline)
                now(t).padding(14)
            }
            Divider().overlay(P.hairline)
            recent.padding(14)
            Divider().overlay(P.hairline)
            footer.padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 360)
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if state.status == .off { permissions.refresh() }
        }
        .background(P.surface.opacity(Theme.Accessibility.reduceTransparency ? 1 : 0))
    }

    var statusText: (String, Color) {
        switch state.status {
        case .off: return (permissions.idleStatus, P.ink3)
        case .connecting: return ("Connecting", P.hold)
        case .unreachable: return ("Not reachable", P.cutaway)
        case .connected:
            let s = state.label
            return s == .idle ? ("Ready", P.landed) : (s.word, s.dot)
        }
    }

    /// Why the brain is not there, in plain words, with a retry.
    func brainProblem(_ note: String) -> some View {
        let failed: Bool = { if case .unreachable = state.status { return true }; return false }()
        return HStack(alignment: .top, spacing: 8) {
            if failed {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(P.cutaway)
            } else {
                ProgressView().controlSize(.mini)
            }
            Text(note).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            if failed { Button("Retry") { state.connect() }.buttonStyle(LinkButton()) }
        }
        .accessibilityElement(children: .combine)
    }

    /// What streams, and to whom, while connected.
    var sending: some View {
        HStack(spacing: 6) {
            Circle().fill(P.canopy).frame(width: 6, height: 6)
            Text(state.sendingText).font(T.callout).foregroundStyle(P.ink2).lineLimit(2)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    var header: some View {
        HStack(spacing: 8) {
            DropMark(size: 16)
            Text("Freefall").font(T.headline).foregroundStyle(P.ink)
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(statusText.1).frame(width: 6, height: 6)
                Text(statusText.0).font(T.caption).foregroundStyle(P.ink2)
            }
            .accessibilityElement(children: .combine)
            Button(action: openSettings) {
                Image(systemName: "gearshape").font(.system(size: 13)).foregroundStyle(P.ink2).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
    }

    // Both controls reflect the session. Only the global shortcut owns
    // a push-to-talk recording and commits it on key release.
    private var continuousListening: Binding<Bool> {
        Binding(get: { state.live }, set: { state.setLive($0) })
    }

    var askField: some View {
        HStack(spacing: 8) {
            Button { continuousListening.wrappedValue.toggle() } label: {
                let active = state.live || state.listening
                ZStack {
                    Circle().fill(active ? P.canopy : Color.clear)
                    Circle().stroke(active ? Color.clear : P.canopy, lineWidth: 1.2)
                    Image(systemName: state.live ? "stop.fill" : "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(active ? .white : P.canopy)
                }
                .frame(width: 28, height: 28)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!state.live && (state.listening || state.demo == .running))
            .accessibilityLabel(state.live ? "Stop continuous listening" : "Start continuous listening")
            .help(state.live ? "Stop listening" : "Start Live mode. Click again to stop listening.")
            TextField("Ask Freefall to do something", text: $state.draft)
                .textFieldStyle(.plain)
                .font(T.body)
                .foregroundStyle(P.ink)
                .focused($askFocused)
                .onSubmit { state.ask(state.draft) }
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.field).fill(P.surfaceSunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field).stroke(askFocused ? P.canopy.opacity(0.6) : P.hairline, lineWidth: askFocused ? 1.5 : 0.5))
    }

    var talkHint: some View {
        HStack(spacing: 5) {
            if state.live {
                Text("Listening continuously. Click stop to turn off the mic.")
            } else if state.listening {
                Text("Release Control–Space to send.")
            } else {
                Text("Click the mic to listen continuously.")
            }
        }
        .font(T.caption).foregroundStyle(P.ink2)
    }

    /// Live: always-on voice + screen session (README: Live mode).
    var liveToggle: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Live").font(T.label).foregroundStyle(P.ink)
                Text(state.live && state.liveDetail == "Starting" ? "Connecting…" : state.voiceRoute)
                    .font(T.caption).foregroundStyle(P.ink2).lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: continuousListening)
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                .accessibilityLabel("Live mode")
        }
    }

    var mode: some View {
        VStack(alignment: .leading, spacing: 7) {
            liveToggle.padding(.bottom, 3).disabled(!state.live && (state.listening || state.demo == .running))
            ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent)
                .disabled(state.demo == .running)
            Text(BrainLaunch.provider(named: state.provider).scripted && state.mode != .guide
                 ? "The Demo model always runs as a dry run (or Guide): it plans and clicks nothing."
                 : state.mode.note).font(T.callout).foregroundStyle(P.ink2)
                .animation(Theme.Motion.snappy, value: state.mode)
            if state.mode == .background || state.mode == .guide {
                Button(state.showBuddy ? "Show cursor demo" : "Show and enable virtual cursor") {
                    state.previewCursor()
                }
                .buttonStyle(SecondaryButton())
                .disabled(state.current != nil || state.demo == .running)
                .help("Watch the orange cursor cross this display without clicking or moving your mouse.")
            }
            if state.live, let feedback = state.voiceFeedback {
                Text(feedback).font(T.callout).foregroundStyle(P.ink).lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if state.mode == .dryRun && !state.live {
                HStack(spacing: 12) {
                    Button("Test cursor") { state.runInstantDemo() }
                        .help("Simulate a scroll locally without reading the screen.")
                    Button("Test screen") { state.runDemo() }
                        .help("Send a screenshot to the selected planner for a dry run.")
                }
                .buttonStyle(SecondaryButton())
                .disabled(state.current != nil || state.demo == .running)
                switch state.demo {
                case .running:
                    Text("Waiting for a plan…").font(T.callout).foregroundStyle(P.ink2)
                case .failed(let reason):
                    Text(reason).font(T.callout).foregroundStyle(P.cutaway).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !ScreenCapturer.hasPermission {
                        Button("Open Screen Recording settings") { PermissionsModel.open("Privacy_ScreenCapture") }
                            .buttonStyle(LinkButton())
                    } else {
                        Button("Open Freefall settings", action: openSettings).buttonStyle(LinkButton())
                    }
                case .done(let count, let said):
                    Text(said.isEmpty ? "Planned \(count) steps. No input sent." : said)
                        .font(T.callout).foregroundStyle(P.ink2).lineLimit(3)
                case .idle: EmptyView()
                }
            }
        }
    }

    func now(_ t: TaskRecord) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(text: "Now")
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(t.title).font(T.headline).foregroundStyle(P.ink).lineLimit(2)
                        Spacer()
                        Text(elapsed(t.duration)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                        Button { state.stop() } label: {
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 1.5).fill(P.cutaway).frame(width: 7, height: 7)
                                Text("Stop").font(T.label).foregroundStyle(P.ink)
                            }
                            .padding(.horizontal, 7).frame(height: 22)
                            .background(Capsule().fill(P.surface))
                            .overlay(Capsule().stroke(P.hairlineStrong, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Stop task")
                    }
                    .padding(.bottom, 8)
                    if let detail = state.activityDetail {
                        Text(detail).font(T.callout).foregroundStyle(P.ink2).lineLimit(2)
                    }
                    if let confirmation = state.overlay.model.confirm {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(confirmation.summary).font(T.callout).lineLimit(2)
                            HStack {
                                Text("Expires in " + String(Int(confirmation.remaining(at: BuddyModel.now).rounded(.up))) + "s")
                                    .font(T.caption).foregroundStyle(P.ink2)
                                Spacer()
                                Button("Cancel") { answer(confirmation.id, approved: false) }
                                Button("Allow") { answer(confirmation.id, approved: true) }
                            }
                            .buttonStyle(SecondaryButton())
                        }
                    }
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(P.hairlineStrong).frame(width: 1).padding(.leading, 7.5).padding(.vertical, 8)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(t.steps) { s in
                                stepRow(s, time: ctx.date.timeIntervalSinceReferenceDate)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
                .animation(Theme.Motion.soft, value: t.steps)
            }
        }
    }

    private func answer(_ id: String, approved: Bool) {
        let model = state.overlay.model
        guard let current = model.confirm, current.id == id, current.remaining(at: BuddyModel.now) > 0 else { return }
        model.answerConfirm(approved)
    }

    func stepRow(_ s: Step, time: Double) -> some View {
        HStack(spacing: 8) {
            StepGlyph(status: s.status, time: time).background(Circle().fill(P.surfaceSunken))
            Text(s.text).font(s.status == .active || s.status == .waiting ? T.headline : T.body)
                .foregroundStyle(s.status == .todo ? P.ink3 : P.ink).lineLimit(1)
            Spacer()
            if s.status == .waiting {
                Text("in \(state.countdown) s").font(T.mono).foregroundStyle(P.hold)
            } else if s.totalMs > 0 {
                Text(String(format: "%.1f s", s.totalMs / 1000)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink3)
            }
        }
        .frame(height: 24)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(s.status.rawValue), \(String(format: "%.1f", s.totalMs / 1000)) seconds")
    }

    var recent: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(text: "Recent", trailing: AnyView(Button("See all", action: openHistory).buttonStyle(LinkButton())))
            if state.recent.isEmpty {
                Text("Nothing yet. Ask for something above.").font(T.callout).foregroundStyle(P.ink2).frame(height: 26)
            }
            ForEach(state.recent) { t in
                HStack(spacing: 8) {
                    StepGlyph(status: t.landed ? .done : .failed)
                    Text(t.title).font(T.body).foregroundStyle(P.ink).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(formatDuration(t.duration)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink3)
                    Text(ago(t.started)).font(T.caption).foregroundStyle(P.ink3).frame(width: 34, alignment: .trailing)
                }
                .frame(height: 26)
                .accessibilityElement(children: .combine)
                if t.id == state.recent.first?.id, let note = t.notes.last,
                   ["stopped", "done"].contains(t.state), !(state.live && state.voiceFeedback == note) {
                    Text(note).font(T.callout).foregroundStyle(P.ink2).lineLimit(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    var footer: some View {
        HStack(spacing: 14) {
            Button("History", action: openHistory).buttonStyle(LinkButton())
            Button("Settings", action: openSettings).buttonStyle(LinkButton())
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(LinkButton())
        }
    }

    func elapsed(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    func ago(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 3600 { return "\(max(1, Int(s / 60))) m" }
        if s < 86400 { return "\(Int(s / 3600)) h" }
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f.string(from: d)
    }
}
