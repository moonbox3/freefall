import AppKit
import CoreImage
import FreefallCore
import ScreenCaptureKit

/// An index is only meaningful within a list. A display ID on its own can
/// be recycled after a disconnect. Preserve the UUID, geometry and, in
/// Private mode, the original process instance across a switch.
struct DisplayBinding: Equatable, Sendable {
    let display: DisplayGeometry
    let uuid: String
    let owner: ProcessIdentity?

    func matches(_ current: DisplayGeometry, uuid: String?, mode: CaptureMode, owner: ProcessIdentity?) -> Bool {
        display == current && self.uuid == uuid && self.owner == owner && (mode == .app) == (owner != nil)
    }
}

enum DisplayCommand: Equatable {
    case list, preview, select(Int), invalid

    static func parse(_ text: String) -> Self? {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.first == "/display" else { return nil }
        if words.count == 1 { return .list }
        guard words.count == 2 else { return .invalid }
        if words[1] == "preview" { return .preview }
        guard let n = Int(words[1]), n > 0 else { return .invalid }
        return .select(n)
    }
}

/// One-shot thumbnails are local-only. They never enter the frame ring,
/// provider, task history, or recording pipeline.
enum DisplayPreviews {
    static func capture(_ bindings: [DisplayBinding], mode: CaptureMode) async throws -> [UInt32: CGImage] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let context = CIContext(options: [.cacheIntermediates: false])
        var images: [UInt32: CGImage] = [:]
        for choice in bindings {
            try Task.checkCancellation()
            let d = choice.display
            guard let screen = content.displays.first(where: { $0.displayID == d.id }),
                  choice.matches(Displays.geometry(for: d.id), uuid: Displays.identity(d.id), mode: mode,
                                 owner: choice.owner.flatMap({ ProcessIdentity.of($0.pid) })) else { continue }
            let filter: SCContentFilter
            if mode == .app {
                guard let owner = choice.owner, let app = ScreenCapturer.capturableApp(pid: owner.pid, in: content),
                      ScreenCapturer.appRegion(pid: owner.pid, in: d) != nil else { continue }
                filter = SCContentFilter(display: screen, including: [app], exceptingWindows: [])
            } else {
                filter = SCContentFilter(display: screen, excludingApplications: own, exceptingWindows: [])
            }
            let options = SCStreamConfiguration()
            let mapping = Displays.mapping(for: d, maxEdge: 384)
            options.width = mapping.shotW
            options.height = mapping.shotH
            options.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: options),
                  image.width == mapping.shotW, image.height == mapping.shotH else { continue }
            if let owner = choice.owner {
                guard ProcessIdentity.stillBound(owner, current: ProcessIdentity.of(owner.pid)) else { continue }
                let rects = CaptureSource.maskRects(windows: ScreenCapturer.windowBounds(pid: owner.pid), mapping: mapping)
                guard !rects.isEmpty else { continue }
                let safe = ScreenCapturer.masked(CIImage(cgImage: image), rects: rects, height: image.height)
                images[d.id] = context.createCGImage(safe, from: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            } else if mode == .screen {
                images[d.id] = image
            }
        }
        return images
    }
}

/// Session state, confined to the same main queue as ClientSession.
final class DisplayControl {
    var binding: DisplayBinding?
    var catalog: [DisplayBinding]?
    var monitor: NSObjectProtocol?
    var preview: Task<Void, Never>?
    var picker: DisplayPicker?
    var revision = UUID()

    func dismiss() {
        revision = UUID()
        preview?.cancel()
        preview = nil
        picker?.close()
        picker = nil
    }

    func close() {
        dismiss()
        if let monitor { NotificationCenter.default.removeObserver(monitor) }
        monitor = nil
        catalog = nil
        binding = nil
    }

    deinit {
        preview?.cancel()
        if let monitor { NotificationCenter.default.removeObserver(monitor) }
    }
}

extension ClientSession {
    func displayCaptureOptions(_ options: CaptureOptions) -> CaptureOptions {
        guard let binding = displayControl.binding else { return options }
        var result = options
        result.displayID = binding.display.id
        result.displayBinding = binding
        return result
    }

