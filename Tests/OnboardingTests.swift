import Foundation
import Testing
@testable import FamilyITCore

// MARK: - M1 onboarding

@Test func onboardingFollowsEachFamilyPath() {
    var flow = OnboardingFlow()
    flow.start()
    flow.setName("   ")
    #expect(flow.step == .name) // blank names don't advance
    flow.setName(" Margaret ")
    #expect(flow.personName == "Margaret")
    #expect(flow.step == .family)

    var code = flow; code.choose(.haveCode)
    #expect(code.step == .enterCode)
    code.familyConnected()
    #expect(code.step == .permissions) // permissions come right after family, before the hearing check
    code.next()
    #expect(code.step == .talkTest)
    code.back()
    #expect(code.step == .permissions)
    code.back()
    #expect(code.step == .enterCode)

    var solo = flow; solo.choose(.selfSetup)
    #expect(solo.step == .inviteFamily)
    #expect(solo.progress.current == 3)

    var later = flow; later.choose(.later)
    #expect(later.step == .permissions)
    #expect(later.progress == (4, 7))
    later.next(); later.next(); later.next(); later.next()
    #expect(later.isComplete)
}

@Test func pairingLinksArePreFilledButNeverAutoConnect() {
    #expect(OnboardingFlow.pairingCode(in: URL(string: "mamo://pair?code=9f-65zr")!) == "9F65ZR")
    #expect(OnboardingFlow.pairingCode(in: URL(string: "mamo://pair?code=1")!) == nil)
    #expect(OnboardingFlow.pairingCode(in: URL(string: "https://evil.test/pair?code=9F65ZR")!) == nil)
    #expect(OnboardingFlow.pairingCode(in: URL(string: "mamo://other?code=9F65ZR")!) == nil)

    var flow = OnboardingFlow()
    flow.receive(URL(string: "mamo://pair?code=9F65ZR")!)
    #expect(flow.step == .name) // still asks the name first
    flow.setName("Margaret")
    flow.receive(URL(string: "mamo://pair?code=9F65ZR")!)
    #expect(flow.step == .enterCode)
    #expect(flow.pendingCode == "9F65ZR")
}

@Test @MainActor func onboardingProgressSurvivesRelaunch() {
    let defaults = UserDefaults(suiteName: "Onboarding-\(UUID().uuidString)")!
    let store = OnboardingStore(defaults: defaults)
    store.flow.start(); store.flow.setName("Margaret")
    let relaunched = OnboardingStore(defaults: defaults)
    #expect(relaunched.flow.step == .family)
    #expect(relaunched.flow.personName == "Margaret")
    #expect(OnboardingStore(defaults: UserDefaults(suiteName: "Onboarding-\(UUID().uuidString)")!, alreadySetUp: true).flow.isComplete)
}

// MARK: - M2 self-setup and invites

@Test @MainActor func selfSetupRegistersAndKeepsInviteCode() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(paired: false, server: server)
    let invite = try await link.register(name: "  Margaret ")
    link.stop()
    #expect(link.isPaired)
    #expect(link.personName == "Margaret")
    #expect(invite.code == "K7MP2QXA")
    #expect(link.invite == invite)
    #expect(server.bodies("/register").first?["name"] as? String == "Margaret")
    #expect(invite.shareText.contains("K7MP2QXA"))
    let next = try await link.createInvite()
    #expect(next.code == "N4PQ8RST")
    #expect(link.invite?.code == "N4PQ8RST")
    link.unpair()
    #expect(link.invite == nil)
}

// MARK: - M4 hosted assistant

@Test @MainActor func connectedMacsPlanWithTheHostedAssistant() async throws {
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    let planner = ActionPlanner()
    planner.careLink = link
    let plan = try await planner.plan("I want to write something down", context: "Completed: open_application")
    #expect(plan.actions.map(\.type) == [.openApplication])
    #expect(planner.backendLabel == "Mamo assistant")
    let body = try #require(server.bodies("/assist/plan").first)
    #expect(body["request"] as? String == "I want to write something down")
    #expect(body["context"] as? String == "Completed: open_application")
    #expect(body.keys.sorted() == ["context", "request"]) // the Mac never sends its own prompt
    #expect(try await planner.summarize("Doctor: take one tablet daily") == "• Take one tablet daily")
}

@Test @MainActor func hostedAssistantDownNeverShowsServerError() async throws {
    let server = FakeCareServer()
    server.assistDown = true
    let link = try await makeCareLink(server: server)
    let planner = ActionPlanner()
    planner.careLink = link
    planner.isOnline = { true }
    // Falls back to Codex/Claude, Apple's on-device model, or plain help: always an answer, never the 503 text.
    let plan = try await planner.plan("Check my email", context: "")
    #expect(!plan.actions.isEmpty || !plan.reply.isEmpty)
    #expect(!plan.reply.contains("not configured"))
    #expect(planner.backendLabel != "Mamo assistant")
    #expect(server.bodies("/assist/plan").count == 1)
    #expect(ActionPlanner.hostedUnavailable(CareLinkError(status: 503, message: "")))
    #expect(ActionPlanner.hostedUnavailable(URLError(.notConnectedToInternet)))
    #expect(!ActionPlanner.hostedUnavailable(CareLinkError(status: 401, message: "")))
    #expect(!ActionPlanner.hostedUnavailable(CareLinkError(status: 403, message: "")))
}

