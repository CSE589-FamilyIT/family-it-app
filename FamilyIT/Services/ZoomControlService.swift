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

nonisolated enum ZoomInspectionIssue: String, Error, Sendable {
    case multipleProcesses, windowsUnavailable, nodeUnavailable, nodeLimit, depthLimit, timedOut

    var message: String {
        switch self {
        case .multipleProcesses: "More than one copy of Zoom is running. Quit the extra copy, then ask again."
        case .windowsUnavailable: "Zoom isn’t sharing its windows yet. Wait a moment and ask again."
        case .nodeUnavailable: "Zoom’s controls changed or didn’t respond while I was reading them. Wait a moment and ask again."
        case .nodeLimit, .depthLimit: "Zoom’s control layout is too large to read safely. Close extra Zoom panels and ask again."
        case .timedOut: "Zoom took too long to share its controls. Wait a moment and ask again."
        }
    }
}

/// Zoom couldn't be read or the control couldn't be identified, and nothing was pressed. Only this failure
/// may be handed to the screen agent: anything after a press could repeat or undo it.
nonisolated struct ZoomNotPressed: Error, LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

nonisolated struct ZoomSnapshot: Equatable, Sendable {
    var running = true
    var trusted = true
    var complete = true
    var windows: [ZoomWindow] = []
    var unmuteBlocked = false
    var inspectionIssue: ZoomInspectionIssue? = nil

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
    private let now: () -> TimeInterval
    private var busy = false

    init(accessibility: (any ZoomAccessibility)? = nil, attempts: Int = 32,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         pause: @escaping () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }) {
        self.accessibility = accessibility ?? NativeZoomAccessibility()
        self.attempts = attempts
        self.now = now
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
            throw ZoomNotPressed(state.inspectionIssue?.message ?? "I couldn’t fully read Zoom’s controls. Wait a moment and ask again.")
        }
        return state
    }

    private func wait(until predicate: (ZoomSnapshot) -> Bool) async throws -> ZoomSnapshot {
        let deadline = now() + 8
        for _ in 0..<attempts {
            if now() >= deadline { break }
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
    private func unavailable(_ state: ZoomSnapshot) -> Error {
        if state.windows.contains(where: { $0.controls.contains { $0.kind == .signIn } }) {
            return AssistantFailure("Zoom needs you to sign in. Sign in to Zoom, then ask again.")
        }
        return ZoomNotPressed("I couldn’t identify the Zoom control safely. Bring Zoom’s Home or meeting window forward and ask again.")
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
        guard apps.count == 1, let app = apps.first else {
            return .init(complete: false, inspectionIssue: .multipleProcesses)
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.2)
        guard let windows = value(root, kAXWindowsAttribute) as? [AXUIElement] else {
            return .init(complete: false, inspectionIssue: .windowsUnavailable)
        }
        let roots = windows.map { ZoomAXReference(element: $0) }
        let scanner = ZoomTreeScanner<ZoomAXReference>()
        let scan = scanner.scan(roots: roots, id: { "\(app.processIdentifier):\(CFHash($0.element))" }) { reference in
            let attributes = try self.attributes(reference.element)
            return ZoomAXNode(role: attributes[kAXRoleAttribute] as? String ?? "",
                identifier: attributes[kAXIdentifierAttribute] as? String ?? "",
                labels: [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].compactMap { attributes[$0] as? String },
                enabled: attributes[kAXEnabledAttribute] as? Bool == true,
                children: (attributes[kAXChildrenAttribute] as? [AXUIElement] ?? []).map { ZoomAXReference(element: $0) })
        }
        handles = scan.handles.mapValues(\.element)
        if let issue = scan.snapshot.inspectionIssue {
            // Local diagnostics contain counts and failure categories, never screen text.
            print("Mamo Zoom inspection: \(issue.rawValue), nodes=\(scan.nodesRead)")
        }
        return scan.snapshot
    }

    func press(_ control: ZoomControl, in window: ZoomWindow) throws {
        let fresh = try snapshot()
        guard fresh.canPress(control, in: window),
              let handle = handles[control.id] else {
            throw ZoomNotPressed("Zoom’s controls changed before I could act. Nothing was pressed. Ask again when Zoom is ready.")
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
        guard identifier.lowercased() == "audio" || toolbar else { return nil }
        if names.contains(where: { ["join audio", "join audio by computer", "join with computer audio"].contains($0) }) { return .joinAudio }
        if names.contains("unmute") || names.contains("unmute my audio") || names.contains("audio, turn on, currently muted") { return .unmute }
        if names.contains("mute") || names.contains("mute my audio") || names.contains("audio, turn off, currently unmuted") { return .mute }
        return nil
    }

    private func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var output: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &output) == .success else { return nil }
        return output
    }
    private func attributes(_ element: AXUIElement) throws -> [String: Any] {
        // AX timeouts are per object, not inherited from the application root.
        AXUIElementSetMessagingTimeout(element, 0.2)
        let keys = [kAXRoleAttribute, kAXIdentifierAttribute, kAXTitleAttribute,
                    kAXDescriptionAttribute, kAXHelpAttribute, kAXEnabledAttribute, kAXChildrenAttribute]
        var values: CFArray?
        // One IPC per node instead of seven synchronous round trips to Zoom.
        let error = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values)
        guard error == .success, let values = values as? [Any], values.count == keys.count else {
            throw ZoomInspectionIssue.nodeUnavailable
        }
        return try Self.decodeAttributes(keys: keys, values: values)
    }

    static func decodeAttributes(keys: [String], values: [Any]) throws -> [String: Any] {
        guard keys.count == values.count else { throw ZoomInspectionIssue.nodeUnavailable }
        var result: [String: Any] = [:]
        for (key, value) in zip(keys, values) {
            if CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() {
                let axValue = unsafeBitCast(value as CFTypeRef, to: AXValue.self)
                if AXValueGetType(axValue) == .axError {
                    var attributeError = AXError.success
                    guard AXValueGetValue(axValue, .axError, &attributeError),
                          Self.isAbsentAttribute(attributeError) else { throw ZoomInspectionIssue.nodeUnavailable }
                    continue
                }
            }
            if CFGetTypeID(value as CFTypeRef) != CFNullGetTypeID() { result[key] = value }
        }
        return result
    }

    nonisolated static func isAbsentAttribute(_ error: AXError) -> Bool {
        error == .attributeUnsupported || error == .noValue
    }
}

