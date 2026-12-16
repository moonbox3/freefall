import Testing
@testable import FreefallApp

@Test func recheckReflectsEffectiveGrantsAndRevocation() {
    var screen = false, accessibility = false
    let permissions = PermissionsModel(checkScreen: { screen }, checkAccessibility: { accessibility })
    #expect(permissions.idleStatus == "Screen access needed")
    screen = true
    permissions.refresh()
    #expect(permissions.screen && !permissions.accessibility)
    #expect(permissions.idleStatus == "Accessibility needed")
    accessibility = true
    permissions.refresh()
    #expect(permissions.screen && permissions.accessibility)
    #expect(permissions.idleStatus == "Not connected")
    screen = false
    permissions.refresh()
    #expect(!permissions.screen && permissions.accessibility)
}
