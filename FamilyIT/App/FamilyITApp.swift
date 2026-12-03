import AppKit
import SwiftUI

@main
struct FamilyITApp: App {
    @StateObject private var assistant = VoiceAssistantViewModel()

    var body: some Scene {
        WindowGroup("Mamo", id: MamoMenuBarContent.mainWindowID) {
            RootView()
                .environmentObject(assistant)
                .frame(minWidth: 400, minHeight: 580)
                .onOpenURL { assistant.handle(url: $0) }
        }
        .defaultSize(width: 460, height: 720)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        MenuBarExtra {
            MamoMenuBarContent().environmentObject(assistant)
        } label: {
            Image(nsImage: MamoMenuBarIcon.image)
        }
        .menuBarExtraStyle(.menu)
        Settings {
            PreferencesView().frame(width: 600, height: 650)
                .environmentObject(assistant.careLink)
                .environmentObject(assistant)
        }
    }
}


/// Menu shown from the Mamo rock in the macOS menu bar, beside Wi-Fi and the clock.
struct MamoMenuBarContent: View {
    static let mainWindowID = "main"
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Mamo") { showWindow() }
        Button(assistant.isListening ? "Stop listening" : "Talk to Mamo") {
            showWindow()
            assistant.toggleListening()
        }
        .disabled(assistant.isPreparing || assistant.hasPendingAction)
        Button("Check my Wi-Fi") {
            showWindow()
            assistant.begin(problem: "Check if I am connected to Wi-Fi")
        }
        .disabled(assistant.isPreparing)
        Divider()
        SettingsLink { Text("Settings…") }
        Button("Quit Mamo") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func showWindow() {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(Self.mainWindowID) == true && $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: Self.mainWindowID)
        }
        NSApp.activate()
    }
}
