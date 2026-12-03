import AppKit
import SwiftUI

@main
struct FamilyITApp: App {
    static let mainWindowID = "main"
    @StateObject private var assistant = VoiceAssistantViewModel()

    var body: some Scene {
        // Single-instance window: reopening from the menu bar brings back the same window.
        Window("Mamo", id: Self.mainWindowID) {
            RootView()
                .environmentObject(assistant)
                .frame(minWidth: 400, minHeight: 580)
                .onOpenURL { assistant.handle(url: $0) }
        }
        .defaultSize(width: 460, height: 720)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        // The Mamo rock in the macOS menu bar, beside Wi-Fi and the clock.
        MenuBarExtra {
            MenuBarMenu(assistant: assistant)
        } label: {
            MenuBarLabel(assistant: assistant)
        }
        .menuBarExtraStyle(.menu)
        Settings {
            PreferencesView().frame(width: 600, height: 650)
                .environmentObject(assistant.careLink)
                .environmentObject(assistant)
        }
    }
}
