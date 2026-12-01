import SwiftUI

@main
struct FamilyITApp: App {
    @StateObject private var assistant = VoiceAssistantViewModel()

    var body: some Scene {
        WindowGroup("Family IT") {
            RootView()
                .environmentObject(assistant)
                .frame(minWidth: 400, minHeight: 580)
                .onOpenURL { assistant.handle(url: $0) }
        }
        .defaultSize(width: 460, height: 720)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        Settings {
            PreferencesView().frame(width: 600, height: 650)
                .environmentObject(assistant.careLink)
                .environmentObject(assistant)
        }
    }
}

