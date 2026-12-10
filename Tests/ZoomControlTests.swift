import Foundation
import ApplicationServices
import Testing
@testable import FamilyITCore

private func zoomHome() -> ZoomWindow {
    .init(id: "home", controls: [.init(id: "new", kind: .newMeeting)])
}
private func zoomPreview(_ id: String = "meeting") -> ZoomWindow {
    .init(id: id, isMeetingWindow: true, controls: [
        .init(id: "start", kind: .startMeeting), .init(id: "audio", kind: .mute)
    ])
}
private func zoomMeeting(muted: Bool = false, id: String = "meeting", connected: Bool = true) -> ZoomWindow {
    .init(id: id, isMeetingWindow: true, controls: [
        .init(id: "audio", kind: connected ? (muted ? .unmute : .mute) : .joinAudio),
        .init(id: "leave", kind: .leaveMeeting)
    ])
}

@MainActor private final class FakeZoomAccessibility: ZoomAccessibility {
    var state: ZoomSnapshot
    var presses: [ZoomControlKind] = []
    var openCount = 0
    var reads = 0
    var failLaunch = false
    var failPress = false
    var ignorePress = false
    var skipPreview = false
    var replacePreviewWindow = false
    var blockAfterPress = false
    var onRead: (() -> Void)?
    init(_ windows: [ZoomWindow] = []) { state = .init(windows: windows) }
    func snapshot() throws -> ZoomSnapshot {
        reads += 1
        onRead?()
        return state
    }
    func open() async throws {
        openCount += 1
        if failLaunch { throw AssistantFailure("Zoom isn’t installed.") }
        state.running = true; state.windows = [zoomHome()]
    }
    func press(_ control: ZoomControl, in window: ZoomWindow) throws {
        if failPress { throw AssistantFailure("Zoom’s controls changed. Nothing was pressed.") }
        presses.append(control.kind)
        if ignorePress { return }
        switch control.kind {
        case .newMeeting: state.windows = [skipPreview ? zoomMeeting() : zoomPreview()]
        case .startMeeting: state.windows = [zoomMeeting(id: replacePreviewWindow ? "new-meeting-window" : window.id)]
        case .mute: state.windows = [zoomMeeting(muted: true, id: window.id)]
        case .unmute:
            if blockAfterPress { state.unmuteBlocked = true }
            else { state.windows = [zoomMeeting(id: window.id)] }
        default: Issue.record("Unexpected control pressed")
        }
    }
    func service() -> ZoomControlService { .init(accessibility: self, attempts: 3, pause: {}) }
}

@Test func zoomRoutesBeforeRecordingWithoutInspectingMessageOrNoteBodies() throws {
    for text in ["Start meeting", "Start a Zoom meeting", "Please start my Zoom meeting", "Can you start a meeting in Zoom?"] {
        #expect(ActionRouter.route(text)?.actions.map(\.type) == [.startZoomMeeting])
    }
    for text in ["mute me", "Please mute my Zoom microphone", "Can you mute me in Zoom?"] {
        #expect(ActionRouter.route(text)?.actions.map(\.type) == [.muteZoomMicrophone])
    }
    for text in ["unmute me", "Unmute my mic in Zoom", "Could you please unmute my Zoom microphone?"] {
        #expect(ActionRouter.route(text)?.actions.map(\.type) == [.unmuteZoomMicrophone])
    }
    #expect(ActionRouter.route("Start a Zoom meeting then mute me")?.actions.map(\.type) == [.startZoomMeeting, .muteZoomMicrophone])
    #expect(ActionRouter.route("Start meeting then start taking notes")?.actions.map(\.type) == [.startZoomMeeting, .startRecording])
    #expect(ActionRouter.route("Text John that start meeting then mute me")?.actions.map(\.type) == [.sendMessage])
    #expect(ActionRouter.route("Create a note called Test saying start meeting then unmute me")?.actions.map(\.type) == [.createNote])
    for text in ["Don't start meeting", "Do not unmute me", "Please don't start recording the meeting"] {
        #expect(ActionRouter.route(text)?.actions.isEmpty == true)
    }
    for text in ["Start taking meeting notes", "Can you take meeting notes?", "Record my Zoom meeting"] {
        #expect(ActionRouter.route(text)?.actions.map(\.type) == [.startRecording])
    }
    #expect(ActionRouter.route("Open Zoom")?.actions.map(\.type) == [.openApplication])
    #expect(ActionRouter.route("Join my doctor's meeting")?.actions.map(\.type) == [.findMeeting])
    #expect(ActionRouter.route("Stop recording")?.actions.map(\.type) == [.stopRecording])
}