    func startDisplayMonitoring() {
        guard config.captureEnabled, displayControl.monitor == nil else { return }
        displayControl.monitor = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.displayControl.dismiss()
            // Keep the last list so a number typed before hotplug cannot be
            // reinterpreted as a different screen. Listing again refreshes it.
            guard let active = self.displayControl.binding?.display ?? self.capturer?.fullDisplay else { return }
            if !Displays.all().contains(active) ||
                (self.displayControl.binding.map { Displays.identity(active.id) != $0.uuid } ?? false) {
                self.userStop()
                self.events.disconnected("Display changed. Reconnect to select a screen.")
                self.close()
            }
        }
    }

    func closeDisplayControl() { displayControl.close() }

    private func displayNotice(_ text: String) {
        events.log(text)
        overlay?.model.say(text)
    }

    private func availableDisplays() -> [DisplayBinding] {
        let owner = config.captureMode == .app ? capturer?.bound : nil
        if config.captureMode == .app {
            guard config.isPrivate, let owner,
                  ProcessIdentity.stillBound(owner, current: ProcessIdentity.of(owner.pid)) else { return [] }
        }
        let windows = owner.map { ScreenCapturer.windowBounds(pid: $0.pid) }
        return Displays.all().compactMap { display in
            guard let uuid = Displays.identity(display.id) else { return nil }
            if let windows, CaptureSource.maskRects(windows: windows, mapping: Displays.mapping(for: display)).isEmpty { return nil }
            return DisplayBinding(display: display, uuid: uuid, owner: owner)
        }
    }

    @discardableResult
    func handleDisplayCommand(_ text: String) -> Bool {
        guard let command = DisplayCommand.parse(text) else { return false }
        displayControl.dismiss()
        guard connection.isOpen, config.captureEnabled else {
            displayNotice("Connect with capture enabled to choose a screen.")
            return true
        }
        let choices = availableDisplays()
        guard !choices.isEmpty else {
            displayNotice("No eligible display. Check the shared window and screen permission.")
            return true
        }
        switch command {
        case .invalid: displayNotice("Use /display, /display preview, or /display N.")
        case .list:
            displayControl.catalog = choices
            let lines = choices.enumerated().map { index, choice in
                let d = choice.display
                return "\(index + 1) · \(Int(d.widthPt)) × \(Int(d.heightPt)) pt" + (latest?.display.id == d.id ? " (current)" : "")
            }
            displayNotice(lines.joined(separator: "\n"))
        case .preview:
            guard !config.capture.includeOwnWindows, capturer?.excludesDisplayPicker == true else {
                displayNotice("Hide Freefall from capture before previewing displays.")
                return true
            }
            displayControl.catalog = choices
            let ticket = displayControl.revision
            let mode = config.captureMode
            displayControl.preview = Task { @MainActor [weak self] in
                let images = try? await DisplayPreviews.capture(choices, mode: mode)
                guard let self, !Task.isCancelled, ticket == self.displayControl.revision else { return }
                guard let images, !images.isEmpty, self.availableDisplays() == choices else {
                    self.displayNotice("Display preview unavailable. Try /display again.")
                    return
                }
                let picker = DisplayPicker(choices: choices, images: images, current: self.latest?.display.id) { [weak self] choice in
                    guard let self, ticket == self.displayControl.revision else { return }
                    self.selectDisplay(choice)
                }
                self.displayControl.picker = picker
                picker.show()
            }
        case .select(let index):
            let catalog = displayControl.catalog ?? choices
            guard catalog.indices.contains(index - 1) else {
                displayNotice("Unknown display. Use /display to list available screens.")
                return true
            }
            selectDisplay(catalog[index - 1])
        }
        return true
    }

    private func selectDisplay(_ choice: DisplayBinding) {
        displayControl.dismiss()
        guard connection.isOpen, availableDisplays().contains(choice) else {
            displayNotice("Display or target changed. Use /display to refresh.")
            return
        }
        guard connection.url.scheme == "native" else {
            displayNotice("Choose a native planner to switch displays.")
            return
        }
        let id = choice.display.id
        guard prepareDisplaySwitch(to: id) else {
            displayNotice("Finish or pause the current action before switching displays.")
            return
        }
        displayControl.binding = choice
        capturer?.stop()
        startCapture()
        displayNotice("Switching displays. Waiting for a new picture.")
    }
}
