import Foundation
import FreefallCore
import Testing
@testable import FreefallApp

@Test func offlineScrollPreviewUsesOnlyDisplayGeometry() {
    let display = DisplayGeometry(id: 22, x: -1000, y: 40, widthPt: 1000, heightPt: 600, scale: 2)
    let result = AppState.previewScroll(on: display)
    #expect(result.ok && result.via == "dry-run")
    #expect(!result.planned.isEmpty)
    #expect(result.cursor == CGPoint(x: -499.5, y: 340.5))
}