@Test func zoomActionsRejectArbitraryFieldsAndDecodeWithPlannerSchema() throws {
    for type in [ActionType.startZoomMeeting, .muteZoomMicrophone, .unmuteZoomMicrophone] {
        #expect(try ComputerAction(type: type).validated().type == type)
        for action in [ComputerAction(type: type, application: "Zoom"), .init(type: type, element: "Start"),
                       .init(type: type, text: "script"), .init(type: type, requiresConfirmation: false)] {
            #expect(throws: GuidanceError.self) { try action.validated() }
        }
        let data = try JSONEncoder().encode(ActionPlan(reply: "", actions: [.init(type: type)]))
        #expect(try ActionPlan.decode(data).actions.first?.type == type)
        #expect(ActionPlanner.schema.contains(type.rawValue))
    }
    #expect(throws: GuidanceError.self) { try ComputerAction(type: .click, application: "Zoom", element: "Start").validated() }
}

@Test @MainActor func zoomStartsThroughHomeAndPreviewOrDirectEntry() async throws {
    for direct in [false, true] {
        let ax = FakeZoomAccessibility([zoomHome()]); ax.skipPreview = direct
        let result = try await ax.service().execute(.startZoomMeeting)
        #expect(result == "Started your Zoom meeting.")
        #expect(ax.presses == (direct ? [.newMeeting] : [.newMeeting, .startMeeting]))
        #expect(ax.state.windows.first?.active == true)
    }
    let ax = FakeZoomAccessibility([zoomPreview()])
    #expect(try await ax.service().execute(.startZoomMeeting) == "Started your Zoom meeting.")
    #expect(ax.presses == [.startMeeting])
    let replacement = FakeZoomAccessibility([zoomPreview()]); replacement.replacePreviewWindow = true
    #expect(try await replacement.service().execute(.startZoomMeeting) == "Started your Zoom meeting.")
    #expect(replacement.presses == [.startMeeting])
}

@Test @MainActor func zoomLaunchesOnlyForStartAndHandlesUnavailableApp() async throws {
    let ax = FakeZoomAccessibility(); ax.state.running = false
    await #expect(throws: AssistantFailure.self) { try await ax.service().execute(.muteZoomMicrophone) }
    #expect(ax.openCount == 0)
    #expect(try await ax.service().execute(.startZoomMeeting) == "Started your Zoom meeting.")
    #expect(ax.openCount == 1)
    let missing = FakeZoomAccessibility(); missing.state.running = false; missing.failLaunch = true
    await #expect(throws: AssistantFailure.self) { try await missing.service().execute(.startZoomMeeting) }
    #expect(missing.presses.isEmpty)
}

@Test @MainActor func zoomAlreadyActiveAndRepeatedMicRequestsAreIdempotent() async throws {
    let ax = FakeZoomAccessibility([zoomMeeting()]); let service = ax.service()
    #expect(try await service.execute(.startZoomMeeting) == "Your Zoom meeting is already active.")
    #expect(ax.presses.isEmpty)
    #expect(try await service.execute(.muteZoomMicrophone) == "Your Zoom microphone is muted.")
    #expect(try await service.execute(.muteZoomMicrophone) == "Your Zoom microphone is already muted.")
    #expect(ax.presses == [.mute])
    #expect(try await service.execute(.unmuteZoomMicrophone) == "Your Zoom microphone is on.")
    #expect(try await service.execute(.unmuteZoomMicrophone) == "Your Zoom microphone is already on.")
    #expect(ax.presses == [.mute, .unmute])
}

