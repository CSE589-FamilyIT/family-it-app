import Foundation
import Testing
@testable import FamilyITCore

@MainActor private final class FeedbackVoice: SpeechOutput {
    var utterances: [String] = []
    var callbacks: [() -> Void] = []
    var autoFinish = true
    var stopped = 0
    var onSpeak: ((String) -> Void)?
    func speak(_ text: String, onFinish: @escaping () -> Void) {
        utterances.append(text)
        callbacks.append(onFinish)
        onSpeak?(text)
        if autoFinish { onFinish() }
    }
    func stop() { stopped += 1 }
    func finish() { callbacks.last?() }
}

@MainActor private final class FeedbackInput: SpeechInput {
    struct Callbacks {
        let partial: (String) -> Void
        let finish: (String) -> Void
        let error: (Error) -> Void
    }
    var sessions: [Callbacks] = []
    var transcript = ""
    var onStart: (() -> Void)?
    func start(onPartialResult: @escaping (String) -> Void,
               onAutomaticFinish: @escaping (String) -> Void,
               onError: @escaping (Error) -> Void) async {
        sessions.append(.init(partial: onPartialResult, finish: onAutomaticFinish, error: onError))
        onStart?()
    }
    func stopAndReturnTranscript() -> String {
        defer { transcript = "" }
        return transcript
    }
}

@MainActor private final class FeedbackPlanner: ActionPlanning {
    let backendLabel = "Test"
    var requests = 0
    var response = ActionPlan(reply: "What would you like to open?", actions: [])
    var gate: CheckedContinuation<ActionPlan, Never>?
    var delayed = false
    func plan(_ request: String, context: String) async throws -> ActionPlan {
        requests += 1
        if delayed { return await withCheckedContinuation { gate = $0 } }
        return response
    }
    func summarize(_ transcript: String) async throws -> String { "Captured notes" }
}

@MainActor private final class FeedbackRuntime: ActionExecuting {
    let contacts = ContactDirectory()
    let recorder = MeetingRecorder()
    let summary = ""
    var isRecording = false
    var executed: [ComputerAction] = []
    var choices: [ActionChoice] = []
    var failure: ActionType?
    var heldAction: ActionType?
    var gate: CheckedContinuation<Void, Never>?
    var onExecute: ((ComputerAction) -> Void)?
    func execute(_ action: ComputerAction) async throws -> ExecutionResult {
        if !choices.isEmpty, action.application == "John" {
            throw ActionSelectionNeeded(message: "Which John?", choices: choices)
        }
        executed.append(action)
        onExecute?(action)
        if action.type == heldAction { await withCheckedContinuation { gate = $0 } }
        if action.type == failure { throw AssistantFailure("Submission uncertain. Check Messages before trying again.") }
        switch action.type {
        case .draftMessage:
            return .review(.init(type: .sendMessage, application: action.application, text: action.text),
                           "Your draft for John is ready. Say ‘send it’ or ‘cancel.’")
        case .openApplication: return .completed("Opened \(action.application!).")
        case .sendMessage: return .completed("Submitted your message to John in Messages.")
        case .startRecording: isRecording = true; return .completed("Taking meeting notes.")
        case .stopRecording: isRecording = false; return .completed("Saved your visit summary in Notes.")
        default: return .completed("Requested action completed.")
        }
    }
}

@MainActor private struct FeedbackHarness {
    let voice = FeedbackVoice()
    let input = FeedbackInput()
    let runtime = FeedbackRuntime()
    let planner = FeedbackPlanner()
    let assistant: VoiceAssistantViewModel
    init(speaks: Bool = true) async throws {
        assistant = VoiceAssistantViewModel(planner: planner, runtime: runtime, speaksResponses: speaks,
            enableHoverGuide: false, careLink: try await makeCareLink(paired: false), voice: voice, recognition: input)
    }
    func reply(_ text: String) { assistant.typedReply = text; assistant.submitReply() }
    func listen() async throws {
        let count = input.sessions.count
        assistant.startListening()
        try await eventually { input.sessions.count == count + 1 }
    }
}

