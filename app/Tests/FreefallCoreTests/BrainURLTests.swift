import Foundation
import Testing
import FreefallCore

@Test(arguments: ["", "local-brain", "http://localhost:8765/v1/session", "ws:/v1/session", "ws://localhost:99999"])
func brainURLRejectsInvalidWebSockets(_ value: String) {
    #expect(BrainLaunch.sessionURL(value) == nil)
}

@Test(arguments: ["ws://127.0.0.1:8765/v1/session", "wss://brain.example/v1/session"])
func brainURLAcceptsLocalAndSecureRemoteWebSockets(_ value: String) {
    #expect(BrainLaunch.sessionURL(" \(value) \n")?.absoluteString == value)
}

@Test(arguments: ["native://planner", "native://openai", "native://ollama"])
func nativeEndpointsNeverStartPython(_ endpoint: String) {
    #expect(BrainLaunch.sessionURL(endpoint)?.absoluteString == endpoint)
    #expect(BrainLaunch.localEndpoint(endpoint) == nil)
    #expect(BrainLaunch.sessionURL(endpoint + "/unexpected") == nil)
}
