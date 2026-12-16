import AppKit
import Testing
import FreefallCore
@testable import FreefallClient

@Suite struct AppDestinationTests {
    @Test func spokenAppLookupIsExactOrUnambiguous() throws {
        let nightly = URL(fileURLWithPath: "/Applications/T3 Code (Nightly).app")
        let stable = URL(fileURLWithPath: "/Applications/T3 Code.app")
        let beta = URL(fileURLWithPath: "/Applications/T3 Code Beta.app")
        for text in ["Can you go to my T3 code?", "Switch to T 3 Code.", "Please focus T three Code", "Bring up T3Code"] {
            let request = try #require(AppRequest(text))
            #expect(request.activate)
            #expect(request.matches([nightly, nightly]) == [nightly])
            #expect(request.matches([nightly, stable]) == [stable])
            #expect(request.matches([nightly, beta]).count == 2)
        }
        #expect(AppRequest("open T3 Code")?.activate == true)
        #expect(AppRequest("open T3 Code in the background")?.activate == false)
        #expect(AppRequest("launch T3 Code")?.activate == false)
        let chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        for phrase in ["Can you open Chrome?", "Open Chrome, I approve.", "open Google Chrome", "Open my Chrome app please"] {
            let request = try #require(AppRequest(phrase))
            #expect(request.activate && request.explicit && request.matches([chrome]) == [chrome])
        }
        #expect(AppRequest("open Chrome settings")?.matches([chrome]) == [])
        #expect(AppRequest("open Code")?.matches([nightly, stable]) == [])
        #expect(AppRequest("open T3 Code and delete a thread") == nil)
        #expect(AppRequest("do not switch to T3 Code") == nil)
        #expect(AppRequest("open /Applications/Untrusted.app") == nil)
        #expect(AppRequest("open Downloads") == nil)
        #expect(AppRequest("go to https://example.com") == nil)
    }

    @Test func switchNeverPostsInputOrEscapesScope() throws {
        let url = URL(fileURLWithPath: "/System/Applications/TextEdit.app", isDirectory: true)
        let target = try #require(AppDestination(url: url, activate: true, bound: nil))
        let executor = Executor(mode: .dryRun)
        executor.performOpen = { _, _ in Issue.record("Unexpected launch"); return nil }
        #expect(target.execute(using: executor).via == "dry-run")
        executor.mode = .guide
        #expect(!target.execute(using: executor).ok)
        executor.mode = .background
        executor.targetApp = "Other app"
        #expect(target.execute(using: executor).error == "off_target_app")
        executor.targetApp = nil
        var activate = false
        executor.performOpen = { app, focus in
            #expect(app == .app(path: url.path))
            activate = focus
            return "fixture"
        }
        #expect(target.execute(using: executor).error == "fixture")
        #expect(activate && executor.postedCount == 0)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["FREEFALL_TEST_T3"] == "1"))
    func t3SpotlightAndNativeDryRun() async throws {
        let text = "Can you go to my T3 code?"
        let request = try #require(AppRequest(text))
        let hits = request.matches(AppRequest.spotlight(in: ["/Applications"]))
        try #require(hits.count == 1 && hits[0].lastPathComponent == "T3 Code (Nightly).app")
        var config = SessionConfig()
        config.mode = .dryRun
        config.captureEnabled = false
        config.brainURL = try #require(URL(string: "native://planner"))
        config.nativeVendor = "openai"
        config.localModel = "fixture"
        config.nativeKey = { Issue.record("Unexpected provider request"); return nil }
        let session = ClientSession(config: config)
        defer { session.close() }
        var results: [(String, String)] = []
        var states = [String]()
        session.events.task = { states.append($0.state) }
        session.events.commandDone = { cmd, result in results.append((cmd.line, result.via)) }
        session.connection.local?.resolveDirect = { [weak session] text, frame, reply in
            session?.resolveDirect(text, frame: frame, reply: reply)
        }
        session.connection.onEvent = { [weak session] in session?.handle($0) }
        session.connection.onOpen = { [weak session] in session?.opened() }
        session.connection.connect()
        session.sendText(text)
        let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1)
        session.sendFrame(CapturedFrame(jpeg: Data([1]), seq: 1, ts: 0, width: 100, height: 100, display: display))
        for _ in 0..<200 where states.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(states == ["active", "done"])
        #expect(results.map(\.0) == [#"open "T3 Code (Nightly)""#])
        #expect(results.map(\.1) == ["dry-run"] && session.executor.postedCount == 0)
    }
}