@Test @MainActor func progressKeepsExecutionLockedUntilOutcome() async throws {
    let h = try await FeedbackHarness()
    h.voice.autoFinish = false
    h.assistant.begin(problem: "Open Safari")
    try await eventually { h.voice.utterances.count == 1 }
    #expect(h.runtime.executed.isEmpty)
    #expect(h.assistant.isPreparing)
    #expect(!h.assistant.canListen)
    h.assistant.startListening()
    h.assistant.begin(problem: "Open Notes")
    h.assistant.confirmAction()
    #expect(!h.assistant.isListening)
    h.voice.finish()
    try await eventually { h.runtime.executed.count == 1 }
    #expect(h.runtime.executed.first?.application == "Safari")
    #expect(!h.assistant.isPreparing)
    #expect(h.voice.utterances.last == "Opened Safari.\n\nWhat else can I help with?")
    #expect(h.assistant.currentTurn?.text == h.voice.utterances.last)
}

@Test @MainActor func draftVoiceConfirmationDoesNotRepeatBodyOrSendTwice() async throws {
    let h = try await FeedbackHarness()
    h.assistant.begin(problem: "Draft a message to John saying private body")
    try await eventually { h.assistant.hasPendingAction }
    #expect(h.voice.utterances.allSatisfy { !$0.contains("private body") })
    #expect(h.assistant.canListen)
    try await h.listen()
    let session = try #require(h.input.sessions.last)
    session.partial("send it")
    #expect(h.runtime.executed.map(\.type) == [.draftMessage])
    session.finish("send it")
    session.finish("send it")
    h.assistant.confirmAction()
    try await eventually { !h.assistant.isPreparing }
    #expect(h.runtime.executed.map(\.type) == [.draftMessage, .sendMessage])
    #expect(h.planner.requests == 0)
}

@Test @MainActor func ambiguousConfirmationAndEmptyInputNeverSend() async throws {
    let h = try await FeedbackHarness()
    h.assistant.begin(problem: "Draft a message to John saying hello")
    try await eventually { h.assistant.hasPendingAction }
    for reply in ["yes maybe", "send it tomorrow", "yes", "Open Safari", "", "help", "repeat"] { h.reply(reply) }
    #expect(h.assistant.hasPendingAction)
    #expect(h.runtime.executed.map(\.type) == [.draftMessage])
    #expect(h.planner.requests == 0)
    h.reply("cancel")
    #expect(!h.assistant.hasPendingAction)
    #expect(h.assistant.currentTurn?.text.contains("Nothing was changed") == false)
    #expect(h.runtime.executed.count == 1)
}

@Test @MainActor func numberedAndNamedChoicesResumeWithoutRepeatingEarlierActions() async throws {
    for answer in ["option two", "John Smith"] {
        let h = try await FeedbackHarness()
        h.planner.response = .init(reply: "", actions: [
            .init(type: .openApplication, application: "Safari"),
            .init(type: .sendMessage, application: "John", text: "Hello")
        ])
        h.runtime.choices = [
            .init(title: "John Jones", action: .init(type: .sendMessage, application: "+12065550101", text: "Hello")),
            .init(title: "John Smith", action: .init(type: .sendMessage, application: "+12065550102", text: "Hello"))
        ]
        h.assistant.begin(problem: "Please send hello to John after bringing up my browser")
        try await eventually { !h.assistant.actionChoices.isEmpty }
        #expect(h.voice.utterances.last?.contains("Opened Safari.") == true)
        #expect(h.voice.utterances.last?.contains("2. John Smith.") == true)
        h.reply("John")
        #expect(h.runtime.executed.count == 1)
        h.reply(answer)
        try await eventually { !h.assistant.isPreparing }
        #expect(h.runtime.executed.map(\.type) == [.openApplication, .sendMessage])
        #expect(h.runtime.executed.last?.application == "+12065550102")
        #expect(h.assistant.currentTurn?.text.contains("Opened Safari.") == true)
        #expect(h.planner.requests == 1)
    }
}

