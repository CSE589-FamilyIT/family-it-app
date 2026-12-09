import Testing
import Foundation
@testable import FamilyITCore

// MARK: - Recognizing "help me get online"

@Test func internetHelpRequestsAreRecognized() {
    for text in ["Help me get online", "My internet isn’t working", "I'm offline", "I lost my connection",
                 "Check my internet", "The internet is down", "Can you connect me to the internet", "Is the internet working"] {
        #expect(InternetIntent.isRequest(text), "\(text)")
    }
    for text in ["What can you do without internet?", "Open Safari", "Connect to Wi-Fi", "Look up the weather online"] {
        #expect(!InternetIntent.isRequest(text), "\(text)")
    }
}

@Test @MainActor func internetHelpPicksTheStepThatFits() {
    #expect(InternetHelp.situation(wifi: .init(state: .disabled), internetWorks: false) == .wifiOff)
    #expect(InternetHelp.situation(wifi: .init(state: .disconnected), internetWorks: false) == .wifiDisconnected)
    #expect(InternetHelp.situation(wifi: .init(state: .connected, networkName: "Home"), internetWorks: false) == .noInternet(network: "Home"))
    #expect(InternetHelp.situation(wifi: .init(state: .connected, networkName: "Home"), internetWorks: true) == .online(network: "Home"))
    // macOS may hide the network name; the internet check decides.
    #expect(InternetHelp.situation(wifi: .init(state: .unavailable), internetWorks: true) == .online(network: nil))
    #expect(InternetHelp.situation(wifi: .init(state: .disconnected), internetWorks: true) == .online(network: nil)) // e.g. Ethernet
    let router = InternetHelp.turn(for: .noInternet(network: "Home")).text
    #expect(router.contains("“Home”") && router.contains("Unplug") && router.contains("Check my internet"))
}

// MARK: - Offline answers

@Test func offlineHelpIsNeverADeadEnd() {
    let web = OfflineHelp.plan(for: "Email my son", online: false)
    #expect(web.actions.isEmpty && web.reply.contains("isn’t connected to the internet") && web.reply.contains("Help me get online"))
    let other = OfflineHelp.plan(for: "Make the text bigger", online: false)
    #expect(other.reply.contains(OfflineHelp.whatStillWorks))
    #expect(OfflineHelp.plan(for: "Anything", online: true).reply.contains("couldn’t reach my full assistant"))
}

@Test func assistantFailuresThatCanBeAnsweredOnThisMac() {
    #expect(ActionPlanner.canAnswerOffline(URLError(.notConnectedToInternet)))
    #expect(ActionPlanner.canAnswerOffline(CareLinkError(status: 503, message: "")))
    #expect(ActionPlanner.canAnswerOffline(GuidanceError.unavailable))
    #expect(ActionPlanner.canAnswerOffline(GuidanceError.timeout))
    #expect(!ActionPlanner.canAnswerOffline(GuidanceError.unsafeAction))
    #expect(!ActionPlanner.canAnswerOffline(CareLinkError(status: 401, message: "")))
}

// MARK: - Apple on-device model output

@Test func onDeviceOutputKeepsOnlyEachActionsOwnFields() throws {
    let plan = try OnDeviceAssistant.decode(#"""
        {"reply": "Opening those.", "actions": [
          {"type": "open_system_settings", "application": "System Settings", "element": "sound"},
          {"type": "open_application", "application": "Mail", "text": "extra"},
          {"type": "check_wifi", "text": "Please wait"},
          {"type": "none"}]}
        """#, request: "Open sound settings and Mail and check my wifi", online: true)
    #expect(plan.actions == [ComputerAction(type: .openSettings, element: "Sound"),
                             ComputerAction(type: .openApplication, application: "Mail"),
                             ComputerAction(type: .checkWiFi)])
    #expect(plan.reply == "Opening those.")
}

@Test func onDeviceModelCannotInventMessageOrNoteText() throws {
    let invented = try OnDeviceAssistant.decode(#"""
        {"reply": "I'm home now, sweetheart.", "actions": [{"type": "send_message", "application": "daughter", "text": "I'm home now, sweetheart."}]}
        """#, request: "Text my daughter that I'm home", online: true)
    #expect(invented.actions.isEmpty)
    #expect(!invented.reply.contains("sweetheart")) // the reply described the dropped action
    let placeholder = try OnDeviceAssistant.decode(#"{"reply": "", "actions": [{"type": "create_note", "element": "Title", "text": "Body"}]}"#,
                                                   request: "Start taking notes for my doctor visit", online: true)
    #expect(placeholder.actions.isEmpty)
    let real = try OnDeviceAssistant.decode(#"{"reply": "", "actions": [{"type": "create_note", "element": "Groceries", "text": "milk, eggs and bread"}]}"#,
                                            request: "Make a note called Groceries saying milk, eggs and bread", online: true)
    #expect(real.actions == [ComputerAction(type: .createNote, element: "Groceries", text: "milk, eggs and bread")])
}

@Test func offlineSendsBecomeDrafts() throws {
    let plan = try OnDeviceAssistant.decode(#"{"reply": "", "actions": [{"type": "send_message", "application": "Sam", "text": "I'm home"}]}"#,
                                            request: "Text Sam I'm home", online: false)
    #expect(plan.actions.map(\.type) == [.draftMessage])
}

@Test func questionsAreNotRequestsToAct() {
    for text in ["What can you do without internet?", "How do I make the text bigger?", "Is my Wi-Fi on?"] {
        #expect(OnDeviceAssistant.isQuestion(text), "\(text)")
    }
    for text in ["Open Notes", "Can you open Notes", "Please check my Wi-Fi"] {
        #expect(!OnDeviceAssistant.isQuestion(text), "\(text)")
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["FAMILY_IT_LIVE_PLANNER"] == "1"))
@MainActor func offlinePlannerUsesTheOnDeviceModel() async throws {
    let planner = ActionPlanner()
    planner.isOnline = { false }
    let plan = try await planner.plan("Open the sound settings, it's too quiet", context: "")
    if OnDeviceAssistant.isAvailable {
        #expect(planner.backendLabel == OnDeviceAssistant.label)
        #expect(plan.actions.contains(ComputerAction(type: .openSettings, element: "Sound")))
    } else {
        #expect(plan.reply.contains(OfflineHelp.whatStillWorks))
    }
}
