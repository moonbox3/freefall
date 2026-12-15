#if FREEFALL_RTC
import Foundation
import Testing
import FreefallCore
@testable import FreefallClient

@Test func realtimeReferencesAreSeparateFromTheCurrentPicture() throws {
    let request = RealtimeProvider.response(token: "t", instructions: "plan", context: "manual resume",
                                            jpeg: Data([3]), reference: Data([1]), audioID: "utterance")
    let input = try #require(request["response"]?["input"]?.array)
    #expect(input.first?["type"]?.string == "item_reference")
    let content = try #require(input.last?["content"]?.array)
    #expect(content.compactMap { $0["image_url"]?.string } == ["data:image/jpeg;base64,AQ==", "data:image/jpeg;base64,Aw=="])
    #expect(content[0]["text"]?.string?.contains("Historical") == true)
    let next = RealtimeProvider.response(token: "t2", instructions: "plan", context: "new task", jpeg: Data([3]))
    #expect(next["response"]?["input"]?.array?.count == 1)
    #expect(next["response"]?["input"]?.array?.first?["content"]?.array?.count == 2)
}
#endif
