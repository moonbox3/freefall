import Foundation
import Testing
import FreefallCore
@testable import FreefallClient

/// The real native dispatch, ledger, validation and receipts, with only
/// NSWorkspace replaced. Never capture a screen or open a browser in tests.
@MainActor private final class Navigation {
    let session: ClientSession
    var requests: [URL] = []
    var reply: ((Bool) -> Void)?
    var states: [TaskUpdated] = []
    var events: [Envelope] = []

    init(mode: InputMode = .background, privateApp: Bool = false, confirm: Bool = false) {
        var config = SessionConfig()
        config.mode = mode
        config.confirmations = confirm
        config.captureEnabled = false
        if privateApp { config.targetApp = "TextEdit"; config.captureMode = .app }
        config.brainURL = URL(string: "native://planner")!
        config.nativeVendor = "openai"
        config.localModel = "fixture"
        config.nativeKey = { Issue.record("Unexpected inference"); return nil }
        session = ClientSession(config: config)
        session.openWebsite = { [weak self] url, completion in
            self?.requests.append(url)
            self?.reply = completion
        }
        session.events.task = { [weak self] in self?.states.append($0) }
        session.connection.onEvent = { [weak self] event in
            self?.events.append(event)
            self?.session.handle(event)
        }
        session.connection.onOpen = { [weak self] in self?.session.opened() }
        session.connection.connect()
    }

    func wait(for condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
}

@MainActor @Test func explicitWebsiteOpensOnceWithoutAFrameOrModel() async throws {
    let run = Navigation()
    defer { run.session.close() }
    run.session.sendText("Navigate to bing.com.")
    try await run.wait { run.reply != nil }
    #expect(run.requests.map(\.absoluteString) == ["https://bing.com"])
    #expect(!run.events.contains { $0.type == EventType.confirmRequest })
    #expect(run.states.last?.state == "active")
    run.reply?(true)
    run.reply?(false)
    try await run.wait { run.states.last?.state == "done" }
    #expect(run.states.last?.notes?.first?.contains("Page load unverified") == true)
    #expect(run.requests.count == 1 && run.session.executor.postedCount == 0)
}

@MainActor @Test func browserRespectsScopeAndMode() async throws {
    for (mode, scoped, confirm) in [(InputMode.guide, false, false), (.dryRun, false, false),
                                     (.background, true, false), (.background, false, true)] {
        let run = Navigation(mode: mode, privateApp: scoped, confirm: confirm)
        defer { run.session.close() }
        run.session.sendText("Can you open example.org/docs?")
        try await run.wait { run.states.count >= 2 }
        #expect(run.requests.isEmpty)
        #expect(run.states.last?.state == (scoped || confirm ? "stopped" : "done"))
        #expect(run.events.contains { $0.type == EventType.confirmRequest } == confirm)
    }
}

@MainActor @Test func browserFailureOrCancellationCannotRetryOrFinishLate() async throws {
    for reason in ["failure", "stop", "timeout"] {
        let run = Navigation()
        defer { run.session.close() }
        if reason == "timeout" { run.session.browserDeadline = 0.03 }
        run.session.sendText("open https://example.org/path?q=AbC#section")
        try await run.wait { run.reply != nil }
        if reason == "stop" { run.session.userStop() }
        if reason == "failure" { run.reply?(false) }
        try await run.wait { run.states.last?.state == "stopped" }
        run.reply?(true)
        try await Task.sleep(for: .milliseconds(20))
        #expect(run.states.map(\.state) == ["active", "stopped"])
        #expect(run.requests.map(\.absoluteString) == ["https://example.org/path?q=AbC#section"])
        #expect(run.session.executor.postedCount == 0)
    }
}

@Test func nativeURLNeedsMatchingUserBinding() throws {
    let destination = NativeDestination.web(try #require(WebDestination("example.org")))
    let cmd = Command.open(target: "https://example.org")
    #expect(NativePolicy.decide(cmd, mode: .background, confirmations: false) == .deny)
    #expect(NativePolicy.decide(cmd, mode: .background, confirmations: false, destination: destination) == .allow)
    #expect(NativePolicy.decide(.open(target: "https://other.org"), mode: .background, confirmations: false, destination: destination) == .deny)
}