@Test @MainActor func zoomRefusesPreviewMicDisconnectedAudioAndMultipleMeetings() async throws {
    for windows in [[zoomHome()], [zoomPreview()], [zoomMeeting(connected: false)],
                    [zoomMeeting(id: "one"), zoomMeeting(id: "two")]] {
        let ax = FakeZoomAccessibility(windows)
        await #expect(throws: AssistantFailure.self) { try await ax.service().execute(.unmuteZoomMicrophone) }
        #expect(ax.presses.isEmpty)
    }
    let multiple = FakeZoomAccessibility([zoomPreview("one"), zoomPreview("two")])
    await #expect(throws: AssistantFailure.self) { try await multiple.service().execute(.startZoomMeeting) }
    #expect(multiple.presses.isEmpty)
}

@Test @MainActor func zoomMissingPermissionAndIncompleteInspectionNeverMutate() async throws {
    for trusted in [true, false] {
        let ax = FakeZoomAccessibility([zoomHome()])
        ax.state.trusted = trusted; ax.state.complete = false
        await #expect(throws: (any Error).self) { try await ax.service().execute(.startZoomMeeting) }
        #expect(ax.presses.isEmpty)
        #expect(ax.openCount == 0)
    }
}

@Test @MainActor func zoomSignInDisabledAndChangedControlsFailWithoutRetries() async throws {
    let signIn = FakeZoomAccessibility([.init(id: "login", controls: [.init(id: "signin", kind: .signIn)])])
    await #expect(throws: AssistantFailure.self) { try await signIn.service().execute(.startZoomMeeting) }
    #expect(signIn.presses.isEmpty)
    let disabled = FakeZoomAccessibility([zoomPreview()])
    disabled.state.windows[0].controls[0].enabled = false
    await #expect(throws: AssistantFailure.self) { try await disabled.service().execute(.startZoomMeeting) }
    #expect(disabled.presses.isEmpty)
    let changed = FakeZoomAccessibility([zoomMeeting()]); changed.failPress = true
    await #expect(throws: AssistantFailure.self) { try await changed.service().execute(.muteZoomMicrophone) }
    #expect(changed.presses.isEmpty)
}

@Test @MainActor func zoomHostRestrictionBeforeAndAfterUnmuteIsReported() async throws {
    for alreadyBlocked in [true, false] {
        let ax = FakeZoomAccessibility([zoomMeeting(muted: true)])
        ax.state.unmuteBlocked = alreadyBlocked; ax.blockAfterPress = true
        do {
            _ = try await ax.service().execute(.unmuteZoomMicrophone)
            Issue.record("Host restriction must not report success")
        } catch let error as AssistantFailure {
            #expect(error.message.contains("host"))
        }
        #expect(ax.presses == (alreadyBlocked ? [] : [.unmute]))
    }
}

@Test @MainActor func zoomTimeoutDoesNotRepeatAPotentiallySuccessfulPress() async throws {
    for action in [ActionType.startZoomMeeting, .muteZoomMicrophone] {
        let ax = FakeZoomAccessibility(action == .startZoomMeeting ? [zoomHome()] : [zoomMeeting()])
        ax.ignorePress = true
        await #expect(throws: AssistantFailure.self) { try await ax.service().execute(action) }
        #expect(ax.presses.count == 1)
    }
    let ax = FakeZoomAccessibility([zoomMeeting()]); ax.ignorePress = true; ax.state.unmuteBlocked = true
    await #expect(throws: AssistantFailure.self) { try await ax.service().execute(.muteZoomMicrophone) }
    #expect(ax.presses == [.mute]) // A host restriction is not proof that muting worked.
}

@Test @MainActor func zoomCancellationBeforeMutationAndDuringVerificationNeverRetries() async throws {
    let ax = FakeZoomAccessibility([zoomHome()])
    let task = Task { @MainActor in try await ax.service().execute(.startZoomMeeting) }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(ax.presses.isEmpty)
    let later = FakeZoomAccessibility([zoomMeeting()]); later.ignorePress = true
    let service = ZoomControlService(accessibility: later, attempts: 3, pause: { throw CancellationError() })
    await #expect(throws: CancellationError.self) { try await service.execute(.muteZoomMicrophone) }
    #expect(later.presses == [.mute])
}

