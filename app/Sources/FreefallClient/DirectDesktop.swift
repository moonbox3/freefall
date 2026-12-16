import AppKit
import ApplicationServices
import CryptoKit
import FreefallCore

/// Resolution is separate from authorization. A match still needs policy,
/// confirmation, the original frame mapping and a fresh AX identity check.
struct DirectProposal {
    let line: ParsedLine
    let ref: WireCommand.ElementRef
    let description: String
}

enum DirectResolution {
    case proposal(DirectProposal)
    case application(AppDestination)
    case decline(String)
    case fallback
}

enum DirectMatch {
    static func candidates(_ target: String, hint: DesktopRequest.ControlHint, in items: [AXElementInfo]) -> [Int] {
        let query = DesktopRequest.fold(target)
        guard !query.isEmpty else { return [] }
        return items.compactMap { entry in
            guard entry.enabled != false, entry.w > 0, entry.h > 0 else { return nil }
            switch hint {
            case .button: guard ["AXButton", "AXRadioButton", "AXMenuButton"].contains(entry.role) else { return nil }
            case .tab: guard ["AXTab", "AXRadioButton"].contains(entry.role) else { return nil }
            case .checkbox: guard entry.role == "AXCheckBox" else { return nil }
            case .menuItem: guard entry.role == "AXMenuItem" else { return nil }
            case .link: guard entry.role == "AXLink" else { return nil }
            case .textField: guard AXNode.textRoles.contains(entry.role) else { return nil }
            case .any: guard AXNode.pressRoles.contains(entry.role) || AXNode.textRoles.contains(entry.role)
                    || ["AXLink", "AXCheckBox", "AXRadioButton"].contains(entry.role) else { return nil }
            }
            let values = [entry.title, entry.label, entry.placeholder, entry.id].compactMap { $0 }
            return values.contains { DesktopRequest.fold($0) == query } ? entry.n : nil
        }
    }

    static func replacement(before: String, location: Int, length: Int, text: String) -> String? {
        let units = before.utf16
        guard location >= 0, length >= 0, location <= units.count, length <= units.count - location else { return nil }
        func boundary(_ offset: Int) -> String.Index? {
            let index = units.index(units.startIndex, offsetBy: offset)
            guard index == units.endIndex || !(0xDC00...0xDFFF).contains(units[index]) else { return nil }
            return String.Index(index, within: before)
        }
        guard let start = boundary(location), let end = boundary(location + length) else { return nil }
        let r = start..<end
        return before.replacingCharacters(in: r, with: text)
    }

    static func provesTyping(before: String, expected: String, actual: String?) -> Bool {
        before != expected && expected == actual
    }
}

struct DirectTarget {
    let identity: ProcessIdentity
    let node: AXNode
    let snapshot: ElementSnapshot
    let frontmostOnly: Bool
    let request: String
    let selection: SHA256.Digest?

