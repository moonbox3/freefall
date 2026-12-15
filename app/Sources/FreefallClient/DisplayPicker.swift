import AppKit
import SwiftUI

/// A short-lived, nonactivating strip. Choosing a thumbnail changes capture,
/// never the system pointer. No pixel data is persisted.
final class DisplayPicker: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private var timeout: DispatchWorkItem?

    init(choices: [DisplayBinding], images: [UInt32: CGImage], current: UInt32?, choose: @escaping (DisplayBinding) -> Void) {
        let visible = NSScreen.main?.visibleFrame.width ?? 720
        let width = min(max(220, visible - 32), CGFloat(choices.count) * 204 + 24)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 180),
                        styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: false)
        super.init()
        panel.title = "Choose a display"
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: DisplayStrip(choices: choices, images: images, current: current, choose: choose))
        panel.center()
    }

    func show() {
        panel.makeKeyAndOrderFront(nil)
        let expiry = DispatchWorkItem { [weak self] in self?.close() }
        timeout = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: expiry)
    }

    func close() { panel.close() }

    func windowWillClose(_ notification: Notification) {
        timeout?.cancel()
        panel.contentView = nil
    }
}

struct DisplayStrip: View {
    let choices: [DisplayBinding]
    let images: [UInt32: CGImage]
    let current: UInt32?
    let choose: (DisplayBinding) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            strip.fixedSize()
            ScrollView(.horizontal) { strip }
        }
    }

    private var strip: some View {
        HStack(spacing: Theme.Space.s12) {
            ForEach(Array(choices.enumerated()), id: \.element.display.id) { index, choice in
                let active = current == choice.display.id
                let image = images[choice.display.id]
                let label = "Display \(index + 1)" + (active ? " · Current" : "")
                Button { choose(choice) } label: {
                    VStack(spacing: Theme.Space.s8) {
                        Group {
                            if let image {
                                Image(decorative: image, scale: 1).resizable().scaledToFit()
                            } else {
                                Text("Unavailable").font(Theme.Typography.callout)
                            }
                        }
                        .frame(width: 192, height: 108)
                        .background(Theme.Palette.surfaceSunken)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.field))
                        Text(label).font(Theme.Typography.label)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(image == nil)
                .accessibilityLabel(label + (image == nil ? " · Unavailable" : ""))
                .help("Switch capture to display \(index + 1)")
            }
        }
        .padding(Theme.Space.s16)
    }
}