@Test func zoomLabelMatchingDistinguishesSelfAudioFromParticipantControls() {
    #expect(NativeZoomAccessibility.kind(labels: ["Start new meeting"], identifier: "random", meeting: false, toolbar: false) == .newMeeting)
    #expect(NativeZoomAccessibility.kind(labels: ["Start"], identifier: "", meeting: true, toolbar: false) == .startMeeting)
    #expect(NativeZoomAccessibility.kind(labels: ["Audio, turn off, currently unmuted", "Mute"], identifier: "Audio", meeting: true, toolbar: false) == .mute)
    #expect(NativeZoomAccessibility.kind(labels: ["Audio, turn on, currently muted", "Unmute"], identifier: "Audio", meeting: true, toolbar: false) == .unmute)
    #expect(NativeZoomAccessibility.kind(labels: ["Mute"], identifier: "participant", meeting: true, toolbar: false) == nil)
    #expect(NativeZoomAccessibility.kind(labels: ["Mute"], identifier: "Audio", meeting: false, toolbar: true) == nil)
    #expect(NativeZoomAccessibility.kind(labels: ["Start new meeting options"], identifier: "", meeting: false, toolbar: false) == nil)
    #expect(NativeZoomAccessibility.kind(labels: ["Unmute all"], identifier: "Audio", meeting: true, toolbar: true) == nil)
    #expect(NativeZoomAccessibility.kind(labels: ["Join Audio"], identifier: "Audio", meeting: true, toolbar: true) == .joinAudio)
}

@MainActor private final class FakeZoomController: ZoomControlling {
    var actions: [ActionType] = []
    var failure = false
    func execute(_ action: ActionType) async throws -> String {
        actions.append(action)
        if failure { throw AssistantFailure("Zoom didn’t confirm the result.") }
        return action == .startZoomMeeting ? "Started your Zoom meeting." : "Your Zoom microphone is muted."
    }
}
@MainActor private final class ZoomTestPlanner: ActionPlanning {
    let backendLabel = "unused"
    var requests = 0
    func plan(_ request: String, context: String) async throws -> ActionPlan { requests += 1; throw GuidanceError.failed }
    func summarize(_ transcript: String) async throws -> String { throw GuidanceError.failed }
}
@MainActor private final class ZoomTestVoice: SpeechOutput {
    var text: [String] = []
    func speak(_ text: String, onFinish: @escaping () -> Void) { self.text.append(text); onFinish() }
    func stop() {}
}

@Test @MainActor func zoomCoordinatorUsesLocalCommandsAndVerifiedSpokenResults() async throws {
    let zoom = FakeZoomController(), planner = ZoomTestPlanner(), voice = ZoomTestVoice()
    let runtime = ActionRuntime(planner: planner, zoom: zoom)
    let assistant = VoiceAssistantViewModel(planner: planner, runtime: runtime, enableHoverGuide: false,
        careLink: try await makeCareLink(paired: false), voice: voice)
    assistant.begin(problem: "Start a Zoom meeting then mute me")
    try await eventually { !assistant.isPreparing }
    #expect(zoom.actions == [.startZoomMeeting, .muteZoomMicrophone])
    #expect(planner.requests == 0)
    #expect(!runtime.recorder.isRecording)
    #expect(voice.text.last?.contains("Started your Zoom meeting.") == true)
    #expect(voice.text.last?.contains("microphone is muted") == true)
    zoom.failure = true
    assistant.begin(problem: "Start meeting then unmute me")
    try await eventually { !assistant.isPreparing }
    #expect(zoom.actions == [.startZoomMeeting, .muteZoomMicrophone, .startZoomMeeting])
    #expect(voice.text.last?.contains("didn’t confirm") == true)
    #expect(!assistant.canRetry)
}

