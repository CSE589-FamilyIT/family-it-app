import Testing
import Foundation
@testable import FamilyITCore

@Test func notesStartForAnyConversationButNotForCalling() throws {
    for request in ["Take notes", "Take notes for my visit with Dr. Patel", "Record this call", "Please record my conversation with Mom",
                    "Transcribe my appointment", "Start taking notes"] {
        #expect(ActionRouter.route(request)?.actions.first?.type == .startRecording, "\(request)")
    }
    #expect(ActionRouter.route("Take notes for my visit with Dr. Patel")?.actions.first?.element == "Dr. Patel")
    #expect(ActionRouter.route("Record this call with my daughter Priya")?.actions.first?.element == "daughter Priya")
    #expect(ActionRouter.route("Take notes")?.actions.first?.element == nil)
    // Calling someone is not taking notes.
    #expect(ActionRouter.route("Start a call with Mom")?.actions.first?.type != .startRecording)
    #expect(ActionRouter.route("Stop taking notes")?.actions.first?.type == .stopRecording)
    // The label is only a title: still validated.
    #expect(throws: GuidanceError.self) { try ComputerAction(type: .startRecording, application: "Zoom").validated() }
    _ = try ComputerAction(type: .startRecording, element: "Dr. Patel").validated()
}

@Test func notesAreTitledByWhoAndWhen() {
    let date = DateComponents(calendar: .current, year: 2026, month: 12, day: 9).date!
    #expect(MeetingRecorder.noteTitle(label: "Dr. Patel", callApp: "Zoom", date: date).hasPrefix("Notes with Dr. Patel – "))
    #expect(MeetingRecorder.noteTitle(label: nil, callApp: "FaceTime", date: date).hasPrefix("FaceTime call notes – "))
    #expect(MeetingRecorder.noteTitle(label: nil, callApp: nil, date: date).hasPrefix("Conversation notes – "))
    #expect(MeetingRecorder.noteTitle(label: nil, callApp: nil, date: date).contains("2026"))
}

@Test func notesSayWhatTheyCanHear() {
    #expect(MeetingRecorder.statusLine(callApp: "FaceTime", computerSound: true) == "Taking notes from the microphone and your FaceTime call.")
    #expect(MeetingRecorder.statusLine(callApp: nil, computerSound: true).contains("anything your Mac plays"))
    #expect(MeetingRecorder.statusLine(callApp: "Zoom", computerSound: false).contains("allow Screen & System Audio Recording"))
}