@Test @MainActor func partialFailureIsSpokenAndNeverRetried() async throws {
    let h = try await FeedbackHarness()
    h.runtime.failure = .sendMessage
    h.planner.response = .init(reply: "", actions: [
        .init(type: .openApplication, application: "Safari"),
        .init(type: .sendMessage, application: "John", text: "Hello"),
        .init(type: .openApplication, application: "Notes")
    ])
    h.assistant.begin(problem: "Send John hello with the apps I need")
    try await eventually { !h.assistant.isPreparing }
    let text = try #require(h.voice.utterances.last)
    #expect(text.contains("Opened Safari."))
    #expect(text.contains("Submission uncertain"))
    #expect(!text.contains("Submitted your message"))
    #expect(h.runtime.executed.count == 2)
    #expect(!h.assistant.canRetry)
    h.assistant.retry()
    #expect(h.runtime.executed.count == 2)
    if case .error = h.assistant.activity {} else { Issue.record("Failure state was lost during speech") }
    h.reply("repeat")
    if case .error = h.assistant.activity {} else { Issue.record("Repeating lost the error state") }
}

@Test @MainActor func cancellationDuringAnnouncementPreventsExecutionAndStaleSpeech() async throws {
    let h = try await FeedbackHarness()
    h.voice.autoFinish = false
    h.assistant.begin(problem: "Open Safari")
    try await eventually { !h.voice.callbacks.isEmpty }
    let staleFinish = try #require(h.voice.callbacks.first)
    h.assistant.cancel()
    h.assistant.begin(problem: "Open Notes")
    try await eventually { h.voice.utterances.last?.contains("open Notes") == true }
    staleFinish()
    #expect(h.assistant.isPreparing)
    h.voice.finish()
    try await eventually { !h.assistant.isPreparing }
    #expect(h.runtime.executed.map(\.application) == ["Notes"])
}

@Test @MainActor func cancellationOfInFlightActionBlocksOverlappingMutation() async throws {
    let h = try await FeedbackHarness()
    h.runtime.heldAction = .sendMessage
    h.assistant.begin(problem: "Text John that hello")
    try await eventually { h.runtime.gate != nil }
    h.assistant.cancel()
    #expect(h.assistant.currentTurn?.text.contains("already in progress") == true)
    #expect(h.assistant.isPreparing)
    h.assistant.begin(problem: "Text John that hello again")
    #expect(h.runtime.executed.count == 1)
    h.runtime.gate?.resume(); h.runtime.gate = nil
    try await eventually { !h.assistant.isPreparing }
    #expect(h.runtime.executed.count == 1)
    #expect(h.assistant.currentTurn?.text.contains("already in progress") == true)
}

@Test @MainActor func lateRecognitionCannotAnswerANewerPrompt() async throws {
    let h = try await FeedbackHarness()
    try await h.listen()
    let stale = try #require(h.input.sessions.last)
    h.assistant.cancelListening()
    h.assistant.begin(problem: "Draft a message to John saying hello")
    try await eventually { h.assistant.hasPendingAction }
    try await h.listen()
    stale.finish("send it")
    stale.partial("wrong words")
    stale.error(AssistantFailure("Old recognition failed"))
    #expect(h.assistant.isListening)
    #expect(h.assistant.hasPendingAction)
    #expect(h.assistant.heardText.isEmpty)
    h.input.sessions.last?.finish("cancel")
    #expect(!h.assistant.hasPendingAction)
    #expect(h.runtime.executed.count == 1)
}

@Test @MainActor func startingListeningStopsSpeechAndIgnoresItsCompletion() async throws {
    let h = try await FeedbackHarness()
    h.voice.autoFinish = false
    h.assistant.say("What would you like to do?")
    let callback = try #require(h.voice.callbacks.last)
    let stops = h.voice.stopped
    try await h.listen()
    #expect(h.voice.stopped > stops)
    callback()
    #expect(h.assistant.isListening)
    h.assistant.cancelListening()
}

@Test @MainActor func voiceDisabledStillExecutesAndShowsOutcome() async throws {
    let h = try await FeedbackHarness(speaks: false)
    h.assistant.begin(problem: "Open Safari")
    try await eventually { !h.assistant.isPreparing }
    #expect(h.runtime.executed.count == 1)
    #expect(h.voice.utterances.isEmpty)
    #expect(h.assistant.currentTurn?.text == "Opened Safari.\n\nWhat else can I help with?")
}