@Test func zoomRevalidationRejectsChangedTargetsAndNewAmbiguity() throws {
    let meeting = zoomMeeting()
    let mute = try #require(meeting.controls.first)
    #expect(ZoomSnapshot(windows: [meeting]).canPress(mute, in: meeting))
    #expect(!ZoomSnapshot(windows: [zoomMeeting(muted: true)]).canPress(mute, in: meeting))
    #expect(!ZoomSnapshot(windows: [zoomMeeting(id: "different")]).canPress(mute, in: meeting))
    #expect(!ZoomSnapshot(windows: [meeting, zoomMeeting(id: "other")]).canPress(mute, in: meeting))
    var duplicate = meeting
    duplicate.controls.append(.init(id: "another-audio", kind: .unmute))
    #expect(!ZoomSnapshot(windows: [duplicate]).canPress(mute, in: meeting))
    var disabled = meeting
    disabled.controls[0].enabled = false
    #expect(!ZoomSnapshot(windows: [disabled]).canPress(mute, in: meeting))
    #expect(!ZoomSnapshot(trusted: false, windows: [meeting]).canPress(mute, in: meeting))
    #expect(!ZoomSnapshot(complete: false, windows: [meeting]).canPress(mute, in: meeting))
    let home = zoomHome(), preview = zoomPreview()
    let new = try #require(home.controls.first), start = try #require(preview.controls.first)
    #expect(ZoomSnapshot(windows: [home]).canPress(new, in: home))
    #expect(!ZoomSnapshot(windows: [home, preview]).canPress(new, in: home))
    #expect(ZoomSnapshot(windows: [preview]).canPress(start, in: preview))
    #expect(!ZoomSnapshot(windows: [preview, meeting]).canPress(start, in: preview))
    let muted = zoomMeeting(muted: true)
    let unmute = try #require(muted.controls.first)
    #expect(!ZoomSnapshot(windows: [muted], unmuteBlocked: true).canPress(unmute, in: muted))
}

// These fixtures exercise the production tree scanner, not a prebuilt snapshot.
private func liveZoomMeetingFixture(muted: Bool = false) -> [String: ZoomAXNode<String>] {
    [
        "window": .init(role: "AXWindow", identifier: "zm.meeting.window.main", children: ["video", "audio", "leave"]),
        "video": .init(role: "AXGroup", children: ["name"]),
        "name": .init(role: "AXStaticText", labels: ["Test person"]),
        "audio": .init(role: "AXButton", identifier: "audio", labels: [muted ? "Unmute my audio" : "Mute my audio", "Noise removal is on. Mute my audio (⇧⌘A)"], enabled: true),
        "leave": .init(role: "AXButton", identifier: "leave", labels: ["End", "End (⌘W)"], enabled: true)
    ]
}

@Test @MainActor func zoomScannerRecognizesObservedLiveAudioAndPreservesPreviewDistinction() throws {
    for muted in [false, true] {
        let fixture = liveZoomMeetingFixture(muted: muted)
        let scan = ZoomTreeScanner<String>().scan(roots: ["window"], id: { $0 }, read: { fixture[$0]! })
        #expect(scan.snapshot.complete)
        #expect(scan.snapshot.windows.first?.active == true)
        #expect(scan.snapshot.windows.first?.controls.first?.kind == (muted ? .unmute : .mute))
        #expect(scan.handles.count == 2)
    }
    var preview = liveZoomMeetingFixture()
    preview["window"]?.children = ["audio", "start", "preview-setting"]
    preview["audio"]?.identifier = "Audio"
    preview["audio"]?.labels = ["Audio, turn off, currently unmuted", "Mute"]
    preview["start"] = .init(role: "AXButton", labels: ["Start"], enabled: true)
    preview["preview-setting"] = .init(role: "AXCheckBox", labels: ["Always show this preview when joining"])
    let scan = ZoomTreeScanner<String>().scan(roots: ["window"], id: { $0 }, read: { preview[$0]! })
    #expect(scan.snapshot.windows.first?.preview == true)
    #expect(scan.snapshot.windows.first?.active == false)
    preview["window"]?.children = ["audio", "start"]
    let unknown = ZoomTreeScanner<String>().scan(roots: ["window"], id: { $0 }, read: { preview[$0]! })
    #expect(unknown.snapshot.windows.first?.preview == false) // A generic Start is not enough.
}

