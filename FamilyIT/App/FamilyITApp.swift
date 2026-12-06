import AppKit
import SwiftUI

/// Mamo is a menu bar app: one icon, one fixed panel under it (MamoPanelController). No Dock icon.
@main
struct FamilyITApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            PreferencesView().frame(width: 600, height: 650)
                .environmentObject(appDelegate.assistant.careLink)
                .environmentObject(appDelegate.assistant)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let assistant = VoiceAssistantViewModel()
    private var panel: MamoPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let panel = MamoPanelController(assistant: assistant)
        self.panel = panel
        panel.launch()
    }

    /// mamo://pair?code=… links. Never pairs by itself; the panel shows the code to confirm.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(assistant.handle(url:))
        panel?.show()
    }
}
