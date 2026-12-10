@preconcurrency import AppKit
import ApplicationServices
import AVFoundation
import Speech
import Contacts
import CoreLocation

/// Everything Mamo needs from macOS, in one place: what's granted, and how to ask for each.
/// Used by the setup checklist, Settings, and the panel's "Mamo needs permission" reminder.
@MainActor final class PermissionManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = PermissionManager()

    @Published var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var speech = SFSpeechRecognizer.authorizationStatus()
    @Published var accessibility = AXIsProcessTrusted()
    @Published var contacts = CNContactStore.authorizationStatus(for: .contacts)
    /// macOS caches this per process; a new grant only shows after Mamo relaunches.
    @Published var screenRecording = CGPreflightScreenCaptureAccess()
    @Published var location: CLAuthorizationStatus = CLLocationManager().authorizationStatus
    /// Apple events to Notes and Messages (saving notes, sending texts).
    @Published var automation: [String: AutomationState] = [:]
    private let locationManager = CLLocationManager()

    enum AutomationState: Equatable, Sendable { case granted, denied, notAsked, appNotRunning }
    nonisolated static let automationTargets = [("com.apple.Notes", "Notes"), ("com.apple.MobileSMS", "Messages")]

    override init() {
        super.init()
        locationManager.delegate = self
        refreshAutomation()
    }

    /// The ones Mamo can't work without: hearing you, understanding you, and fn from any app.
    var missingRequired: [String] {
        var missing: [String] = []
        if microphone != .authorized { missing.append("Microphone") }
        if speech != .authorized { missing.append("Speech Recognition") }
        if !accessibility { missing.append("Accessibility") }
        return missing
    }

    func refresh() {
        // Assign only on change so polling does not re-render the view every tick.
        let mic = AVCaptureDevice.authorizationStatus(for: .audio); if mic != microphone { microphone = mic }
        let sp = SFSpeechRecognizer.authorizationStatus(); if sp != speech { speech = sp }
        let ax = AXIsProcessTrusted(); if ax != accessibility { accessibility = ax }
        let cn = CNContactStore.authorizationStatus(for: .contacts); if cn != contacts { contacts = cn }
        let sr = CGPreflightScreenCaptureAccess(); if sr != screenRecording { screenRecording = sr }
        let loc = locationManager.authorizationStatus; if loc != location { location = loc }
    }

    // MARK: Asking

    func requestMicrophone() async {
        if microphone == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) } else { Self.openPane("Privacy_Microphone") }
        refresh()
    }

    func requestSpeech() async {
        if speech == .notDetermined { _ = await Self.requestSpeechAuthorization() } else { Self.openPane("Privacy_SpeechRecognition") }
        refresh()
    }

    func requestAccessibility() {
        // Shows macOS's own prompt with an "Open System Settings" button, then we open the right page too.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        Self.openPane("Privacy_Accessibility")
    }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() { Self.openPane("Privacy_ScreenCapture") }
        refresh()
    }

    func requestContacts() async {
        if contacts == .notDetermined { _ = try? await CNContactStore().requestAccess(for: .contacts) } else { Self.openPane("Privacy_Contacts") }
        refresh()
    }

    func requestLocation() {
        if location == .notDetermined { locationManager.requestWhenInUseAuthorization() } else { Self.openPane("Privacy_LocationServices") }
    }

    /// Asks macOS to let Mamo control Notes and Messages now, instead of in the middle of the first note or text.
    /// The apps are started hidden if needed, because macOS can only ask about a running app.
    func requestAutomation() async {
        for (bundleID, _) in Self.automationTargets {
            if automation[bundleID] == .denied { Self.openPane("Privacy_Automation"); continue }
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.hides = true
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                try? await Task.sleep(for: .milliseconds(800))
            }
            automation[bundleID] = await Self.automationState(bundleID, ask: true)
        }
    }

    func refreshAutomation() {
        Task {
            for (bundleID, _) in Self.automationTargets {
                let state = await Self.automationState(bundleID, ask: false)
                if automation[bundleID] != state { automation[bundleID] = state }
            }
        }
    }

    var automationGranted: Bool { Self.automationTargets.allSatisfy { automation[$0.0] == .granted } }

    // These run on background threads (system callbacks, a blocking Apple Events check): keep them nonisolated
    // so Swift's main-actor checks never trap.
    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    private nonisolated static func automationState(_ bundleID: String, ask: Bool) async -> AutomationState {
        await Task.detached {
            var target = AEAddressDesc()
            guard let data = bundleID.data(using: .utf8) else { return AutomationState.notAsked }
            let created = data.withUnsafeBytes { bytes in
                AECreateDesc(typeApplicationBundleID, bytes.baseAddress, data.count, &target)
            }
            guard created == noErr else { return .notAsked }
            defer { AEDisposeDesc(&target) }
            switch AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, ask) {
            case noErr: return .granted
            case OSStatus(errAEEventNotPermitted): return .denied
            case OSStatus(procNotFound): return .appNotRunning
            default: return .notAsked
            }
        }.value
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.refresh() }
    }

    static func openPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }

    /// Quits and reopens Mamo so macOS applies a newly granted Screen Recording permission.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
    static let settingURLs: [String: String] = [
        "General": "x-apple.systempreferences:com.apple.systempreferences",
        "Sound": "x-apple.systempreferences:com.apple.Sound-Settings.extension",
        "Wi-Fi": "x-apple.systempreferences:com.apple.wifi-settings-extension",
        "Accessibility": "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
        "Microphone": "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
        "Speech Recognition": "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition",
        "Contacts": "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts",
        "Screen Recording": "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    ]
}

