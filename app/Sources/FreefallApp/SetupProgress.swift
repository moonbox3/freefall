import Foundation
import FreefallCore

/// Only unfinished setup has a checkpoint. Never persist OS permission results
/// or infer consent from the presence of a model or a Keychain entry.
struct SetupProgress {
    typealias Page = OnboardingView.Page
    let defaults: UserDefaults
    private let key = "setupCheckpoint"

    func isComplete(consent: Disclosure.Consent) -> Bool {
        // Older releases wrote onboarded only after the final tutorial button.
        // This also handles a local-only disclosure (an accepted empty set).
        consent.accepted != nil || defaults.bool(forKey: "onboarded")
    }

    func resume(microphone: Bool, screen: Bool, accessibility: Bool) -> Page {
        let start: Page
        switch defaults.string(forKey: key) {
        case "screen": start = .screen
        case "accessibility": start = .accessibility
        case "model": start = .model
        case "share": start = .share
        default: start = .microphone
        }
        return required(from: start, microphone: microphone, screen: screen, accessibility: accessibility)
    }

    func advance(to next: Page, microphone: Bool, screen: Bool, accessibility: Bool) -> Page {
        let page = required(from: next, microphone: microphone, screen: screen, accessibility: accessibility)
        switch page {
        case .screen: defaults.set("screen", forKey: key)
        case .accessibility: defaults.set("accessibility", forKey: key)
        case .model: defaults.set("model", forKey: key)
        case .share: defaults.set("share", forKey: key)
        case .microphone, .tryIt, .sayHi: clearCheckpoint()
        }
        return page
    }

    func clearCheckpoint() { defaults.removeObject(forKey: key) }

    private func required(from page: Page, microphone: Bool, screen: Bool, accessibility: Bool) -> Page {
        var current = page
        if current == .microphone && microphone { current = .screen }
        if current == .screen && screen { current = .accessibility }
        if current == .accessibility && accessibility { current = .model }
        return current
    }
}