    // An approval must not follow the caret to a different insertion point.
    static func selectionDigest(_ node: AXNode) -> SHA256.Digest? {
        guard node.isText, !node.isSecure, let value = node.value, value.utf16.count <= 65536,
              !DesktopRequest.isCredentialField(role: node.role, subrole: node.subrole, labels: [], value: value),
              let selected = node.attr(kAXSelectedTextRangeAttribute),
              CFGetTypeID(selected) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selected as! AXValue, .cfRange, &range) else { return nil }
        return SHA256.hash(data: Data("\(range.location):\(range.length):\(value)".utf8))
    }

    static func allowed(_ app: NSRunningApplication) -> Bool {
        let name = app.localizedName ?? ""
        let bundle = app.bundleIdentifier ?? ""
        return !DesktopRequest.isTerminalApp(appName: name, bundleID: bundle)
            && !DesktopRequest.isRestrictedSecurityApp(appName: name, bundleID: bundle)
    }

    func current() -> Bool {
        guard ProcessIdentity.stillBound(identity, current: ProcessIdentity.of(identity.pid)),
              let app = NSRunningApplication(processIdentifier: identity.pid), Self.allowed(app),
              !frontmostOnly || Apps.frontmost?.processIdentifier == identity.pid,
              !node.isSecure, node.enabled,
              ElementCheck.changed(snapshot, ElementReader.snapshot(node)) == nil,
              let center = snapshot.center else { return false }
        let labels = [node.title, node.label, node.identifier, node.string("AXPlaceholderValue") ?? ""]
        guard !DesktopRequest.isCredentialField(role: node.role, subrole: node.subrole, labels: labels, value: ""),
              !DesktopRequest.isEmbeddedTerminalContext(labels: labels) else { return false }
        let root = AXNode.application(pid: identity.pid)
        guard root.focused?.isSecure != true else { return false }
        let point = CGPoint(x: center.x, y: center.y)
        let hit = frontmostOnly ? AXNode.systemWide.element(at: point) : root.element(at: point)
        var ancestor = hit
        for _ in 0..<6 {
            guard let current = ancestor, current.pid == identity.pid else { return false }
            if CFEqual(current.element, node.element) { return true }
            ancestor = current.parent
        }
        return false
    }

    func expectedText(_ text: String) -> (String, String)? {
        guard node.isText, !node.isSecure, let before = node.value, before.utf16.count <= 65536,
              let selected = node.attr(kAXSelectedTextRangeAttribute),
              CFGetTypeID(selected) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selected as! AXValue, .cfRange, &range),
              let expected = DirectMatch.replacement(before: before, location: range.location,
                                                     length: range.length, text: text) else { return nil }
        return (before, expected)
    }

    func execute(_ command: Command, using executor: Executor, mapping: Mapping?, cancellation: Progress) -> ExecOutcome {
        guard current() else { return ExecOutcome(ok: false, error: "stale_target", via: "none") }
        if case .pressElement = command {
            let window = node.node(kAXWindowAttribute)
            guard DesktopRequest.riskyClickReason(userText: request, controlLabels: [node.title, node.label, node.identifier],
                windowTitle: window?.title ?? "", dialogTexts: [], windowRole: window?.role ?? "",
                windowSubrole: window?.subrole ?? "") == nil else {
                return ExecOutcome(ok: false, error: "restricted_control", via: "none")
            }
        }
        let root = AXNode.application(pid: identity.pid)
        func focused() -> Bool { root.focused.map { CFEqual($0.element, node.element) } ?? false }
        var replacement: (String, String)?
        var oldToggle: String?
        if case .typeElement(_, let text) = command {
            guard focused(), let selection, selection == Self.selectionDigest(node), let pair = expectedText(text) else {
                return ExecOutcome(ok: false, error: "focus_or_selection_changed", via: "none")
            }
            replacement = pair
        } else if node.role == "AXCheckBox", !command.isShow {
            oldToggle = node.value
            if let wanted = DesktopRequest.requestedCheckState(request) {
                guard let oldToggle, ["0", "1"].contains(oldToggle) else {
                    return ExecOutcome(ok: false, error: "unknown_checkbox_state", via: "none")
                }
                if (oldToggle == "1") == wanted {
                    return ExecOutcome(ok: true, via: "noop", observed: ["local_proof": "verified"])
                }
            }
        }
        guard !cancellation.isCancelled else { return ExecOutcome(ok: false, error: "cancelled", via: "none") }
        var result = executor.executeElement(command, node: node, expected: snapshot, mapping: mapping, direct: true)
        guard result.ok, executor.mode != .dryRun, !command.isShow else { return result }
        // Never replay an acknowledged action. Allow AX a bounded time to publish its result.
        let until = ProcessInfo.processInfo.systemUptime + 0.20
        repeat {
            guard !cancellation.isCancelled, !node.isSecure, ProcessIdentity.stillBound(identity, current: ProcessIdentity.of(identity.pid)),
                  ElementCheck.changed(snapshot, ElementReader.snapshot(node)) == nil else { break }
            let verified: Bool
            if let (before, expected) = replacement {
                verified = focused() && DirectMatch.provesTyping(before: before, expected: expected, actual: node.value)
            } else if let oldToggle, let value = node.value {
                verified = (oldToggle == "0" && value == "1") || (oldToggle == "1" && value == "0")
            } else if node.isText {
                verified = focused()
            } else if ["AXRadioButton", "AXTab"].contains(node.role) {
                verified = node.value == "1" || node.string(kAXSelectedAttribute) == "1"
            } else { break }
            if verified {
                result.observed["local_proof"] = "verified"
                return result
            }
            Thread.sleep(forTimeInterval: 0.015)
        } while ProcessInfo.processInfo.systemUptime < until
        return result
    }
}

extension ClientSession {
    // Partial speech can warm one exact lookup. Never reuse across a different
    // frame, transcript, capture session or mode. Execution still re-reads AX.
    func prepareDirect(_ text: String, frame: CapturedFrame) {
        guard connection.isOpen, !stopped else { return }
        if let prediction = SpeculativeIntentPredictor().predict(text),
           case .application(let name) = prediction.target, prediction.confidence >= 0.5 {
            axWork.async { _ = Apps.find(name) }
        }
        guard let intent = DesktopRequest.parse(text) else { return }
        switch intent {
        case .click, .point, .typeText: break
        default: return
        }
        resolveDirect(text, frame: frame, preparing: true) { [weak self] result in
            guard let self, case .proposal(let proposal) = result else { return }
            self.preparedDirect = (frame.seq, self.captureEpoch, text, proposal,
                                   ProcessInfo.processInfo.systemUptime + 2)
        }
    }

    func resolveApplication(_ request: AppRequest, reply: @escaping (DirectResolution) -> Void) {
        let target = config.targetApp
        let bound = capturer?.bound
        guard !config.isPrivate || bound != nil else { reply(.decline("Private capture is unavailable")); return }
        let epoch = captureEpoch, ticket = generation
        axWork.async { [weak self] in
            let result = request.resolve(target: target, bound: bound)
            DispatchQueue.main.async {
                guard let self, self.captureEpoch == epoch, self.generation == ticket, !self.stopped else {
                    reply(.decline("Capture changed"))
                    return
                }
                reply(result)
            }
        }
    }

