@preconcurrency import AppKit
import ApplicationServices
import Foundation

@MainActor protocol ZoomControlling: AnyObject {
    func execute(_ action: ActionType) async throws -> String
}

nonisolated enum ZoomControlKind: Equatable, Sendable {
    case newMeeting, startMeeting, mute, unmute, joinAudio, leaveMeeting, signIn
}

nonisolated struct ZoomControl: Equatable, Sendable {
    let id: String
    let kind: ZoomControlKind
    var enabled = true
}

nonisolated struct ZoomWindow: Equatable, Sendable {
    let id: String
    var isMeetingWindow = false
    var controls: [ZoomControl] = []
    var preview: Bool { isMeetingWindow && controls.contains { $0.kind == .startMeeting } }
    var active: Bool {
        isMeetingWindow && !preview && controls.contains { $0.kind == .leaveMeeting } &&
            controls.contains { [.mute, .unmute, .joinAudio].contains($0.kind) }
    }
}

nonisolated struct ZoomSnapshot: Equatable, Sendable {
    var running = true
    var trusted = true
    var complete = true
    var windows: [ZoomWindow] = []
    var unmuteBlocked = false

    func canPress(_ control: ZoomControl, in window: ZoomWindow) -> Bool {
        guard trusted, complete, windows.filter(\.active).count <= 1,
              let current = windows.first(where: { $0.id == window.id }),
              current.preview == window.preview, current.active == window.active,
              current.controls.filter({ $0.kind == control.kind }).count == 1,
              current.controls.contains(control), control.enabled else { return false }
        switch control.kind {
        case .newMeeting:
            return !windows.contains { $0.active || $0.preview } &&
                windows.flatMap(\.controls).filter { $0.kind == .newMeeting }.count == 1
        case .startMeeting:
            return windows.filter(\.preview).count == 1 && !windows.contains(where: \.active)
        case .mute, .unmute:
            return current.active && !current.controls.contains { $0.kind == .joinAudio } &&
                current.controls.filter { [.mute, .unmute].contains($0.kind) }.count == 1 &&
                (control.kind != .unmute || !unmuteBlocked)
        default: return false
        }
    }
}

/// AX handles remain inside this adapter; neither the planner nor the service stores them.
@MainActor protocol ZoomAccessibility: AnyObject {
    func open() async throws
    func snapshot() throws -> ZoomSnapshot
    /// Re-inspects and revalidates the exact window/control immediately before pressing.
    func press(_ control: ZoomControl, in window: ZoomWindow) throws
}

@MainActor final class ZoomControlService: ZoomControlling {
    private let accessibility: any ZoomAccessibility
    private let pause: () async throws -> Void
    private let attempts: Int
    private var busy = false