@Test func longTranscriptsSplitWithoutLosingLines() {
    let lines = (1...50).map { "Line \($0) " + String(repeating: "x", count: 30) }
    let pieces = ActionPlanner.split(lines.joined(separator: "\n"), limit: 400)
    #expect(pieces.count > 1)
    #expect(pieces.allSatisfy { $0.count <= 400 })
    #expect(pieces.joined().contains("Line 50 "))
}

// MARK: - M5 family-managed settings

@Test @MainActor func familySettingsApplyContactsAndPreferences() async throws {
    let defaults = UserDefaults(suiteName: "Family-\(UUID().uuidString)")!
    let server = FakeCareServer()
    let link = try await makeCareLink(server: server)
    var applied: CareConfig?
    link.onConfig = { applied = $0 }
    let config = try #require(await link.refreshConfig())
    #expect(applied == config)
    #expect(link.careTeam == [CareTeamMember(name: "Sam", relationship: "son", role: "owner")])

    FamilySettings.apply(config, to: defaults)
    #expect(defaults.string(forKey: "notesFolder") == "Mamo")
    #expect(defaults.string(forKey: "backend") == "auto")
    #expect(!FamilySettings.sendsWithoutConfirmation(defaults))
    #expect(defaults.object(forKey: FamilySettings.allowMeetingNotesKey) as? Bool == false)

    let son = try #require(FamilySettings.familyContact(matching: "My Son", defaults: defaults))
    #expect(son.destination == "+1 425 555 0199")
    #expect(son.name == "Sam Sharma")
    #expect(FamilySettings.familyContact(matching: "Sam", defaults: defaults)?.destination == "+1 425 555 0199")
    #expect(FamilySettings.familyContact(matching: "Priya", defaults: defaults) == nil)

    FamilySettings.clear(defaults)
    #expect(FamilySettings.sendsWithoutConfirmation(defaults)) // back to the Mac's default
    #expect(FamilySettings.familyContact(matching: "my son", defaults: defaults) == nil)
}

// MARK: - M3 updates

@Test func versionComparisonIsNumeric() {
    #expect(AppUpdater.isNewer("1.10", than: "1.9"))
    #expect(AppUpdater.isNewer("2.0", than: "1.9.9"))
    #expect(!AppUpdater.isNewer("1.0", than: "1.0.0"))
    #expect(!AppUpdater.isNewer("1.2", than: "1.3"))
}

nonisolated private final class FeedServer: CareTransport, @unchecked Sendable {
    let body: String
    init(_ body: String) { self.body = body }
    func send(_ request: URLRequest) async throws -> (Data, Int) { (Data(body.utf8), 200) }
}

@Test @MainActor func updaterOffersOnlyNewerHttpsReleases() async {
    let newer = AppUpdater(feed: URL(string: "https://example.test/appcast.json")!, currentVersion: "1.0",
        transport: FeedServer(#"{"version":"1.1","build":"12","url":"https://example.test/FamilyIT-1.1.dmg","notes":"x","minimumSystemVersion":"14.0"}"#))
    await newer.check()
    #expect(newer.available?.version == "1.1")

    let insecure = AppUpdater(feed: URL(string: "https://example.test/appcast.json")!, currentVersion: "1.0",
        transport: FeedServer(#"{"version":"1.1","url":"http://example.test/FamilyIT-1.1.dmg"}"#))
    await insecure.check()
    #expect(insecure.available == nil)

    let current = AppUpdater(feed: URL(string: "https://example.test/appcast.json")!, currentVersion: "1.1",
        transport: FeedServer(#"{"version":"1.1","url":"https://example.test/FamilyIT-1.1.dmg"}"#))
    await current.check()
    #expect(current.available == nil)

    let tooNew = AppUpdater(feed: URL(string: "https://example.test/appcast.json")!, currentVersion: "1.0",
        transport: FeedServer(#"{"version":"1.1","url":"https://example.test/x.dmg","minimumSystemVersion":"99.0"}"#))
    await tooNew.check()
    #expect(tooNew.available == nil)
}

@Test func hearingCheckOnlyPassesOnAGreeting() {
    for heard in ["Hello", "hello.", "Hi there", "Hey Mamo", "Hello? Can you hear me"] { #expect(OnboardingFlow.isGreeting(heard), "\(heard)") }
    for heard in ["", "Let’s check that I can hear you", "yellow", "this is a test", "Thigh"] { #expect(!OnboardingFlow.isGreeting(heard), "\(heard)") }
}
