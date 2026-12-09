import Foundation
import Testing
@testable import FamilyITCore

// MARK: - Fixed panel states (Interaction Spec, Direction 1)

@MainActor private func phase(intro: PanelPhase.Intro? = nil, activity: AssistantActivity = .idle, busy: Bool = false,
                              choices: Bool = false, waiting: Bool = false,
                              outcome: PanelPhase.Outcome? = nil) -> PanelPhase {
    PanelPhase.derive(intro: intro, activity: activity, isBusy: busy, hasChoices: choices,
                      isWaitingForUser: waiting, outcome: outcome)
}

@Test @MainActor func panelDerivesEachStateFromTheAssistant() {
    #expect(phase() == .ready)
    #expect(phase(intro: .splash) == .splash)
    #expect(phase(intro: .welcome) == .welcome)
    #expect(phase(activity: .listening) == .listening(answering: false))
    #expect(phase(activity: .listening, choices: true) == .listening(answering: true))
    #expect(phase(activity: .preparing, busy: true) == .working)
    #expect(phase(choices: true) == .asking)
    #expect(phase(waiting: true) == .waiting)
    #expect(phase(outcome: .completed) == .result)
    #expect(phase(outcome: .didntCatch) == .didntCatch)
    #expect(phase(outcome: .stopped) == .stopped)
    // Speaking a result keeps the result state; an error with no outcome falls back to Ready.
    #expect(phase(activity: .speaking, outcome: .completed) == .result)
    #expect(phase(activity: .error("x")) == .ready)
}

@Test @MainActor func listeningAndWorkWinOverTheIntroAndOldOutcomes() {
    #expect(phase(intro: .welcome, activity: .listening) == .listening(answering: false))
    #expect(phase(busy: true, outcome: .completed) == .working)
    #expect(phase(busy: true, choices: true) == .working)
}

@Test @MainActor func bigButtonKeepsOneJobPerState() {
    #expect(PanelPhase.splash.bigButton == .none)
    #expect(PanelPhase.welcome.bigButton == .micHalo)
    #expect(PanelPhase.listening(answering: false).bigButton == .bars)
    #expect(PanelPhase.working.bigButton == .stop)
    #expect(PanelPhase.waiting.bigButton == .stop)
    for state in [PanelPhase.ready, .result, .didntCatch, .asking, .stopped] {
        #expect(state.bigButton == .mic)
    }
    #expect(PanelPhase.listening(answering: false).buttonAccessibilityLabel == "Finish talking")
    #expect(PanelPhase.working.buttonAccessibilityLabel == "Stop")
    #expect(PanelPhase.ready.buttonAccessibilityLabel == "Talk to Mamo")
}

@Test @MainActor func labelUnderTheButtonMatchesTheSpec() {
    #expect(PanelPhase.ready.label == "Tap or hold fn to talk")
    #expect(PanelPhase.result.label == "Tap or hold fn to talk")
    #expect(PanelPhase.listening(answering: false).label == "Listening… let go of fn to send")
    #expect(PanelPhase.listening(answering: true).label == "Listening for your answer…")
    #expect(PanelPhase.working.label == "Working… tap to stop")
    #expect(PanelPhase.asking.label == "Say your answer, or pick one")
    #expect(PanelPhase.waiting.label == "Waiting for you… tap to stop")
    #expect(PanelPhase.welcome.label == nil)
}

@Test @MainActor func keysAndIconFollowTheControlsTable() {
    // fn does nothing while Mamo works.
    #expect(!PanelPhase.working.acceptsFn)
    #expect(!PanelPhase.waiting.acceptsFn)
    #expect(PanelPhase.result.acceptsFn)
    // esc: Working/Waiting → Stopped; Listening → cancel; otherwise hide.
    #expect(PanelPhase.working.escAction == .stopTask)
    #expect(PanelPhase.waiting.escAction == .stopTask)
    #expect(PanelPhase.listening(answering: false).escAction == .cancelListening)
    #expect(PanelPhase.ready.escAction == .hide)
    // The icon hides the panel only when it is open and idle.
    #expect(PanelPhase.ready.iconClickHides && PanelPhase.result.iconClickHides && PanelPhase.stopped.iconClickHides)
    #expect(!PanelPhase.working.iconClickHides && !PanelPhase.asking.iconClickHides)
    // Reopening clears the conversation, unless Mamo is mid-task.
    #expect(PanelPhase.result.clearsOnReopen)
    #expect(!PanelPhase.working.clearsOnReopen && !PanelPhase.asking.clearsOnReopen)
}

@Test @MainActor func copySpellsFnForSpeechAndNamesTheFamily() {
    #expect(PanelCopy.spoken(PanelCopy.welcome) == "Try it: hold F N and tell me what you need, then let go. Or tap the button.")
    #expect(PanelCopy.splashTitle(person: "Meggie") == "Hi Meggie! I'm Mamo.")
    #expect(PanelCopy.splashSpoken(person: "Meggie", family: "Danny") == "Hi Meggie! I'm Mamo. Danny sent me to help you.")
    #expect(PanelCopy.splashCard(family: nil) == "Your family sent me to help you with your computer.")
    #expect(PanelCopy.stopped(completed: [], actionWasInFlight: false) == "Stopped.")
}