@Test @MainActor func recordingAnnouncementFinishesBeforeCaptureAndSpeechResumesAfterStop() async throws {
    let h = try await FeedbackHarness()
    h.voice.autoFinish = false
    h.assistant.begin(problem: "Start taking meeting notes")
    try await eventually { !h.voice.utterances.isEmpty }
    #expect(h.runtime.executed.isEmpty)
    #expect(h.voice.utterances.last?.contains("start taking meeting notes") == true)
    h.voice.finish()
    try await eventually { h.runtime.isRecording && !h.assistant.isPreparing }
    #expect(h.voice.utterances.count == 1)
    h.assistant.begin(problem: "Stop recording")
    try await eventually { !h.runtime.isRecording && !h.assistant.isPreparing }
    #expect(h.voice.utterances.count == 2)
    #expect(h.voice.utterances.last?.contains("Saved your visit summary") == true)
}

@Test @MainActor func recognitionPermissionFailureIsSpokenWithoutLosingPendingDraft() async throws {
    let h = try await FeedbackHarness()
    h.assistant.begin(problem: "Draft a message to John saying hello")
    try await eventually { h.assistant.hasPendingAction }
    try await h.listen()
    h.input.sessions.last?.error(SpeechRecognitionServiceError.microphoneDenied)
    #expect(h.assistant.hasPendingAction)
    #expect(h.voice.utterances.last?.contains("Microphone access is off") == true)
    h.reply("continue")
    try await eventually { !h.assistant.isPreparing }
    #expect(h.runtime.executed.map(\.type) == [.draftMessage, .sendMessage])
}

@Test @MainActor func delayedPlanningAnnouncementFiresOnceAndDoesNotUnlockExecution() async throws {
    let h = try await FeedbackHarness()
    h.planner.delayed = true
    h.assistant.begin(problem: "Help me with something unfamiliar")
    try await eventually { h.planner.gate != nil }
    try await eventually { h.voice.utterances == ["I’m working on that."] }
    #expect(h.assistant.isPreparing)
    h.planner.gate?.resume(returning: h.planner.response); h.planner.gate = nil
    try await eventually { !h.assistant.isPreparing }
    #expect(h.voice.utterances == ["I’m working on that.", "What would you like to open?"])
}

@Test @MainActor func cancelledPlanningNeverSpeaksLateResultsOrDelayedAnnouncement() async throws {
    let h = try await FeedbackHarness()
    h.planner.delayed = true
    h.assistant.begin(problem: "An unfamiliar task")
    try await eventually { h.planner.gate != nil }
    h.assistant.cancel()
    h.planner.gate?.resume(returning: .init(reply: "Obsolete response", actions: [])); h.planner.gate = nil
    try await Task.sleep(for: .milliseconds(1100))
    #expect(h.voice.utterances.allSatisfy { !$0.contains("Obsolete") && $0 != "I’m working on that." })
}

@Test func contextualRepliesRequireExactUniqueChoiceAndUseSafeLabels() {
    #expect(ContextualReply.choice("don't choose two", labels: ["John", "Jane"]) == nil)
    #expect(ContextualReply.choice("John", labels: ["John", "John"]) == nil)
    #expect(ContextualReply.choice("Option 2!", labels: ["John", "Jane"]) == 1)
    let choice = ActionChoice(title: "https://zoom.us/j/123?pwd=secret", action: .init(type: .openURL, text: "https://zoom.us/j/123"))
    #expect(choice.spokenLabel == "Meeting on zoom.us")
    #expect(ActionFeedback.recipient("+12065550101") == "your contact")
    #expect(ActionFeedback.recipient("john@example.com") == "your contact")
}

