import AppKit
import ApplicationServices
import SwiftUI

/// Right-click menu on the Mamo menu bar icon. A left click shows or hides the panel (MamoPanelController).
@MainActor final class MamoStatusMenu: NSObject {
    static let fnEnabledKey = "fnPushToTalk"
    private static let promptedKey = "fnAccessibilityPrompted"

    var talk: () -> Void = {}
    var openSettings: () -> Void = {}
    private weak var assistant: VoiceAssistantViewModel?

    init(assistant: VoiceAssistantViewModel) {
        self.assistant = assistant
    }

    static var fnEnabled: Bool {
        get { UserDefaults.standard.object(forKey: fnEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: fnEnabledKey) }
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Talk to Mamo", #selector(talkSelected)))
        menu.addItem(.separator())
        let fn = item("Press fn to talk", #selector(toggleFn))
        fn.state = Self.fnEnabled ? .on : .off
        menu.addItem(fn)
        if Self.fnEnabled && !AXIsProcessTrusted() {
            menu.addItem(item("Allow fn key in Accessibility settings…", #selector(openAccessibility)))
        }
        if let update = assistant?.updater.available {
            menu.addItem(item("Get the new version (\(update.version))…", #selector(installUpdate)))
        }
        menu.addItem(item("Settings…", #selector(settingsSelected), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit Mamo", #selector(quit), key: "q"))
        return menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func talkSelected() { talk() }
    @objc private func toggleFn() { Self.fnEnabled.toggle() }
    @objc private func openAccessibility() { Self.openAccessibilitySettings() }
    @objc private func installUpdate() { assistant?.updater.install() }
    @objc private func settingsSelected() { openSettings() }
    @objc private func quit() { NSApp.terminate(nil) }

    /// Hearing fn in other apps needs Accessibility. Ask once; the menu offers a link afterwards.
    static func promptForAccessibilityOnce() {
        guard fnEnabled, !AXIsProcessTrusted(), !UserDefaults.standard.bool(forKey: promptedKey) else { return }
        UserDefaults.standard.set(true, forKey: promptedKey)
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Kept for callers elsewhere in the app (Settings, onboarding).
enum PushToTalkController {
    static let enabledKey = MamoStatusMenu.fnEnabledKey
    static func openAccessibilitySettings() { MamoStatusMenu.openAccessibilitySettings() }
    static func openKeyboardSettings() { MamoStatusMenu.openKeyboardSettings() }
}

/// Watches the fn (🌐) key system-wide. Reads only modifier changes and whether another key was pressed during a
/// press; typed characters are never inspected or stored.
///
/// Hold fn to talk: `holdBegan` fires once fn has been held briefly on its own, `holdEnded` when it's let go.
/// A quick tap (released before that) is `tapped`. If another key joins the press (fn+arrow, fn+F-key),
/// nothing fires, or `holdCancelled` if the hold had already begun.
@MainActor final class FnKeyMonitor {
    enum Event { case holdBegan, holdEnded, holdCancelled, tapped }
    private static let fnKeyCode: UInt16 = 63
    /// Long enough that fn+arrow shortcuts never start listening; short enough to feel instant.
    static let holdDelay: Duration = .milliseconds(150)

    var onEvent: ((Event) -> Void)?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var pressID: UUID?
    private var holding = false
    private var combined = false

    func start() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            let type = event.type, keyCode = event.keyCode, fnDown = event.modifierFlags.contains(.function)
            MainActor.assumeIsolated { self?.handle(type: type, keyCode: keyCode, fnDown: fnDown) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            self?.handle(type: event.type, keyCode: event.keyCode, fnDown: event.modifierFlags.contains(.function))
            return event
        }
    }

    func handle(type: NSEvent.EventType, keyCode: UInt16, fnDown: Bool) {
        switch type {
        case .keyDown:
            if pressID != nil { joinedByAnotherKey() }
        case .flagsChanged:
            guard keyCode == Self.fnKeyCode else {
                if pressID != nil { joinedByAnotherKey() } // another modifier joined the fn press
                return
            }
            if fnDown, pressID == nil {
                let id = UUID()
                pressID = id; holding = false; combined = false
                Task { [weak self] in
                    try? await Task.sleep(for: Self.holdDelay)
                    guard let self, pressID == id, !combined else { return }
                    holding = true
                    onEvent?(.holdBegan)
                }
            } else if !fnDown, pressID != nil {
                pressID = nil
                guard !combined else { return }
                onEvent?(holding ? .holdEnded : .tapped)
                holding = false
            }
        default:
            break
        }
    }

    private func joinedByAnotherKey() {
        guard !combined else { return }
        combined = true
        if holding { holding = false; onEvent?(.holdCancelled) }
    }
}
