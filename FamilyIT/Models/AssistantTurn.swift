import Foundation

/// Local conversation commands never go through a planner or authorize a new action.
nonisolated enum ContextualReply {
    static func normalized(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func choice(_ text: String, labels: [String]) -> Int? {
        let value = normalized(text)
        let numbers = ["one", "two", "three", "four", "five", "six", "seven", "eight"]
        for index in labels.indices {
            let number = String(index + 1)
            let word = index < numbers.count ? numbers[index] : number
            if [number, word, "option \(number)", "option \(word)"].contains(value) { return index }
        }
        let matches = labels.indices.filter { normalized(labels[$0]) == value }
        return matches.count == 1 ? matches.first : nil
    }
}

nonisolated enum ActionFeedback {
    static func recipient(_ value: String?) -> String {
        guard let value, !value.contains("@"), value.rangeOfCharacter(from: .letters) != nil else { return "your contact" }
        return value
    }

    static func introduction(_ actions: [ComputerAction]) -> String {
        let phrases = actions.map { action -> String in
            switch action.type {
            case .openApplication: "open \(action.application ?? "the app")"
            case .focusApplication: "bring \(action.application ?? "the app") forward"
            case .openSettings: "open \(action.element ?? "your") settings"
            case .openURL: "open the link"
            case .searchWeb: "search the web for \(action.text ?? "that")\(action.application.map { " in \($0)" } ?? "")"
            case .sendMessage: "send your message to \(recipient(action.application))"
            case .draftMessage: "prepare your draft for \(recipient(action.application))"
            case .createNote: "create your note"
            case .checkWiFi: "check your Wi-Fi connection"
            case .findMeeting: "look for the meeting link in Safari"
            case .startRecording: "start taking meeting notes"
            case .stopRecording: "stop recording and save your meeting notes"
            case .shareSummary: "share your meeting notes with \(recipient(action.application))"
            case .inspect: "check the selected control"
            case .click: "press \(action.element ?? "the control")"
            case .typeText: "enter your search"
            case .useComputer: "do that on your screen"
            case .startZoomMeeting: "start your Zoom meeting"
            case .muteZoomMicrophone: "mute your Zoom microphone"
            case .unmuteZoomMicrophone: "unmute your Zoom microphone"
            case .none: "check your request"
            }
        }
        // Keep a long plan understandable without narrating every click.
        let introduction = "I’ll " + (phrases.count <= 2 ? phrases.joined(separator: " and ") : "\(phrases[0]), then finish the remaining \(phrases.count - 1) steps") + "."
        return introduction + (actions.contains { $0.type == .startRecording } ? " Say ‘stop recording’ when you’re finished." : "")
    }

    /// Just what happened. No "What else can I help with?" after every task: the panel is already ready for more.
    static func completion(_ results: [String]) -> String {
        results.joined(separator: "\n\n")
    }
}

nonisolated enum TurnKind: String, Codable, Equatable, Sendable {
    case question
    case instruction
    case reassurance
    case completion

    var isInstruction: Bool {
        self == .instruction
    }
}

struct AssistantTurn: Identifiable, Equatable, Sendable {
    let id = UUID()
    let text: String
    let kind: TurnKind
    var action: ComputerAction? = nil
}

enum AssistantActivity: Equatable {
    case idle
    case listening
    case speaking
    case preparing
    case error(String)

    var label: String? {
        switch self {
        case .idle:
            nil
        case .listening:
            "Listening…"
        case .speaking:
            "Speaking…"
        case .preparing:
            "Preparing a response…"
        case let .error(message):
            message
        }
    }

    var symbolName: String {
        switch self {
        case .idle: "circle"
        case .listening: "waveform"
        case .speaking: "speaker.wave.2.fill"
        case .preparing: "ellipsis"
        case .error: "exclamationmark.triangle.fill"
        }
    }
}

enum AppScreen {
    case home
    case assistant
    case telehealthDemo
}

