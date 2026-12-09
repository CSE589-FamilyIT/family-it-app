import Foundation

/// The states of Mamo's fixed panel (Interaction Spec, Direction 1 · Fixed panel).
/// Pure and derived from the view model, so every rule here is testable without the UI.
enum PanelPhase: Equatable, Sendable {
    case splash, welcome, ready
    case listening(answering: Bool)
    case working, result, didntCatch, asking, waiting, stopped

    /// First-launch screens, owned by the panel rather than the assistant.
    enum Intro: Equatable, Sendable { case splash, welcome }

    /// How the last turn ended. The view model keeps it until the next turn starts.
    enum Outcome: Equatable, Sendable { case completed, didntCatch, stopped }

    /// The one big button. Same size and centre in every state.
    enum BigButton: Equatable, Sendable { case none, mic, micHalo, bars, stop }

    /// What esc does in this state.
    enum EscAction: Equatable, Sendable { case stopTask, cancelListening, hide }

    static func derive(intro: Intro?, activity: AssistantActivity, isBusy: Bool, hasChoices: Bool,
                       isWaitingForUser: Bool, outcome: Outcome?) -> PanelPhase {
        if activity == .listening { return .listening(answering: hasChoices) }
        if let intro { return intro == .splash ? .splash : .welcome }
        if isBusy { return .working }
        if hasChoices { return .asking }
        if isWaitingForUser { return .waiting }
        switch outcome {
        case .completed: return .result
        case .didntCatch: return .didntCatch
        case .stopped: return .stopped
        case nil: return .ready
        }
    }

    var bigButton: BigButton {
        switch self {
        case .splash: .none
        case .welcome: .micHalo
        case .listening: .bars
        case .working, .waiting: .stop
        case .ready, .result, .didntCatch, .asking, .stopped: .mic
        }
    }

    /// The one line under the button. "fn" is drawn as a keycap.
    var label: String? {
        switch self {
        case .splash, .welcome: nil
        case .ready, .result, .didntCatch, .stopped: "Tap or hold fn to talk"
        case .listening(let answering): answering ? "Listening for your answer…" : "Listening… let go of fn to send"
        case .working: "Working… tap to stop"
        case .asking: "Say your answer, or pick one"
        case .waiting: "Waiting for you… tap to stop"
        }
    }

    /// Spoken name of the big button for VoiceOver.
    var buttonAccessibilityLabel: String {
        switch bigButton {
        case .bars: "Finish talking"
        case .stop: "Stop"
        case .mic, .micHalo, .none: "Talk to Mamo"
        }
    }

    /// While Mamo works (or is waiting on a step only the person can do), fn does nothing.
    var acceptsFn: Bool {
        switch self {
        case .splash, .working, .waiting: false
        default: true
        }
    }

    var escAction: EscAction {
        switch self {
        case .working, .waiting: .stopTask
        case .listening: .cancelListening
        default: .hide
        }
    }

    /// Clicking the menu bar icon hides the panel only when it is open and idle.
    var iconClickHides: Bool {
        switch self {
        case .welcome, .ready, .result, .stopped, .didntCatch: true
        default: false
        }
    }

    /// Reopening clears the last conversation, unless Mamo is still in the middle of something.
    var clearsOnReopen: Bool {
        switch self {
        case .working, .waiting, .asking, .listening: false
        default: true
        }
    }
}

/// Mamo's fixed lines. Display text and spoken text are the same sentence, except "fn" is spelled for speech.
enum PanelCopy {
    static let ready = "Tell me what you need."
    static let readyOffline = "Your Mac is offline. I can still open apps and settings, take notes, and help you get back online. Just say “Help me get online”."
    static let welcome = "Try it: hold fn and tell me what you need, then let go. Or tap the button."
    static let didntCatch = "Sorry, I didn't catch that. Could you say it again?"

    static func spoken(_ line: String) -> String {
        line.replacingOccurrences(of: "hold fn", with: "hold F N").replacingOccurrences(of: "press fn", with: "press F N")
            .replacingOccurrences(of: "of fn", with: "of F N")
    }

    static func splashTitle(person: String) -> String {
        person.isEmpty ? "Hi! I'm Mamo." : "Hi \(person)! I'm Mamo."
    }

    static func splashCard(family: String?) -> String {
        "\(family ?? "Your family") sent me to help you with your computer."
    }

    static func splashSpoken(person: String, family: String?) -> String {
        splashTitle(person: person) + " " + (family.map { "\($0) sent me to help you." } ?? "Your family sent me to help you.")
    }

    static func stopped(completed: [String], actionWasInFlight: Bool) -> String {
        var parts = ["Stopped."]
        parts += completed
        if actionWasInFlight { parts.append("An action was already in progress. Check its result before trying again.") }
        return parts.joined(separator: " ")
    }
}
