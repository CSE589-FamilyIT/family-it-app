import SwiftUI

@main
struct FamilyITApp: App {
    static let mainWindowID = "main"
    @StateObject private var assistant = VoiceAssistantViewModel()

    var body: some Scene {
        // Single-instance window: reopening from the menu bar brings back the same window.
        Window("Family IT", id: Self.mainWindowID) {
            RootView()
                .environmentObject(assistant)
                .frame(minWidth: 400, minHeight: 580)
        }
        .defaultSize(width: 460, height: 720)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        MenuBarExtra {
            MenuBarMenu(assistant: assistant)
        } label: {
            MenuBarLabel(assistant: assistant)
        }
        .menuBarExtraStyle(.menu)
        Settings {
            PreferencesView().frame(width: 600, height: 650)
        }
    }
}
