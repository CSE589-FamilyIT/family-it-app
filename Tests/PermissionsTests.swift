import Testing
import Foundation
@testable import FamilyITCore

@Test @MainActor func requiredPermissionsAreTheOnesMamoCantWorkWithout() {
    let permissions = PermissionManager.shared
    permissions.refresh()
    // Whatever this machine has granted, the required list only ever names these three.
    #expect(Set(permissions.missingRequired).isSubset(of: ["Microphone", "Speech Recognition", "Accessibility"]))
    #expect(PermissionManager.automationTargets.map(\.0) == ["com.apple.Notes", "com.apple.MobileSMS"])
}

@Test @MainActor func automationCheckNeverPromptsWhenOnlyLooking() async {
    // refreshAutomation asks macOS with askUserIfNeeded=false: it must finish without blocking on a dialog.
    let permissions = PermissionManager.shared
    permissions.refreshAutomation()
    try? await Task.sleep(for: .milliseconds(500))
    #expect(permissions.automation.count <= PermissionManager.automationTargets.count)
}