@MainActor final class SafeComputerExecutor {
    private let launcher = MacAppLauncher()
    private let bundleIDs = ["Finder": "com.apple.finder", "Photos": "com.apple.Photos",
        "Zoom": "us.zoom.xos", "Safari": "com.apple.Safari",
        "App Store": "com.apple.AppStore", "System Settings": "com.apple.systempreferences"]

    /// Opening apps/settings runs directly; deeper actions use the Continue handler.
    func execute(_ proposal: ComputerAction) async throws -> String {
        let action = try proposal.validated()
        switch action.type {
        case .checkWiFi, .findMeeting, .startRecording, .stopRecording, .shareSummary, .draftMessage, .useComputer,
             .startZoomMeeting, .muteZoomMicrophone, .unmuteZoomMicrophone:
            throw GuidanceError.unsafeAction // These capabilities are owned by ActionRuntime.
        case .none: return "No action was needed."
        case .openApplication:
            let result = await launcher.openApplication(named: action.application!)
            switch result {
            case .opened: return "Opened \(action.application!)."
            case .notFound, .failed:
                throw AssistantFailure("I couldn’t open \(action.application!). Check that it’s installed, or ask me to open another app.")
            }
        case .focusApplication:
            let result = await launcher.openApplication(named: action.application!)
            switch result {
            case .opened: return "Brought \(action.application!) forward."
            case .notFound, .failed:
                throw AssistantFailure("I couldn’t bring \(action.application!) forward. Check that it’s installed, or ask me to open another app.")
            }
        case .openSettings:
            guard let value = PermissionManager.settingURLs[action.element!], let url = URL(string: value),
                  NSWorkspace.shared.open(url) else { throw GuidanceError.targetChanged }
            return "Opened \(action.element!) settings."
        case .openURL:
            guard let value = action.text, let url = URL(string: value), NSWorkspace.shared.open(url) else {
                throw GuidanceError.targetChanged
            }
            return "Opened the link."
        case .searchWeb:
            guard let query = action.text, let url = ComputerAction.searchURL(query) else { throw GuidanceError.targetChanged }
            let browser = action.application.flatMap(ComputerAction.browserBundleID)
                .flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            if let browser {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: configuration)
                return "Searched for “\(query)” in \(action.application!)."
            }
            guard NSWorkspace.shared.open(url) else { throw GuidanceError.targetChanged }
            return action.application == nil ? "Searched the web for “\(query)”."
                : "\(action.application!) isn’t installed, so I searched for “\(query)” in your usual browser."
        case .sendMessage:
            guard await runAppleScript(Self.messagesScript, arguments: [action.application!, action.text!]) else {
                throw GuidanceError.targetChanged
            }
            return "The message was sent."
        case .createNote:
            guard await runAppleScript(Self.notesScript, arguments: [action.element!, action.text!]) else {
                throw GuidanceError.targetChanged
            }
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Notes").first?.activate()
            return "Created your note."
        case .inspect, .click, .typeText:
            guard AXIsProcessTrusted() else { throw GuidanceError.permission }
            guard let id = bundleIDs[action.application!],
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else {
                throw GuidanceError.targetChanged
            }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.5)
            if action.type == .inspect {
                guard let focused = value(root, kAXFocusedUIElementAttribute) else { throw GuidanceError.targetChanged }
                let element = unsafeDowncastAX(focused)
                guard string(element, kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { throw GuidanceError.targetChanged }
                let label = string(element, kAXTitleAttribute) ?? string(element, kAXDescriptionAttribute) ?? "Unlabeled control"
                // This result is displayed locally, never appended to the AI transcript.
                return "Focused control: \(label.prefix(160)). Tell me what you see."
            }
            // Resolve again immediately before the mutation; never trust an AX pointer from the model.
            let matches = find(root, title: action.element!, depth: 0)
            guard matches.count == 1, let target = matches.first,
                  (value(target, kAXEnabledAttribute) as? Bool) == true else { throw GuidanceError.targetChanged }
            if action.type == .click {
                guard string(target, kAXRoleAttribute) == kAXButtonRole,
                      AXUIElementPerformAction(target, kAXPressAction as CFString) == .success else { throw GuidanceError.targetChanged }
            } else {
                guard string(target, kAXRoleAttribute) == kAXTextFieldRole,
                      string(target, kAXSubroleAttribute) == kAXSearchFieldSubrole else { throw GuidanceError.targetChanged }
                var settable = DarwinBoolean(false)
                guard AXUIElementIsAttributeSettable(target, kAXValueAttribute as CFString, &settable) == .success,
                      settable.boolValue,
                      AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, action.text! as CFString) == .success else {
                    throw GuidanceError.targetChanged
                }
            }
            return "Done. What do you see?"
        }
    }
    private func runAppleScript(_ source: String, arguments: [String]) async -> Bool {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source, "--"] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch { return false }
        }.value
    }
    private static let messagesScript = """
    on run argv
        set recipientAddress to item 1 of argv
        set messageText to item 2 of argv
        tell application "Messages"
            activate
            set targetService to first service whose service type = iMessage
            set targetBuddy to buddy recipientAddress of targetService
            send messageText to targetBuddy
        end tell
    end run
    """
    private static let notesScript = """
    on run argv
        set noteTitle to item 1 of argv
        set noteText to item 2 of argv
        tell application "Notes"
            set targetAccount to default account
            set targetFolder to first folder of targetAccount whose name is "Notes"
            set createdNote to make new note at targetFolder with properties {name:noteTitle, body:noteText}
            show createdNote
            activate
        end tell
    end run
    """
    private func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }
    private func unsafeDowncastAX(_ value: CFTypeRef) -> AXUIElement { value as! AXUIElement }
    private func string(_ element: AXUIElement, _ attribute: String) -> String? { value(element, attribute) as? String }
    private func find(_ element: AXUIElement, title: String, depth: Int) -> [AXUIElement] {
        guard depth < 12 else { return [] }
        var matches: [AXUIElement] = []
        if string(element, kAXTitleAttribute) == title || string(element, kAXDescriptionAttribute) == title {
            matches.append(element)
        }
        let children = (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        for child in children.prefix(150) { matches += find(child, title: title, depth: depth + 1) }
        return matches
    }
}