    init(accessibility: (any ZoomAccessibility)? = nil, attempts: Int = 32,
         pause: @escaping () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }) {
        self.accessibility = accessibility ?? NativeZoomAccessibility()
        self.attempts = attempts
        self.pause = pause
    }

    func execute(_ action: ActionType) async throws -> String {
        guard [.startZoomMeeting, .muteZoomMicrophone, .unmuteZoomMicrophone].contains(action), !busy else {
            throw GuidanceError.unsafeAction
        }
        busy = true
        defer { busy = false }
        var state = try read()
        if action == .startZoomMeeting {
            if !state.running {
                try Task.checkCancellation()
                try await accessibility.open()
                state = try await wait { $0.running && !$0.windows.isEmpty }
            }
            return try await start(from: state)
        }
        let meetings = state.windows.filter(\.active)
        guard state.running, !meetings.isEmpty else {
            throw AssistantFailure("I couldn’t find an active Zoom meeting. Do you mean your Zoom microphone? Start or join the meeting first.")
        }
        guard meetings.count == 1, let meeting = meetings.first else { throw ambiguous() }
        return try await setMicrophone(action == .muteZoomMicrophone, in: meeting, state: state)
    }

    private func read() throws -> ZoomSnapshot {
        try Task.checkCancellation()
        let state = try accessibility.snapshot()
        guard state.trusted else {
            throw AssistantFailure("Accessibility access is off. Enable Mamo in Settings → Permissions, then ask again.")
        }
        guard state.complete else {
            throw AssistantFailure("I couldn’t read Zoom’s controls safely. Bring the meeting window forward and ask again.")
        }
        return state
    }

    private func wait(until predicate: (ZoomSnapshot) -> Bool) async throws -> ZoomSnapshot {
        for _ in 0..<attempts {
            let state = try read()
            if predicate(state) { return state }
            if state.windows.contains(where: { $0.controls.contains { $0.kind == .signIn } }) {
                throw AssistantFailure("Zoom needs you to sign in. Sign in to Zoom, then ask me to start the meeting again.")
            }
            try await pause()
        }
        throw AssistantFailure("Zoom hasn’t confirmed the result. Check Zoom before asking again; I won’t repeat the action automatically.")
    }

    private func start(from initial: ZoomSnapshot) async throws -> String {
        let active = initial.windows.filter(\.active)
        guard active.count <= 1 else { throw ambiguous() }
        if !active.isEmpty { return "Your Zoom meeting is already active." }
        let previews = initial.windows.filter(\.preview)
        guard previews.count <= 1 else { throw ambiguous() }
        var state = initial
        if previews.isEmpty {
            let targets = targets(.newMeeting, in: state)
            guard targets.count == 1, let target = targets.first else { throw unavailable(state) }
            try press(target)
            // New Meeting can either enter directly or open a preview. Never press New Meeting twice.
            state = try await wait { $0.windows.contains { $0.active || $0.preview } }
        }
        if state.windows.filter(\.active).count == 1, !state.windows.contains(where: \.preview) {
            return "Started your Zoom meeting."
        }
        let ready = state.windows.filter(\.preview)
        guard ready.count == 1, let preview = ready.first else { throw ambiguous() }
        let starts = preview.controls.filter { $0.kind == .startMeeting }
        guard starts.count == 1, let start = starts.first else { throw unavailable(state) }
        try press((preview, start))
        // Zoom may replace the preview's native window when the call starts.
        let result = try await wait { $0.windows.contains(where: \.active) && !$0.windows.contains(where: \.preview) }
        guard result.windows.filter(\.active).count == 1 else { throw ambiguous() }
        return "Started your Zoom meeting."
    }

    private func setMicrophone(_ muted: Bool, in meeting: ZoomWindow, state: ZoomSnapshot) async throws -> String {
        if state.unmuteBlocked && !muted { throw blocked() }
        guard !meeting.controls.contains(where: { $0.kind == .joinAudio }) else {
            throw AssistantFailure("Zoom’s audio isn’t connected. Connect audio in Zoom, then ask me to mute or unmute you.")
        }
        // The button describes the next action, not the current state.
        let desired: ZoomControlKind = muted ? .unmute : .mute
        let opposite: ZoomControlKind = muted ? .mute : .unmute
        let controls = meeting.controls.filter { [.mute, .unmute].contains($0.kind) }
        guard controls.count == 1, let control = controls.first else { throw unavailable(state) }
        if control.kind == desired { return "Your Zoom microphone is already \(muted ? "muted" : "on")." }
        guard control.kind == opposite else { throw unavailable(state) }
        try press((meeting, control))
        let result = try await wait {
            (!muted && $0.unmuteBlocked) || $0.windows.contains { window in
                window.id == meeting.id && window.active &&
                    window.controls.filter { [.mute, .unmute].contains($0.kind) }.map(\.kind) == [desired]
            }
        }
        if result.unmuteBlocked && !muted { throw blocked() }
        guard result.windows.filter(\.active).count == 1 else { throw ambiguous() }
        return "Your Zoom microphone is \(muted ? "muted" : "on")."
    }

    private func press(_ target: (ZoomWindow, ZoomControl)) throws {
        try Task.checkCancellation()
        guard target.1.enabled else {
            throw AssistantFailure("That Zoom control is unavailable. Check Zoom for a permission or host restriction, then ask again.")
        }
        try accessibility.press(target.1, in: target.0)
    }
    private func targets(_ kind: ZoomControlKind, in state: ZoomSnapshot) -> [(ZoomWindow, ZoomControl)] {
        state.windows.flatMap { window in window.controls.filter { $0.kind == kind }.map { (window, $0) } }
    }
    private func ambiguous() -> AssistantFailure {
        AssistantFailure("More than one Zoom meeting or control is available. I can’t safely choose which one to change.")
    }
    private func blocked() -> AssistantFailure {
        AssistantFailure("Zoom isn’t allowing you to unmute. Ask the meeting host to allow it.")
    }
    private func unavailable(_ state: ZoomSnapshot) -> AssistantFailure {
        if state.windows.contains(where: { $0.controls.contains { $0.kind == .signIn } }) {
            return AssistantFailure("Zoom needs you to sign in. Sign in to Zoom, then ask again.")
        }
        return AssistantFailure("I couldn’t identify the Zoom control safely. Bring Zoom’s Home or meeting window forward and ask again.")
    }
}

@MainActor final class NativeZoomAccessibility: ZoomAccessibility {
    private let launcher: any AppLaunching
    private var handles: [String: AXUIElement] = [:]
    init(launcher: any AppLaunching = MacAppLauncher()) { self.launcher = launcher }

    func open() async throws {
        switch await launcher.openApplication(named: "Zoom") {
        case .opened: return
        case .notFound: throw AssistantFailure("Zoom isn’t installed. Install Zoom before asking me to start a meeting.")
        case .failed: throw AssistantFailure("Zoom couldn’t open. Open Zoom and ask again.")
        }
    }

