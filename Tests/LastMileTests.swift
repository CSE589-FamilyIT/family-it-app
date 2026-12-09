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
    #expect(ComputerAction.searchURL("latest news & weather")?.absoluteString == "https://www.google.com/search?q=latest%20news%20%26%20weather")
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
