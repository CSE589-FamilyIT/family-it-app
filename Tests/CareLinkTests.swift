import Foundation
import Testing
@testable import FamilyITCore

/// Fake device API: records requests and answers by route.
nonisolated final class FakeCareServer: CareTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private var _offline = false
    private var _replies: [[String: String]] = []
    private var _revoked = false
    private var _assistDown = false
    var requests: [URLRequest] { lock.withLock { _requests } }
    var offline: Bool { get { lock.withLock { _offline } } set { lock.withLock { _offline = newValue } } }
    var revoked: Bool { get { lock.withLock { _revoked } } set { lock.withLock { _revoked = newValue } } }
    /// Hosted assistant not configured on the server (503).
    var assistDown: Bool { get { lock.withLock { _assistDown } } set { lock.withLock { _assistDown = newValue } } }
    func addCaregiverReply(_ body: String) {
        lock.withLock { _replies.append(["id": UUID().uuidString, "author": "caregiver", "author_name": "Sam", "body": body, "at": "2026-12-01T18:04:00.000Z"]) }
    }
    func paths(_ method: String? = nil) -> [String] {
        requests.filter { method == nil || $0.httpMethod == method }.compactMap { $0.url?.path.replacingOccurrences(of: "/device-api", with: "") }
    }
    func bodies(_ path: String) -> [[String: Any]] {
        requests.filter { $0.url?.path.hasSuffix(path) == true }
            .compactMap { $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    }

    nonisolated(unsafe) static let config: [String: Any] = [
        "person": ["id": "p1", "name": "Margaret"],
        "contacts": [[
            "id": "c1", "name": "Sam Sharma", "nickname": NSNull(), "aliases": ["my son"],
            "destinations": [["id": "d1", "kind": "phone", "value": "+1 425 555 0199", "label": "mobile"]],
            "preferred_destination_id": "d1", "updated_at": "2026-12-01T18:00:00Z"
        ]],
        "preferences": ["send_without_confirm": false, "allow_meeting_notes": false, "notes_folder": "Mamo",
                        "ai_backend": "automatic", "updated_at": "2026-12-01T18:00:00Z"],
        "careTeam": [["name": "Sam", "relationship": "son", "role": "owner"]]
    ]

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let path = request.url!.path.replacingOccurrences(of: "/device-api", with: "")
        let (offline, revoked, replies) = lock.withLock { () -> (Bool, Bool, [[String: String]]) in
            _requests.append(request); return (_offline, _revoked, _replies)
        }
        if offline { throw URLError(.notConnectedToInternet) }
        func json(_ value: Any, _ status: Int = 200) -> (Data, Int) { (try! JSONSerialization.data(withJSONObject: value), status) }
        if path == "/pair" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            guard body["code"] as? String == "9F65ZR" else { return json(["error": "That code is wrong or expired."], 400) }
            return json(["deviceToken": "fitd_test", "deviceId": "device-1", "person": ["id": "p1", "name": "Margaret"]], 201)
        }
        if path == "/register" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            return json(["deviceToken": "fitd_test", "deviceId": "device-2", "person": ["id": "p2", "name": body["name"] as! String],
                         "invite": ["code": "K7MP2QXA", "expiresAt": "2026-12-08T18:00:00.000Z"]], 201)
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fitd_test", !revoked else {
            return json(["error": "Unknown or revoked device"], 401)
        }
        if path.hasPrefix("/assist/"), assistDown { return json(["error": "The hosted assistant is not configured."], 503) }
        switch (request.httpMethod, path) {
        case ("POST", "/heartbeat"): return json(["ok": true])
        case ("POST", "/invites"): return json(["code": "N4PQ8RST", "expiresAt": "2026-12-09T18:00:00Z"], 201)
        case ("GET", "/config"): return json(Self.config)
        case ("POST", "/assist/plan"):
            return json(["reply": "", "actions": [["type": "open_application", "application": "Notes", "element": NSNull(), "text": NSNull(), "requiresConfirmation": true]]])
        case ("POST", "/assist/summarize"): return json(["summary": "• Take one tablet daily"])
        case ("POST", "/activity"): return json(["inserted": 1], 201)
        case ("POST", "/alerts"): return json(["id": "11111111-1111-1111-1111-111111111111", "status": "open", "at": "2026-12-01T18:00:00Z"], 201)
        case ("GET", let p) where p.hasSuffix("/replies"): return json(["status": "open", "replies": replies])
        case ("POST", let p) where p.hasSuffix("/replies"): return json(["id": "r1", "at": "2026-12-01T18:05:00Z"], 201)
        default: return json(["error": "Not found"], 404)
        }
    }
}