    func snapshot() throws -> ZoomSnapshot {
        handles = [:]
        guard AXIsProcessTrusted() else { return .init(trusted: false) }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "us.zoom.xos")
        guard !apps.isEmpty else { return .init(running: false) }
        guard apps.count == 1, let app = apps.first else { return .init(complete: false) }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.05)
        guard let windows = value(root, kAXWindowsAttribute) as? [AXUIElement] else { return .init(complete: false) }
        var result = ZoomSnapshot()
        var budget = 800
        let deadline = Date().addingTimeInterval(1)
        for window in windows {
            let id = "\(app.processIdentifier):\(CFHash(window))"
            let identifier = string(window, kAXIdentifierAttribute)
            var entry = ZoomWindow(id: id, isMeetingWindow: identifier == "zm.meeting.window.main")
            var previewEvidence = false
            var visited = Set<CFHashCode>()
            func visit(_ element: AXUIElement, depth: Int, toolbar: Bool) {
                guard !Task.isCancelled, budget > 0, Date() < deadline, depth < 24 else { result.complete = false; return }
                guard visited.insert(CFHash(element)).inserted else { return }
                budget -= 1
                let role = string(element, kAXRoleAttribute)
                let elementID = string(element, kAXIdentifierAttribute)
                let inToolbar = toolbar || role == kAXToolbarRole || elementID.contains("controlbar")
                let labels = [string(element, kAXTitleAttribute), string(element, kAXDescriptionAttribute), string(element, kAXHelpAttribute)]
                if role == kAXCheckBoxRole, labels.contains(where: {
                    ["always show this preview when joining", "always show video preview dialog"].contains($0.lowercased())
                }) { previewEvidence = true }
                if labels.contains(where: { $0.lowercased().contains("host is not allowing") || $0.lowercased().contains("host has disabled") && $0.lowercased().contains("unmute") }) {
                    result.unmuteBlocked = true
                }
                if role == kAXButtonRole,
                   let kind = Self.kind(labels: labels, identifier: elementID, meeting: entry.isMeetingWindow, toolbar: inToolbar) {
                    let controlID = "\(id):\(CFHash(element))"
                    let enabled = (value(element, kAXEnabledAttribute) as? Bool) == true
                    entry.controls.append(.init(id: controlID, kind: kind, enabled: enabled))
                    handles[controlID] = element
                }
                if let children = value(element, kAXChildrenAttribute) as? [AXUIElement] {
                    for child in children { visit(child, depth: depth + 1, toolbar: inToolbar) }
                }
            }
            visit(window, depth: 0, toolbar: false)
            // A generic Start button elsewhere in a live meeting must not become
            // authorization to start a meeting. Require the known preview setting.
            if !previewEvidence { entry.controls.removeAll { $0.kind == .startMeeting } }
            result.windows.append(entry)
        }
        return result
    }

    func press(_ control: ZoomControl, in window: ZoomWindow) throws {
        let fresh = try snapshot()
        guard fresh.canPress(control, in: window),
              let handle = handles[control.id] else {
            throw AssistantFailure("Zoom’s controls changed before I could act. Nothing was pressed. Ask again when Zoom is ready.")
        }
        try Task.checkCancellation()
        guard AXUIElementPerformAction(handle, kAXPressAction as CFString) == .success else {
            throw AssistantFailure("Zoom didn’t confirm the button press. Check Zoom before asking again; I won’t repeat it automatically.")
        }
    }

    /// Exact app-owned labels only; participant-row Mute buttons are never candidates.
    nonisolated static func kind(labels: [String], identifier: String, meeting: Bool, toolbar: Bool) -> ZoomControlKind? {
        let names = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if names.contains("sign in") { return .signIn }
        if !meeting, names.contains(where: { ["new meeting", "start new meeting"].contains($0) }) { return .newMeeting }
        if meeting, names.contains(where: { ["start", "start meeting"].contains($0) }) { return .startMeeting }
        guard meeting else { return nil }
        if names.contains(where: { ["end", "leave", "end meeting", "leave meeting"].contains($0) }) { return .leaveMeeting }
        guard identifier == "Audio" || toolbar else { return nil }
        if names.contains(where: { ["join audio", "join audio by computer", "join with computer audio"].contains($0) }) { return .joinAudio }
        if names.contains("unmute") || names.contains("audio, turn on, currently muted") { return .unmute }
        if names.contains("mute") || names.contains("audio, turn off, currently unmuted") { return .mute }
        return nil
    }

    private func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var output: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &output) == .success else { return nil }
        return output
    }
    private func string(_ element: AXUIElement, _ key: String) -> String {
        (value(element, key) as? String) ?? ""
    }
}