@Test @MainActor func caregiverReplyWaitsForSpeechAndPreservesPendingQuestion() async throws {
    let h = try await FeedbackHarness()
    h.voice.autoFinish = false
    h.assistant.begin(problem: "Draft a message to John saying hello")
    try await eventually { !h.voice.utterances.isEmpty }
    h.voice.finish()
    try await eventually { h.assistant.hasPendingAction }
    let prompt = h.assistant.currentTurn?.text
    let count = h.voice.utterances.count
    h.assistant.careLink.onCaregiverReply?(.init(id: "test", author: "caregiver", authorName: "Sam", body: "I am here", at: Date()))
    #expect(h.voice.utterances.count == count)
    h.voice.finish()
    #expect(h.voice.utterances.last == "Message from Sam: I am here")
    #expect(h.assistant.currentTurn?.text == prompt)
    #expect(h.assistant.hasPendingAction)
    h.voice.finish()
    h.reply("cancel")
}

@Test @MainActor func caregiverReplyWaitsForListeningAndMeetingCapture() async throws {
    let h = try await FeedbackHarness()
    try await h.listen()
    h.assistant.careLink.onCaregiverReply?(.init(id: "one", author: "caregiver", authorName: "Sam", body: "Call me", at: Date()))
    #expect(h.voice.utterances.isEmpty)
    h.assistant.cancelListening()
    #expect(h.voice.utterances.last == "Message from Sam: Call me")
    h.runtime.isRecording = true
    let count = h.voice.utterances.count
    h.assistant.careLink.onCaregiverReply?(.init(id: "two", author: "caregiver", authorName: "Sam", body: "I can help", at: Date()))
    #expect(h.voice.utterances.count == count)
    h.assistant.begin(problem: "Stop recording")
    try await eventually { !h.assistant.isPreparing }
    #expect(h.voice.utterances.suffix(2).first?.contains("Saved your visit summary") == true)
    #expect(h.voice.utterances.last == "Message from Sam: I can help")
}

@Test @MainActor func buttonConfirmationStopsAnActiveMicrophoneBeforeExecution() async throws {
    let h = try await FeedbackHarness()
    h.assistant.begin(problem: "Draft a message to John saying hello")
    try await eventually { h.assistant.hasPendingAction }
    try await h.listen()
    let stale = try #require(h.input.sessions.last)
    h.assistant.confirmAction()
    try await eventually { !h.assistant.isPreparing }
    #expect(!h.assistant.isListening)
    stale.finish("send it")
    #expect(h.runtime.executed.map(\.type) == [.draftMessage, .sendMessage])
}

@Test @MainActor func ordinaryExplicitSendDoesNotRequireAnotherConfirmation() async throws {
    let h = try await FeedbackHarness()
    h.assistant.begin(problem: "Text John that hello")
    try await eventually { !h.assistant.isPreparing }
    #expect(h.runtime.executed.map(\.type) == [.sendMessage])
    #expect(!h.assistant.hasPendingAction)
    #expect(h.voice.utterances.last?.contains("Submitted your message") == true)
    #expect(h.voice.utterances.allSatisfy { !$0.contains("Say ‘send it’") })
}

@Test @MainActor func compoundPlanAnnouncesRecordingBeforeItStarts() async throws {
    let h = try await FeedbackHarness()
    h.planner.response = .init(reply: "", actions: [
        .init(type: .openApplication, application: "Safari"),
        .init(type: .startRecording)
    ])
    var announcementBeforeCapture = false
    h.runtime.onExecute = { action in
        if action.type == .startRecording {
            announcementBeforeCapture = h.voice.utterances.last == "I’ll start taking meeting notes. Say ‘stop recording’ when you’re finished."
        }
    }
    h.assistant.begin(problem: "Bring up my browser and capture the call")
    try await eventually { !h.assistant.isPreparing }
    #expect(announcementBeforeCapture)
    #expect(h.runtime.isRecording)
}

@Test @MainActor func familyHelpRemainsAvailableDuringDraftConfirmation() async throws {
    let h = try await FeedbackHarness()
    h.assistant.begin(problem: "Draft a message to John saying hello")
    try await eventually { h.assistant.hasPendingAction }
    h.reply("get my son")
    #expect(!h.assistant.hasPendingAction)
    #expect(h.assistant.currentTurn?.text.contains("isn’t connected to your family") == true)
    #expect(h.runtime.executed.map(\.type) == [.draftMessage])
    #expect(h.planner.requests == 0)
}
