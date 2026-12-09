import Testing
import Foundation
@testable import FamilyITCore

@MainActor private func freshStore() -> MemoryStore {
    MemoryStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("mamo-memory-\(UUID()).json"))
}

@Test func memoryCommandsAreRecognized() {
    #expect(MemoryIntent.parse("Remember that my insurance is Blue Cross") == .remember("Their insurance is Blue Cross"))
    #expect(MemoryIntent.parse("Mamo, please remember I like large text") == .remember("They like large text"))
    #expect(MemoryIntent.parse("Forget about my old doctor") == .forget("my old doctor"))
    #expect(MemoryIntent.parse("Forget everything") == .forgetEverything)
    #expect(MemoryIntent.parse("What do you remember about me?") == .list)
    #expect(MemoryIntent.parse("What do you know about me") == .list)
    // Not memory commands.
    #expect(MemoryIntent.parse("Remember to take my pills at 8") == nil) // a reminder, for the planner
    #expect(MemoryIntent.parse("Forget it") == nil) // never mind
    #expect(MemoryIntent.parse("Open Safari") == nil)
}

@Test func secretsAreNeverRemembered() {
    for secret in ["My password is tulip42", "My PIN is 4821", "My social security number is 123-45-6789",
                   "Card 4111 1111 1111 1111", "The verification code is 551203", "Account number 123456789"] {
        #expect(MemoryText.isSecret(secret), "\(secret)")
        #expect(MemoryText.clean(secret) == nil, "\(secret)")
    }
    for fact in ["Their insurance is Blue Cross PPO", "Their doctor is Dr. Patel at 206 555 0142", "Daughter Priya calls on Sundays"] {
        #expect(!MemoryText.isSecret(fact), "\(fact)")
    }
}

@Test @MainActor func storeRemembersDedupesForgetsAndPersists() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mamo-memory-\(UUID()).json")
    let store = MemoryStore(url: url)
    store.remember("Their insurance is Blue Cross", source: .learned)
    store.remember("their insurance is Blue Cross PPO", source: .told) // same fact, newer wording, told wins
    store.remember("Their doctor is Dr. Patel", source: .told)
    #expect(store.remember("My password is tulip42", source: .told) == nil)
    #expect(store.memories.count == 2)
    #expect(store.memories[0].text == "Their insurance is Blue Cross PPO" && store.memories[0].source == .told)
    // Saved to disk, readable only by this user.
    let reloaded = MemoryStore(url: url)
    #expect(reloaded.memories.map(\.text) == store.memories.map(\.text))
    let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
    #expect(store.forget(matching: "my doctor").count == 1)
    #expect(store.memories.map(\.text) == ["Their insurance is Blue Cross PPO"])
    store.forgetAll()
    #expect(store.memories.isEmpty && MemoryStore(url: url).memories.isEmpty)
}

@Test @MainActor func relevantMemoriesGoIntoTheRequestContext() {
    let store = freshStore()
    store.remember("Their insurance is Blue Cross PPO, member portal at bcbs.com", source: .told)
    store.remember("Daughter Priya calls on Sundays", source: .learned)
    let block = store.contextBlock(for: "Check on my insurance claim")
    #expect(block.contains("Blue Cross"))
    #expect(store.relevant(to: "insurance claim").first?.text.contains("Blue Cross") == true)
    #expect(freshStore().contextBlock(for: "anything").isEmpty)
}

@Test func memoriesReadBackAsYou() {
    #expect(MemoryIntent.secondPerson("Their doctor is Dr. Patel") == "Your doctor is Dr. Patel.")
    #expect(MemoryIntent.secondPerson("They like large text.") == "You like large text.")
}

@Test @MainActor func sayingRememberStoresAndAnswersOnTheMac() async throws {
    let store = freshStore()
    let link = CareLink(baseURL: URL(string: "http://localhost/device-api")!, transport: FakeCareServer(),
                        secrets: MemoryCareSecretStore(), defaults: UserDefaults(suiteName: UUID().uuidString)!)
    let vm = VoiceAssistantViewModel(speaksResponses: false, enableHoverGuide: false, careLink: link, memories: store)
    vm.begin(problem: "Remember that my pharmacy is the Walgreens on Main Street")
    #expect(store.memories.map(\.text) == ["Their pharmacy is the Walgreens on Main Street"])
    #expect(vm.currentTurn?.text == "Okay, I’ll remember that.")
    vm.begin(problem: "Remember that my password is tulip42")
    #expect(store.memories.count == 1)
    #expect(vm.currentTurn?.text.contains("don’t keep passwords") == true)
    vm.begin(problem: "What do you remember about me?")
    #expect(vm.currentTurn?.text.contains("Your pharmacy is the Walgreens on Main Street") == true)
}

@Test func learnedFactsMustComeFromTheConversation() {
    let talk = "User: Can you check my claim\nAssistant: Which insurance company?\nUser: Blue Cross, from my eye doctor Dr. Lee"
    #expect(OnDeviceAssistant.grounded("Their insurance company is Blue Cross.", in: talk))
    #expect(OnDeviceAssistant.grounded("Their eye doctor is Dr. Lee.", in: talk))
    #expect(!OnDeviceAssistant.grounded("They read email in Gmail in Safari.", in: talk)) // the prompt's example, not said
    #expect(!OnDeviceAssistant.grounded("They prefer phone calls.", in: talk))
}