/// Hash equality alone is not enough: two different AX elements may share a hash.
private struct ZoomAXReference: Hashable {
    let element: AXUIElement
    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}

/// Shared scanner used by the native adapter and fixture tests of real Zoom layouts.
nonisolated struct ZoomAXNode<Node> {
    var role: String
    var identifier = ""
    var labels: [String] = []
    var enabled = false
    var children: [Node] = []
}

struct ZoomTreeScanner<Node: Hashable> {
    var maxNodes = 800
    var maxDepth = 24
    var timeout: TimeInterval = 3
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    func scan(roots: [Node], id: (Node) -> String, read: (Node) throws -> ZoomAXNode<Node>)
        -> (snapshot: ZoomSnapshot, handles: [String: Node], nodesRead: Int) {
        var state = ZoomSnapshot()
        var handles: [String: Node] = [:]
        var nodesRead = 0
        let deadline = now() + timeout
        func fail(_ issue: ZoomInspectionIssue) {
            state.complete = false
            if state.inspectionIssue == nil { state.inspectionIssue = issue }
        }
        for root in roots {
            guard state.complete else { break }
            var window = ZoomWindow(id: id(root))
            var previewEvidence = false
            var visited = Set<Node>()
            func visit(_ node: Node, depth: Int, toolbar: Bool) {
                guard state.complete else { return }
                guard !visited.contains(node) else { return }
                if Task.isCancelled { fail(.nodeUnavailable); return }
                if nodesRead >= maxNodes { fail(.nodeLimit); return }
                if now() >= deadline { fail(.timedOut); return }
                if depth >= maxDepth { fail(.depthLimit); return }
                visited.insert(node)
                let data: ZoomAXNode<Node>
                do { data = try read(node) } catch { fail(.nodeUnavailable); return }
                nodesRead += 1
                // Include the final read in the budget even if this is a leaf.
                if now() >= deadline { fail(.timedOut); return }
                if depth == 0 { window.isMeetingWindow = data.identifier == "zm.meeting.window.main" }
                let inToolbar = toolbar || data.role == kAXToolbarRole || data.identifier.contains("controlbar")
                let labels = data.labels.map { $0.lowercased() }
                if data.role == kAXCheckBoxRole, labels.contains(where: {
                    ["always show this preview when joining", "always show video preview dialog"].contains($0)
                }) { previewEvidence = true }
                if labels.contains(where: { $0.contains("host is not allowing") || $0.contains("host has disabled") && $0.contains("unmute") }) {
                    state.unmuteBlocked = true
                }
                if data.role == kAXButtonRole,
                   let kind = NativeZoomAccessibility.kind(labels: data.labels, identifier: data.identifier,
                        meeting: window.isMeetingWindow, toolbar: inToolbar) {
                    let controlID = "\(window.id):\(id(node))"
                    window.controls.append(.init(id: controlID, kind: kind, enabled: data.enabled))
                    handles[controlID] = node
                }
                for child in data.children {
                    visit(child, depth: depth + 1, toolbar: inToolbar)
                    if !state.complete { break }
                }
            }
            visit(root, depth: 0, toolbar: false)
            if !previewEvidence { window.controls.removeAll { $0.kind == .startMeeting } }
            state.windows.append(window)
        }
        if !state.complete { handles = [:] }
        return (state, handles, nodesRead)
    }
}