@MainActor func makeCareLink(paired: Bool = true, server: FakeCareServer = FakeCareServer()) async throws -> CareLink {
    let defaults = UserDefaults(suiteName: "CareLinkTests-\(UUID().uuidString)")!
    let link = CareLink(baseURL: URL(string: "https://example.test/device-api")!, transport: server,
                        secrets: MemoryCareSecretStore(), defaults: defaults)
    if paired { try await link.pair(code: "9f-65zr", deviceName: "Test Mac"); link.stop() }
    return link
}

@MainActor func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Condition not met in time")
}

@Test @MainActor func pairingStoresTokenAndNormalizesCode() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    #expect(link.isPaired)
    #expect(link.personName == "Margaret")
    #expect(server.bodies("/pair").first?["code"] as? String == "9F65ZR")
    await link.heartbeat()
    #expect(server.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer fitd_test")
}

@Test @MainActor func wrongCodeShowsServerMessage() async throws {
    let link = try await makeCareLink(paired: false)
    await #expect(throws: CareLinkError(status: 400, message: "That code is wrong or expired.")) {
        try await link.pair(code: "AAAAAA")
    }
    #expect(!link.isPaired)
}

@Test @MainActor func recapQueuesOfflineAndFlushesLater() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    server.offline = true
    link.record(CareActivityEvent(kind: .app, title: "Opened Safari"))
    try await Task.sleep(for: .milliseconds(50))
    #expect(link.pendingEventCount == 1)
    server.offline = false
    // A flush started by record() may still be finishing (slow under a loaded test run); keep flushing until sent.
    for _ in 0..<100 where link.pendingEventCount > 0 {
        await link.flush()
        if link.pendingEventCount > 0 { try await Task.sleep(for: .milliseconds(20)) }
    }
    #expect(link.pendingEventCount == 0)
    let events = server.bodies("/activity").last?["events"] as? [[String: Any]]
    #expect(events?.first?["title"] as? String == "Opened Safari")
    #expect(events?.first?["kind"] as? String == "app")
}

@Test @MainActor func revokedDeviceReturnsToPairing() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    server.revoked = true
    await link.heartbeat()
    #expect(!link.isPaired)
    #expect(link.lastError?.contains("disconnected") == true)
}

@Test @MainActor func caregiverRepliesSurfaceOnOpenHelpRequest() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    var heard: [String] = []
    link.onCaregiverReply = { heard.append($0.body) }
    let id = try #require(await link.raiseAlert(.helpRequest, title: "Margaret needs help", detail: "…"))
    server.addCaregiverReply("Calling you now")
    #expect(await link.pollReplies(id))
    #expect(link.latestCaregiverReply?.body == "Calling you now")
    #expect(heard == ["Calling you now"])
    #expect(await link.pollReplies(id)) // no duplicate on the next poll
    #expect(heard.count == 1)
    link.stop()
}

@Test func familyHelpPhrasesAreRecognized() {
    for phrase in ["Get my son", "Ask my family for help", "Please call my daughter", "I need a real person",
                   "Can you let my family know I need help?", "I want help from my caregiver"] {
        #expect(CareTriggers.isFamilyHelpRequest(phrase), "\(phrase)")
    }
    for phrase in ["Text my son that I'm running late", "I need help with my previous request. Explain what I can try.",
                   "Open Safari", "Help me join my doctor's meeting"] {
        #expect(!CareTriggers.isFamilyHelpRequest(phrase), "\(phrase)")
    }
}