@Test @MainActor func zoomScannerReadsAllWindowsAndDoesNotStopAtFirstRecognizedControl() throws {
    var fixture = liveZoomMeetingFixture()
    fixture["home"] = .init(role: "AXWindow", children: ["new"])
    fixture["new"] = .init(role: "AXButton", labels: ["Start new meeting"], enabled: true)
    fixture["promo"] = .init(role: "AXWindow", children: ["ai"])
    fixture["ai"] = .init(role: "AXButton", labels: ["Start Zoom AI"], enabled: true)
    fixture["window"]?.children.append("participants")
    fixture["participants"] = .init(role: "AXButton", identifier: "participant-row", labels: ["Mute"], enabled: true)
    let scan = ZoomTreeScanner<String>().scan(roots: ["home", "promo", "window"], id: { $0 }, read: { fixture[$0]! })
    #expect(scan.snapshot.complete)
    #expect(scan.snapshot.windows.filter(\.active).count == 1)
    let muteControls = scan.snapshot.windows.flatMap(\.controls).filter { $0.kind == .mute }
    #expect(muteControls.count == 1)
    let home = try #require(scan.snapshot.windows.first)
    let new = try #require(home.controls.first)
    #expect(!scan.snapshot.canPress(new, in: home)) // Background Home cannot start a second call.
}

@Test @MainActor func zoomScannerReportsEveryBudgetFailureAndDiscardsHandles() {
    let fixture = liveZoomMeetingFixture()
    var clock: TimeInterval = 0
    var scanner = ZoomTreeScanner<String>(now: { clock })
    scanner.timeout = 3
    // Five batch reads costing 0.25 s each succeed; the old one-second scan failed.
    let success = scanner.scan(roots: ["window"], id: { $0 }) { node in
        clock += 0.25
        return fixture[node]!
    }
    #expect(success.snapshot.complete)
    #expect(success.snapshot.windows.first?.active == true)
    clock = 0
    let timeout = scanner.scan(roots: ["window"], id: { $0 }) { node in
        clock += 1
        return fixture[node]!
    }
    #expect(timeout.snapshot.inspectionIssue == .timedOut)
    #expect(timeout.handles.isEmpty)
    scanner.maxNodes = 2; clock = 0
    let nodes = scanner.scan(roots: ["window"], id: { $0 }, read: { fixture[$0]! })
    #expect(nodes.snapshot.inspectionIssue == .nodeLimit)
    #expect(nodes.handles.isEmpty)
    scanner.maxNodes = 800; scanner.maxDepth = 1
    let depth = scanner.scan(roots: ["window"], id: { $0 }, read: { fixture[$0]! })
    #expect(depth.snapshot.inspectionIssue == .depthLimit)
    #expect(depth.handles.isEmpty)
    scanner.maxDepth = 24
    let failure = scanner.scan(roots: ["window"], id: { $0 }) { node in
        if node == "leave" { throw ZoomInspectionIssue.nodeUnavailable }
        return fixture[node]!
    }
    #expect(failure.snapshot.inspectionIssue == .nodeUnavailable)
    #expect(!failure.snapshot.complete)
    #expect(failure.handles.isEmpty)
}

@Test @MainActor func zoomScannerHandlesCyclesAndChecksTimeAfterLastRead() {
    var fixture = liveZoomMeetingFixture()
    fixture["video"]?.children.append("window")
    let cyclic = ZoomTreeScanner<String>().scan(roots: ["window"], id: { $0 }, read: { fixture[$0]! })
    #expect(cyclic.snapshot.complete)
    #expect(cyclic.nodesRead == 5)
    var time: TimeInterval = 0
    let scanner = ZoomTreeScanner<String>(timeout: 3, now: { time })
    let leaf = scanner.scan(roots: ["leaf"], id: { $0 }) { _ in
        time = 4
        return ZoomAXNode<String>(role: "AXWindow")
    }
    #expect(leaf.snapshot.inspectionIssue == .timedOut)
}

@Test @MainActor func zoomInspectionFailureExplainsCauseWithoutBlamingForeground() async throws {
    let ax = FakeZoomAccessibility([zoomHome()])
    ax.state.complete = false; ax.state.inspectionIssue = .timedOut
    do {
        _ = try await ax.service().execute(.startZoomMeeting)
        Issue.record("Incomplete scan must fail")
    } catch let failure as ZoomNotPressed {
        #expect(failure.message.contains("too long"))
        #expect(!failure.message.contains("forward"))
    }
    #expect(ax.presses.isEmpty)
}