    func resolveDirect(_ text: String, frame: CapturedFrame, preparing: Bool = false,
                       reply: @escaping (DirectResolution) -> Void) {
        if !preparing {
            let cached = preparedDirect
            preparedDirect = nil
            if let cached, cached.seq == frame.seq, cached.epoch == captureEpoch,
               cached.expires > ProcessInfo.processInfo.systemUptime, cached.text == text,
               directTargets[cached.proposal.ref.table] != nil {
                reply(.proposal(cached.proposal))
                return
            }
        }
        if !preparing, let request = AppRequest(text) {
            resolveApplication(request, reply: reply)
            return
        }
        guard let intent = DesktopRequest.parse(text) else { reply(.fallback); return }
        switch intent {
        case .click, .point, .typeText: break
        default: reply(.fallback); return
        }
        let target = config.targetApp
        let bound = capturer?.bound
        guard !config.isPrivate || bound != nil else { reply(.decline("Private capture is unavailable")); return }
        let mode = config.mode
        let epoch = captureEpoch
        let ticket = generation
        axWork.async { [weak self] in
            let result = Self.lookup(intent, text: text, target: target, bound: bound, frame: frame, mode: mode)
            DispatchQueue.main.async {
                guard let self, self.captureEpoch == epoch, self.generation == ticket, !self.stopped else {
                    reply(.decline("Capture changed"))
                    return
                }
                switch result {
                case .success(let pair):
                    self.directTargets[pair.0.ref.table] = pair.1
                    if self.directTargets.count > 8 { self.directTargets = [pair.0.ref.table: pair.1] }
                    reply(.proposal(pair.0))
                case .failure(let rejection):
                    if let reason = rejection.reason { reply(.decline(reason)) } else { reply(.fallback) }
                }
            }
        }
    }

    private struct Miss: Error { let reason: String? }
    private static func lookup(_ intent: DesktopRequest, text: String, target: String?, bound: ProcessIdentity?,
                               frame: CapturedFrame, mode: InputMode) -> Result<(DirectProposal, DirectTarget), Miss> {
        let fallback = Result<(DirectProposal, DirectTarget), Miss>.failure(Miss(reason: nil))
        guard let app = AXSearch.app(target: target, bound: bound),
              let identity = ProcessIdentity.of(app.processIdentifier) else { return fallback }
        guard DirectTarget.allowed(app) else { return .failure(Miss(reason: "Protected application")) }
        let root = AXNode.application(pid: identity.pid)
        guard root.focused?.isSecure != true else { return .failure(Miss(reason: "Secure input is active")) }
        let node: AXNode
        let line: String
        let label: String
        switch intent {
        case .click(let name, let hint), .point(let name, let hint, _):
            let (entries, truncated) = ElementReader.table(of: app, mapping: frame.mapping, includeValues: false)
            let matches = DirectMatch.candidates(name, hint: hint, in: entries.map(\.info))
            guard !matches.isEmpty else { return fallback }
            guard !truncated, matches.count == 1, let entry = entries.first(where: { $0.info.n == matches.first }) else {
                return .failure(Miss(reason: "Choose a more specific control"))
            }
            node = entry.ref
            label = name
            if case .click = intent, mode != .guide {
                let window = node.node(kAXWindowAttribute)
                guard DesktopRequest.riskyClickReason(userText: text, controlLabels: [name, node.title, node.label],
                    windowTitle: window?.title ?? "", dialogTexts: [], windowRole: window?.role ?? "",
                    windowSubrole: window?.subrole ?? "") == nil else { return .failure(Miss(reason: "Restricted control")) }
                line = "press #1"
            } else { line = "point #1" }
        case .typeText(let payload):
            guard mode != .guide, let focus = root.focused, focus.isText,
                  let rect = focus.frame, frame.mapping.toShot(rect.midX, rect.midY) != nil else { return fallback }
            node = focus
            label = "focused text field"
            guard let quoted = try? JSONEncoder().encode(payload) else { return fallback }
            line = "type #1 " + String(decoding: quoted, as: UTF8.self)
        default: return fallback
        }
        guard let snapshot = ElementReader.snapshot(node), let parsed = CommandParser.parse(line), let command = parsed.command else { return fallback }
        if case .typeText(let text) = intent {
            guard case .typeElement(_, let decoded) = command, decoded == text else { return fallback }
        }
        let selection: SHA256.Digest?
        if case .typeElement = command {
            guard let digest = DirectTarget.selectionDigest(node) else {
                return .failure(Miss(reason: "Cannot verify the selected text"))
            }
            selection = digest
        } else { selection = nil }
        let binding = DirectTarget(identity: identity, node: node, snapshot: snapshot,
                                   frontmostOnly: target == nil || mode == .drive, request: text, selection: selection)
        guard binding.current() else { return .failure(Miss(reason: "Control changed or is unavailable")) }
        let ref = WireCommand.ElementRef(table: "direct-" + UUID().uuidString, n: 1)
        return .success((DirectProposal(line: parsed, ref: ref, description: label), binding))
    }
}