@Test func recapNeverIncludesMessageBodiesOrCodes() {
    #expect(CareTriggers.shareableRequest("Help me join my doctor's meeting") == "Help me join my doctor's meeting")
    #expect(CareTriggers.shareableRequest("Text John that I love him") == nil)
    #expect(CareTriggers.shareableRequest("My code is 482913") == nil)
    let summary = CareTriggers.summary(for: [.init(type: .sendMessage, application: "+12065550100", text: "secret")])
    #expect(summary.title == "Sent a message")
    #expect(summary.detail == nil)
    #expect(CareTriggers.summary(for: [.init(type: .openApplication, application: "Safari")]).title == "Opened Safari")
    #expect(CareTriggers.activityKind(for: [.openApplication]) == .app)
    #expect(CareTriggers.activityKind(for: [.openApplication, .sendMessage]) == .message)
}

// MARK: - Assistant integration

@MainActor private final class CarePlanner: ActionPlanning {
    let backendLabel = "Test AI"
    var fail = false
    func plan(_ request: String, context: String) async throws -> ActionPlan {
        if fail { throw AssistantFailure("The assistant is unavailable.") }
        return ActionPlan(reply: "", actions: [.init(type: .openApplication, application: "Notes")])
    }
    func summarize(_ transcript: String) async throws -> String { "" }
}

@MainActor private final class CareRuntime: ActionExecuting {
    let contacts = ContactDirectory()
    let recorder = MeetingRecorder()
    let summary = ""
    func execute(_ action: ComputerAction) async throws -> ExecutionResult { .completed("Done") }
}

@MainActor private func assistant(_ link: CareLink, planner: CarePlanner = CarePlanner()) -> VoiceAssistantViewModel {
    let assistant = VoiceAssistantViewModel(planner: planner, runtime: CareRuntime(), speaksResponses: false,
                                            enableHoverGuide: false, careLink: link)
    link.stop()
    return assistant
}

@Test @MainActor func completedRequestsBecomeRecapEvents() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    let assistant = assistant(link)
    assistant.begin(problem: "Open Safari")
    try await eventually { server.paths("POST").contains("/activity") }
    let events = server.bodies("/activity").flatMap { $0["events"] as? [[String: Any]] ?? [] }
    #expect(events.contains { $0["title"] as? String == "Opened Safari" })
    #expect(!server.paths().contains("/alerts"))
}

@Test @MainActor func oneFailureIsInfoAndASecondEscalatesToHelpRequest() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    let planner = CarePlanner(); planner.fail = true
    let assistant = assistant(link, planner: planner)
    assistant.begin(problem: "Fix my printer")
    try await eventually { server.bodies("/alerts").count == 1 }
    #expect(server.bodies("/alerts")[0]["kind"] as? String == "failed_task")
    assistant.begin(problem: "Fix my printer please")
    try await eventually { server.bodies("/alerts").count == 2 }
    let help = server.bodies("/alerts")[1]
    #expect(help["kind"] as? String == "help_request")
    #expect((help["detail"] as? String)?.contains("Asked: “Fix my printer”") == true)
    #expect((help["detail"] as? String)?.contains("Couldn’t finish") == true)
    link.stop()
}

@Test @MainActor func askingForFamilyRaisesUrgentHelpRequest() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    let assistant = assistant(link)
    assistant.begin(problem: "Get my son")
    try await eventually { !server.bodies("/alerts").isEmpty }
    #expect(server.bodies("/alerts")[0]["kind"] as? String == "help_request")
    #expect(server.bodies("/alerts")[0]["title"] as? String == "Margaret asked for your help")
    #expect(assistant.currentTurn?.text.contains("let your family know") == true)
    link.stop()
}

@Test @MainActor func unpairedAssistantExplainsHowToConnect() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(paired: false, server: server)
    let assistant = assistant(link)
    assistant.askFamilyForHelp()
    #expect(assistant.currentTurn?.text.contains("isn’t connected") == true)
    try await Task.sleep(for: .milliseconds(30))
    #expect(server.requests.isEmpty)
}
