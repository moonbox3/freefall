import Foundation
import FreefallCore

/// Native planners have no separate risk classifier. By default ask for
/// every effectful action. A user's confirmation preference cannot relax a deny.
enum NativePolicy {
    enum Decision { case allow, confirm, deny }

    static func decide(_ command: Command, mode: InputMode, confirmations: Bool,
                       destination: NativeDestination? = nil) -> Decision {
        if mode == .guide && !command.isGuideSafe { return .deny }
        switch command {
        case .say, .done, .wait, .pointElement, .pointAt, .circle, .arrow, .highlight, .clearInk:
            return .allow
        case .type(let text), .typeElement(_, let text):
            let normalized = text.replacingOccurrences(of: #"\$\{IFS\}|\$IFS"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\\(?=[A-Za-z0-9])"#, with: "", options: .regularExpression)
            let denied = #"(?i)rm\s+-[a-z]*(?:r[a-z]*f|f[a-z]*r)|\bsudo\b|\bmkfs\b|\bdd\s+if=|:\(\)\s*\{|(?:curl|wget)[^|]*\|\s*(?:ba|z)?sh|diskutil\s+erase|csrutil\s+disable"#
            if normalized.range(of: denied, options: .regularExpression) != nil { return .deny }
        case .open(let name):
            if case .web(let site) = destination {
                guard site.url.absoluteString == name else { return .deny }
                break
            }
            guard !name.contains("/"), !name.contains(":"), !name.contains("~"),
                  OpenTarget.folders[name.lowercased()] == nil else { return .deny }
            if mode == .dryRun { return .allow }
            if confirmations { return .confirm }
            // Only an app explicitly named by the user and resolved locally
            // can launch without review. Model output has no bundle binding.
            return destination?.name == name ? .allow : .deny
        case .click, .double, .drag, .scroll, .press, .move, .pressElement, .focusElement:
            break
        default:
            // No model-controlled held input, filesystem paths or task switching.
            return .deny
        }
        return mode != .dryRun && confirmations ? .confirm : .allow
    }
}
