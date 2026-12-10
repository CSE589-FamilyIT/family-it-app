import Foundation

/// First-run steps after download. Persisted after every step so quitting resumes in place.
///
///   welcome → name → family ─┬─ "I have a code"        → enterCode ─┐
///                            ├─ "I'm setting it up"    → inviteFamily┤
///                            └─ "Not now" ───────────────────────────┤
///                                       permissions → talkTest → aiSetup → tryIt → done
nonisolated struct OnboardingFlow: Equatable, Codable, Sendable {
    enum Step: String, Codable, CaseIterable, Sendable {
        case welcome, name, family, enterCode, inviteFamily, permissions, talkTest, aiSetup, tryIt, done
    }
    enum FamilyChoice: String, Codable, Sendable { case haveCode, selfSetup, later }

    private(set) var step: Step = .welcome
    private(set) var personName = ""
    private(set) var familyChoice: FamilyChoice?
    /// Code delivered by a mamo://pair link, pre-filled on the code screen.
    private(set) var pendingCode: String?

    var isComplete: Bool { step == .done }
    /// 1-based position for "Step 2 of 6" style progress (branch screens share a slot).
    var progress: (current: Int, total: Int) {
        let order: [Step] = [.welcome, .name, .family, .permissions, .talkTest, .aiSetup, .tryIt]
        let slot: Step = (step == .enterCode || step == .inviteFamily) ? .family : step
        return ((order.firstIndex(of: slot) ?? order.count - 1) + 1, order.count)
    }

    mutating func start() { step = .name }

    mutating func setName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        personName = String(trimmed.prefix(80))
        step = .family
    }

    mutating func choose(_ choice: FamilyChoice) {
        familyChoice = choice
        switch choice {
        case .haveCode: step = .enterCode
        case .selfSetup: step = .inviteFamily
        case .later: step = .permissions
        }
    }

    /// Pairing or registration succeeded (or the person skipped the invite screen).
    mutating func familyConnected() { pendingCode = nil; step = .permissions }

    mutating func back() {
        switch step {
        case .name: step = .welcome
        case .family: step = .name
        case .enterCode, .inviteFamily: step = .family
        case .permissions: step = familyChoice == .haveCode ? .enterCode : familyChoice == .selfSetup ? .inviteFamily : .family
        case .talkTest: step = .permissions
        case .aiSetup: step = .talkTest
        case .tryIt: step = .aiSetup
        case .welcome, .done: break
        }
    }

    mutating func next() {
        switch step {
        case .welcome: step = .name
        case .permissions: step = .talkTest
        case .talkTest: step = .aiSetup
        case .aiSetup: step = .tryIt
        case .tryIt: step = .done
        case .name, .family, .enterCode, .inviteFamily, .done: break
        }
    }

    mutating func finish() { step = .done }

    /// Handles mamo://pair?code=XXXXXX. Returns the cleaned code if the URL is a pairing link.
    @discardableResult
    mutating func receive(_ url: URL) -> String? {
        guard let code = Self.pairingCode(in: url) else { return nil }
        pendingCode = code
        if !isComplete {
            if personName.isEmpty { step = .name } else { familyChoice = .haveCode; step = .enterCode }
        }
        return code
    }

    /// The hearing check passes only on a greeting ("Hello", "Hi", "Hey"), not on any sound at all.
    static func isGreeting(_ text: String) -> Bool {
        text.lowercased().range(of: #"\b(hello|hallo|hullo|helo|hi|hey|hiya|howdy)\b"#, options: .regularExpression) != nil
    }

    static func pairingCode(in url: URL) -> String? {
        guard url.scheme?.lowercased() == "mamo",
              (url.host?.lowercased() == "pair" || url.path.lowercased().hasSuffix("pair")),
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { return nil }
        let code = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        return (4...12).contains(code.count) ? code : nil
    }
}

/// Saves onboarding progress in UserDefaults.
@MainActor final class OnboardingStore: ObservableObject {
    @Published var flow: OnboardingFlow { didSet { save() } }
    private let defaults: UserDefaults
    private static let key = "onboarding.flow"

    init(defaults: UserDefaults = .standard, alreadySetUp: Bool = false) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode(OnboardingFlow.self, from: data) {
            flow = saved
        } else {
            var fresh = OnboardingFlow()
            // People already connected to family before onboarding existed skip it.
            if alreadySetUp { fresh.finish() }
            flow = fresh
        }
    }

    private func save() { defaults.set(try? JSONEncoder().encode(flow), forKey: Self.key) }
}
