import Foundation
import FreefallCore
import Testing
@testable import FreefallApp

private func withSetup(_ test: (SetupProgress) -> Void) throws {
    let name = "FreefallTests.setup." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    test(SetupProgress(defaults: defaults))
}

@Test func disclosureSurvivesQuitDuringDryRunWithoutApprovingNewRecipients() throws {
    try withSetup { setup in
        #expect(!setup.isComplete(consent: .init()))
        var consent = Disclosure.Consent()
        consent.accept(["OpenAI"])
        setup.defaults.set(consent.stored, forKey: "disclosureRecipients")
        let restored = Disclosure.Consent.load(stored: setup.defaults.stringArray(forKey: "disclosureRecipients"),
                                                legacyAccepted: false, legacyRecipients: { [] })
        #expect(setup.defaults.object(forKey: "onboarded") == nil)
        #expect(SetupProgress(defaults: setup.defaults).isComplete(consent: restored))
        #expect(restored.covers(["OpenAI"]))
        #expect(!restored.covers(["OpenAI", "Google"]))
        #expect(setup.isComplete(consent: .init(accepted: [])))
    }
}

@Test func legacyTutorialCompletionDoesNotGrantSharing() throws {
    try withSetup { setup in
        setup.defaults.set(true, forKey: "onboarded")
        let consent = Disclosure.Consent()
        #expect(setup.isComplete(consent: consent))
        #expect(!consent.covers(["OpenAI"]))
    }
}

@Test func grantedPermissionsAndSkippedPagesDoNotReplay() throws {
    try withSetup { setup in
        #expect(setup.resume(microphone: true, screen: true, accessibility: true) == .model)
        #expect(setup.resume(microphone: true, screen: false, accessibility: true) == .screen)
        #expect(setup.resume(microphone: false, screen: true, accessibility: false) == .microphone)
        #expect(setup.advance(to: .screen, microphone: false, screen: true, accessibility: false) == .accessibility)
        let restarted = SetupProgress(defaults: setup.defaults)
        #expect(restarted.resume(microphone: false, screen: true, accessibility: false) == .accessibility)
        #expect(restarted.resume(microphone: false, screen: true, accessibility: true) == .model)
        #expect(restarted.advance(to: .share, microphone: false, screen: true, accessibility: true) == .share)
        #expect(setup.resume(microphone: false, screen: false, accessibility: false) == .share)
        #expect(!setup.isComplete(consent: .init()))
        setup.clearCheckpoint()
        #expect(setup.resume(microphone: false, screen: false, accessibility: false) == .microphone)
    }
}
