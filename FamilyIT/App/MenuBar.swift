import AppKit
import ApplicationServices
import SwiftUI

/// Menu bar icon. The label stays alive for the whole app session, so it also owns the fn push-to-talk wiring.
struct MenuBarLabel: View {
    @ObservedObject var assistant: VoiceAssistantViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if assistant.isListening { Image(systemName: "waveform.circle.fill") }
            else { Image(nsImage: MamoMenuBarIcon.image) }
        }
        .accessibilityLabel(assistant.isListening ? "Mamo is listening" : "Mamo")
            .onAppear {
                PushToTalkController.shared.attach(assistant) { openWindow(id: FamilyITApp.mainWindowID) }
            }
    }
}

struct MenuBarMenu: View {
    @ObservedObject var assistant: VoiceAssistantViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(PushToTalkController.enabledKey) private var fnEnabled = true

    var body: some View {
        Text(statusText)
        Button(assistant.isListening ? "Stop and send" : "Talk to Mamo") {
            showWindow()
            assistant.toggleListening()
        }
        .disabled(!assistant.isListening && (assistant.isPreparing || assistant.hasPendingAction))
        Button("Open Mamo") { showWindow() }
            .keyboardShortcut("o")
        Button("Check my Wi-Fi") {
            showWindow()
            assistant.begin(problem: "Check if I am connected to Wi-Fi")
        }
        .disabled(assistant.isPreparing)
        Divider()
        Toggle("Hold fn to talk", isOn: $fnEnabled)
        if fnEnabled && !AXIsProcessTrusted() {
            Button("Allow fn key in Accessibility settings…") { PushToTalkController.openAccessibilitySettings() }
        }
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        Divider()
        Button("Quit Mamo") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var statusText: String {
        if assistant.isRecordingMeeting { return "Taking meeting notes" }
        if assistant.isListening { return "Listening…" }
        if assistant.isPreparing { return "Working on it…" }
        return fnEnabled ? "Hold fn to talk" : "Ready"
    }

    private func showWindow() {
        openWindow(id: FamilyITApp.mainWindowID)
        NSApp.activate()
    }
}

/// Hold fn to talk and release to send. A quick tap starts hands-free listening; the next fn press sends.
@MainActor final class PushToTalkController {
    static let shared = PushToTalkController()
    static let enabledKey = "fnPushToTalk"
    private static let promptedKey = "fnAccessibilityPrompted"
    /// Shorter presses count as a tap (hands-free); longer presses are hold-to-talk.
    private static let tapThreshold: TimeInterval = 0.35

    private let monitor = FnKeyMonitor()
    /// fn talk shows this small notch panel instead of the full window.
    private let notch = NotchOverlay()
    private weak var assistant: VoiceAssistantViewModel?
    private var showWindow: (() -> Void)?
    private var handsFree = false
    private var ignoreNextRelease = false

    private var isEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func attach(_ assistant: VoiceAssistantViewModel, showWindow: @escaping () -> Void) {
        let firstAttach = self.assistant == nil
        self.assistant = assistant
        self.showWindow = showWindow
        // Always greet with the window at launch, even if it was closed when Mamo last quit.
        if firstAttach {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.revealWindowIfHidden() }
        }
        notch.attach(assistant) {
            showWindow()
            NSApp.activate()
        }
        monitor.onEvent = { [weak self] event in self?.handle(event) }
        monitor.start()
        // Keyboard monitoring outside Mamo needs Accessibility. Ask once; the menu offers a link afterwards.
        if isEnabled, !AXIsProcessTrusted(), !UserDefaults.standard.bool(forKey: Self.promptedKey) {
            UserDefaults.standard.set(true, forKey: Self.promptedKey)
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
    }

    private func handle(_ event: FnKeyMonitor.Event) {
        guard isEnabled, let assistant else { return }
        switch event {
        case .pressed:
            if assistant.isListening {
                // Second press ends hands-free listening.
                handsFree = false
                ignoreNextRelease = true
                assistant.finishListening()
                return
            }
            handsFree = false
            notch.handsFree = false
            assistant.startListening()
            if assistant.isListening { notch.show() }
        case .released(let heldFor):
            if ignoreNextRelease { ignoreNextRelease = false; return }
            guard assistant.isListening else { return }
            if heldFor < Self.tapThreshold {
                handsFree = true
                notch.handsFree = true
            } else {
                assistant.finishListening()
            }
        case .interrupted:
            // fn was part of a shortcut (fn+arrow, fn+F-key), not a talk gesture.
            if ignoreNextRelease { ignoreNextRelease = false; return }
            if assistant.isListening, !handsFree { assistant.cancelListening() }
        }
    }

    /// Reopens the main window only when it was closed. Used at launch.
    private func revealWindowIfHidden() {
        let visible = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        if !visible { showWindow?() }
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

/// Watches the fn (🌐) key system-wide. Reads only modifier changes and whether another key was pressed during a
/// hold; typed characters are never inspected or stored.
@MainActor final class FnKeyMonitor {
    enum Event { case pressed, released(heldFor: TimeInterval), interrupted }
    private static let fnKeyCode: UInt16 = 63

    var onEvent: ((Event) -> Void)?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var pressedAt: Date?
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

    private func handle(type: NSEvent.EventType, keyCode: UInt16, fnDown: Bool) {
        switch type {
        case .keyDown:
            if pressedAt != nil { combined = true }
        case .flagsChanged:
            guard keyCode == Self.fnKeyCode else {
                if pressedAt != nil { combined = true } // another modifier joined the fn hold
                return
            }
            if fnDown, pressedAt == nil {
                pressedAt = Date()
                combined = false
                onEvent?(.pressed)
            } else if !fnDown, let start = pressedAt {
                pressedAt = nil
                onEvent?(combined ? .interrupted : .released(heldFor: Date().timeIntervalSince(start)))
            }
        default:
            break
        }
    }
}