@Test @MainActor func zoomVerificationHasAnOverallDeadline() async throws {
    let ax = FakeZoomAccessibility([zoomMeeting()]); ax.ignorePress = true
    var time: TimeInterval = 0
    let service = ZoomControlService(accessibility: ax, attempts: 32, now: { time }, pause: { time += 4 })
    await #expect(throws: AssistantFailure.self) { try await service.execute(.muteZoomMicrophone) }
    #expect(ax.presses == [.mute])
    #expect(ax.reads == 3) // Initial read plus two polls, not 32 slow scans.
}

@Test @MainActor func zoomBatchAttributeDecodingDistinguishesAbsentAttributesFromReadFailures() throws {
    var absent = AXError.attributeUnsupported
    var unavailable = AXError.cannotComplete
    let absentValue = try #require(AXValueCreate(.axError, &absent))
    let unavailableValue = try #require(AXValueCreate(.axError, &unavailable))
    let decoded = try NativeZoomAccessibility.decodeAttributes(keys: ["AXRole", "AXHelp", "AXTitle"], values: ["AXButton", absentValue, kCFNull as Any])
    #expect(decoded["AXRole"] as? String == "AXButton")
    #expect(decoded["AXHelp"] == nil)
    #expect(decoded["AXTitle"] == nil)
    #expect(throws: ZoomInspectionIssue.nodeUnavailable) {
        try NativeZoomAccessibility.decodeAttributes(keys: ["AXChildren"], values: [unavailableValue])
    }
}

@Test @MainActor func zoomPermissionFailureIsNotHandedToTheScreen() async throws {
    let ax = FakeZoomAccessibility([zoomHome()])
    ax.state.trusted = false
    await #expect(throws: AssistantFailure.self) { try await ax.service().execute(.startZoomMeeting) }
    let unreadable = FakeZoomAccessibility([zoomHome()])
    unreadable.state.complete = false
    await #expect(throws: ZoomNotPressed.self) { try await unreadable.service().execute(.startZoomMeeting) }
}

@Test func zoomEscalatesToTheScreenOnlyWhenNothingWasPressed() {
    for type in [ActionType.startZoomMeeting, .muteZoomMicrophone, .unmuteZoomMicrophone] {
        let action = ComputerAction(type: type)
        #expect(ComputerUseAgent.canEscalate(action, after: ZoomNotPressed("Unfamiliar layout.")))
        // After a press, or for sign-in/host/permission problems, the screen must not try again.
        #expect(!ComputerUseAgent.canEscalate(action, after: AssistantFailure("Zoom hasn’t confirmed the result.")))
        #expect(!ComputerUseAgent.canEscalate(action, after: CancellationError()))
    }
}

@Test func zoomRouterAcceptsCommonPhrasings() {
    for text in ["Mamo, start a meeting", "Could you start my Zoom meeting?", "start a zoom call", "Start a new meeting on Zoom"] {
        #expect(ActionRouter.route(text)?.actions.map(\.type) == [.startZoomMeeting], "\(text)")
    }
    for text in ["Please mute myself", "mute my zoom mic", "Mute me on Zoom."] {
        #expect(ActionRouter.route(text)?.actions.map(\.type) == [.muteZoomMicrophone], "\(text)")
    }
    #expect(ActionRouter.route("Unmute me")?.actions.map(\.type) == [.unmuteZoomMicrophone])
    // A call with someone is not a Zoom meeting command, and the person's notes still work.
    #expect(ActionRouter.route("Start a call with Mom")?.actions.map(\.type) != [.startZoomMeeting])
    #expect(ActionRouter.route("Take notes on my call with Dr. Patel")?.actions.map(\.type) == [.startRecording])
    #expect(ActionRouter.route("Never mute me")?.actions.isEmpty == true)
}

@Test func screenAgentHasVerifiedZoomTools() {
    let names = ComputerUseAgent.tools.map(\.name)
    #expect(names.contains("zoom_start_meeting"))
    #expect(names.contains("zoom_set_microphone"))
    #expect(ComputerUseAgent.systemPrompt.contains("zoom_set_microphone"))
}
