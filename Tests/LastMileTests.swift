import Testing
import Foundation
@testable import FamilyITCore

@Test func searchesAreHandledInFullNotJustTheFirstStep() throws {
    func first(_ request: String) -> ComputerAction? { ActionRouter.route(request)?.actions.first }
    let chrome = try #require(first("Can you open Google Chrome and search up the latest news?"))
    #expect(chrome.type == .searchWeb && chrome.application == "Google Chrome" && chrome.text == "the latest news")
    #expect(ActionRouter.route("Can you open Google Chrome and search up the latest news?")?.actions.count == 1)
    #expect(first("Search for knitting patterns in Safari")?.application == "Safari")
    #expect(first("Search for knitting patterns in Safari")?.text == "knitting patterns")
    #expect(first("Google the CVS hours on Pine Street")?.text == "the CVS hours on Pine Street")
    #expect(first("Look up the weather in Seattle")?.type == .searchWeb)
    #expect(first("Search the web for easy soup recipes")?.text == "easy soup recipes")
    // Plain opens and non-web searches are unchanged.
    #expect(first("Open Google Chrome")?.type == .openApplication)
    #expect(first("Search my photos for the beach") == nil)
}

@Test func webSearchIsValidatedAndBuildsASafeURL() throws {
    _ = try ComputerAction(type: .searchWeb, application: "Google Chrome", text: "latest news").validated()
    _ = try ComputerAction(type: .searchWeb, text: "latest news").validated()
    #expect(throws: GuidanceError.self) { try ComputerAction(type: .searchWeb, application: "Terminal", text: "x").validated() }
    #expect(throws: GuidanceError.self) { try ComputerAction(type: .searchWeb, text: String(repeating: "a", count: 201)).validated() }
    #expect(ComputerAction.searchURL("latest news & weather")?.absoluteString == "https://www.google.com/search?q=latest%20news%20%26%20weather&tbm=nws")
    #expect(ComputerAction.browserBundleID("Chrome") == "com.google.Chrome")
    #expect(ActionPlanner.schema.contains("search_web"))
}

@Test func aStrayFieldDoesNotThrowAwayAGoodPlan() throws {
    // Real Claude output for "Open Mail and write my son an email saying happy birthday".
    let json = #"{"reply":"I'll write it.","actions":[{"requiresConfirmation":true,"application":"Mail","type":"use_computer","element":null,"text":"Open Mail and start a new email to their son saying Happy birthday. Leave it as a draft."}]}"#
    let plan = try ActionPlan.decode(Data(json.utf8))
    #expect(plan.actions.first?.type == .useComputer && plan.actions.first?.application == nil)
    // Fields that ARE used are still checked: an unsafe value is still rejected.
    let unsafe = #"{"reply":"","actions":[{"requiresConfirmation":true,"application":"Terminal","type":"search_web","element":null,"text":"x"}]}"#
    #expect(throws: GuidanceError.self) { try ActionPlan.decode(Data(unsafe.utf8)) }
    #expect(throws: GuidanceError.self) { try ActionPlan.decode(Data(#"{"reply":"","actions":[{"type":"open_url","text":"file:///etc/passwd","requiresConfirmation":true}]}"#.utf8)) }
}

@Test func onlySafeFailuresMoveOnToTheScreen() {
    struct Missing: Error {}
    #expect(ComputerUseAgent.canEscalate(ComputerAction(type: .openApplication, application: "Chrome"), after: Missing()))
    #expect(ComputerUseAgent.canEscalate(ComputerAction(type: .findMeeting), after: GuidanceError.targetChanged))
    // Never redo things that send, save or record, and never route around a block.
    #expect(!ComputerUseAgent.canEscalate(ComputerAction(type: .sendMessage, application: "Sam", text: "hi"), after: Missing()))
    #expect(!ComputerUseAgent.canEscalate(ComputerAction(type: .createNote, element: "a", text: "b"), after: Missing()))
    #expect(!ComputerUseAgent.canEscalate(ComputerAction(type: .useComputer, text: "x"), after: Missing()))
    #expect(!ComputerUseAgent.canEscalate(ComputerAction(type: .openApplication, application: "Terminal"), after: GuidanceError.unsafeAction))
    #expect(!ComputerUseAgent.canEscalate(ComputerAction(type: .openURL, text: "https://a.com"), after: CancellationError()))
}

@MainActor private final class MissingAppRuntime: ActionExecuting {
    let contacts = ContactDirectory()
    let recorder = MeetingRecorder()
    let summary = ""
    var executed: [ComputerAction] = []
    func execute(_ action: ComputerAction) async throws -> ExecutionResult {
        executed.append(action)
        if action.type == .openApplication { throw AssistantFailure("No app named “Chrom” is installed.") }
        return .completed("Did it on the screen.")
    }
}

@Test @MainActor func aFailedQuickStepFinishesOnTheScreen() async throws {
    let saved = ComputerUseAgent.takeOverCheck
    ComputerUseAgent.takeOverCheck = { true }
    defer { ComputerUseAgent.takeOverCheck = saved }
    let runtime = MissingAppRuntime()
    let link = CareLink(baseURL: URL(string: "http://localhost/device-api")!, transport: FakeCareServer(),
                        secrets: MemoryCareSecretStore(), defaults: UserDefaults(suiteName: UUID().uuidString)!)
    let vm = VoiceAssistantViewModel(runtime: runtime, speaksResponses: false, enableHoverGuide: false, careLink: link)
    vm.begin(problem: "Open Chrom")
    for _ in 0..<100 where vm.isPreparing { try await Task.sleep(for: .milliseconds(20)) }
    #expect(runtime.executed.map(\.type) == [.openApplication, .useComputer])
    #expect(runtime.executed.last?.text?.hasPrefix("Open Chrom") == true)
    #expect(vm.currentTurn?.text == "Did it on the screen.")
}

@Test func searchQueriesAreCleanWhereverTheBrowserIsMentioned() throws {
    func parse(_ text: String) -> (query: String, browser: String?)? { WebSearch.parse(text) }
    #expect(parse("Search up the latest news using my Google Chrome")?.query == "the latest news")
    #expect(parse("Search up the latest news using my Google Chrome")?.browser == "Google Chrome")
    #expect(parse("Can you open my Chrome and then look up the weather in Seattle for me?")?.query == "the weather in Seattle")
    #expect(parse("Look up the Seahawks score on Safari please")?.browser == "Safari")
    #expect(parse("Google how to make banana bread")?.query == "how to make banana bread")
    #expect(parse("Find my glasses") == nil)
    #expect(parse("Search for my photos from Christmas") == nil)
    // News opens Google's News tab.
    #expect(WebSearch.url(for: "the latest news")?.absoluteString.contains("tbm=nws") == true)
    #expect(WebSearch.url(for: "banana bread")?.absoluteString.contains("tbm") == false)
}
