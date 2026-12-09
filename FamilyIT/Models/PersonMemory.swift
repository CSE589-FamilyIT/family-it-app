import Foundation

/// One thing Mamo knows about the person, e.g. "Insurance is Blue Cross Blue Shield (PPO)" or
/// "Daughter Priya calls on Sundays". Kept on this Mac only.
nonisolated struct Memory: Codable, Equatable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        /// The person said "remember that…".
        case told
        /// Mamo picked it up from a conversation.
        case learned
    }
    var id = UUID()
    var text: String
    var source: Source
    var createdAt = Date()
    /// Last time it helped answer a request; recent ones are offered first.
    var lastUsedAt: Date?
}

/// What Mamo remembers about the person. Stored as JSON in Application Support (readable only by this user),
/// never synced, and never holding passwords, codes, card or Social Security numbers.
@MainActor final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()
    static let limit = 150

    @Published private(set) var memories: [Memory] = []
    private let url: URL

    init(url: URL = MemoryStore.defaultURL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder.memory.decode([Memory].self, from: data) {
            memories = saved
        }
    }

    nonisolated static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("FamilyIT/memories.json")
    }

    /// Adds a fact unless it's a secret, too short, or already known. Returns the stored memory (or the
    /// existing one it matched), or nil if it was refused.
    @discardableResult
    func remember(_ text: String, source: Memory.Source) -> Memory? {
        guard let fact = MemoryText.clean(text) else { return nil }
        if let index = memories.firstIndex(where: { MemoryText.sameFact($0.text, fact) }) {
            // Something the person said outright replaces what Mamo inferred, and newer wording wins.
            if source == .told || memories[index].source == .learned { memories[index].text = fact }
            if source == .told { memories[index].source = .told }
            save()
            return memories[index]
        }
        let memory = Memory(text: fact, source: source)
        memories.append(memory)
        if memories.count > Self.limit {
            // Drop the oldest learned ones first; what the person told Mamo is kept longest.
            let learned = memories.enumerated().filter { $0.element.source == .learned }
            let drop = (learned.min { ($0.element.lastUsedAt ?? $0.element.createdAt) < ($1.element.lastUsedAt ?? $1.element.createdAt) }
                        ?? memories.enumerated().min { $0.element.createdAt < $1.element.createdAt })!.offset
            memories.remove(at: drop)
        }
        save()
        return memory
    }

    /// Removes memories matching `query` ("my doctor", "Blue Cross"). Returns what was removed.
    @discardableResult
    func forget(matching query: String) -> [Memory] {
        let words = MemoryText.keywords(query)
        guard !words.isEmpty else { return [] }
        let removed = memories.filter { memory in
            let have = MemoryText.keywords(memory.text)
            return words.allSatisfy { word in have.contains { $0.hasPrefix(word) || word.hasPrefix($0) } }
        }
        guard !removed.isEmpty else { return [] }
        memories.removeAll { item in removed.contains { $0.id == item.id } }
        save()
        return removed
    }

    func forget(_ id: Memory.ID) {
        memories.removeAll { $0.id == id }
        save()
    }

    func forgetAll() {
        memories = []
        save()
    }

    /// The memories most related to `request`, plus the most recent ones, for the assistant's context.
    func relevant(to request: String, limit: Int = 12) -> [Memory] {
        let words = MemoryText.keywords(request)
        let scored = memories.map { memory -> (Memory, Int) in
            let have = MemoryText.keywords(memory.text)
            return (memory, words.filter { word in have.contains { $0.hasPrefix(word) || word.hasPrefix($0) } }.count)
        }
        let matching = scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
        let recent = memories.sorted { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
        var picked: [Memory] = []
        for memory in matching + recent where !picked.contains(where: { $0.id == memory.id }) && picked.count < limit {
            picked.append(memory)
        }
        let now = Date()
        for memory in matching.prefix(limit) {
            if let index = memories.firstIndex(where: { $0.id == memory.id }) { memories[index].lastUsedAt = now }
        }
        if !matching.isEmpty { save() }
        return picked
    }

    /// Lines for the planner's context. Empty when nothing is known.
    func contextBlock(for request: String) -> String {
        let picked = relevant(to: request)
        guard !picked.isEmpty else { return "" }
        return "What Mamo remembers about the person (use it instead of asking again; it may be out of date):\n"
            + picked.map { "- \($0.text)" }.joined(separator: "\n")
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder.memory.encode(memories).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Memory is a convenience: never interrupt the person over it.
        }
    }
}

private extension JSONEncoder {
    static var memory: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .prettyPrinted; return e }
}
private extension JSONDecoder {
    static var memory: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

/// Text rules for memories: cleaning, secrets, matching.
nonisolated enum MemoryText {
    /// Trimmed, first letter capitalized, at most 200 characters. Nil for secrets and fragments.
    static func clean(_ text: String) -> String? {
        var fact = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”.")))
        guard fact.count >= 4, !isSecret(fact) else { return nil }
        fact = String(fact.prefix(200))
        return fact.prefix(1).uppercased() + fact.dropFirst()
    }

    /// Passwords, PINs, codes, card/account/Social Security numbers, or any long run of digits.
    static func isSecret(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.range(of: #"\b(password|passcode|passwd|pin|pin code|security code|cvv|cvc|one-time code|verification code|social security number|ssn|card number|account number|routing number)\b"#,
                       options: .regularExpression) != nil { return true }
        // Social Security numbers (123-45-6789), and card or bank numbers (12+ digits, grouped or not).
        // Phone numbers (10–11 digits) are fine to keep: "Their doctor is Dr. Patel, 206 555 0142".
        if text.range(of: #"(?<!\d)\d{3}[\s-]?\d{2}[\s-]?\d{4}(?!\d)"#, options: .regularExpression) != nil,
           text.range(of: #"(?<!\d)\d{3}[\s.-]\d{3}[\s.-]\d{4}(?!\d)"#, options: .regularExpression) == nil { return true }
        let pattern = try! NSRegularExpression(pattern: #"\d[\d\s().-]*\d"#)
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let run = text[range], digits = run.filter(\.isNumber).count
            if digits >= 12 { return true }
            if digits == 9, run.allSatisfy(\.isNumber) { return true }
        }
        return false
    }

    /// Lowercased content words (no filler), for matching and forgetting.
    static func keywords(_ text: String) -> Set<String> {
        let filler: Set<String> = ["the", "a", "an", "my", "me", "i", "is", "are", "was", "to", "of", "and", "or", "in", "on", "at",
                                   "for", "with", "that", "this", "it", "you", "your", "about", "please", "can", "could", "do",
                                   "what", "who", "when", "where", "how", "be", "has", "have", "had", "from", "remember", "forget"]
        let words = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !filler.contains($0) }
        return Set(words)
    }

    /// Same fact in other words: one's keywords mostly contained in the other's.
    static func sameFact(_ a: String, _ b: String) -> Bool {
        let x = keywords(a), y = keywords(b)
        guard !x.isEmpty, !y.isEmpty else { return a.lowercased() == b.lowercased() }
        let shared = x.intersection(y).count
        return Double(shared) / Double(min(x.count, y.count)) >= 0.8
    }
}

/// Spoken memory commands, handled on the Mac before any planner.
nonisolated enum MemoryIntent: Equatable {
    case remember(String)
    case forget(String)
    case forgetEverything
    case list

    static func parse(_ text: String) -> MemoryIntent? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased().replacingOccurrences(of: "’", with: "'")
        let lead = #"^(?:(?:mamo,?\s+)?(?:please\s+)?(?:can you\s+|could you\s+)?)"#
        if lower.range(of: lead + #"(forget (everything|all of it|all about me|what you know about me)|erase (all )?(your|my) memor(y|ies))[.!?]*$"#, options: .regularExpression) != nil {
            return .forgetEverything
        }
        if lower.range(of: lead + #"(what do you (remember|know) about me|what have you (remembered|learned|learnt)( about me)?|what do you remember)\??$"#, options: .regularExpression) != nil {
            return .list
        }
        if let range = trimmed.range(of: lead + #"(?:remember|keep in mind|don't forget|do not forget|note)(?: that)?\s+(.+)$"#, options: [.regularExpression, .caseInsensitive]) {
            let body = trimmed[range].replacingOccurrences(of: lead + #"(?:remember|keep in mind|don't forget|do not forget|note)(?: that)?\s+"#,
                                                         with: "", options: [.regularExpression, .caseInsensitive])
            // "Remember to take my pills" is a reminder request, not a fact; leave it to the planner.
            if body.lowercased().hasPrefix("to ") { return nil }
            return .remember(MemoryIntent.firstPerson(body))
        }
        if let range = trimmed.range(of: lead + #"forget(?: that| about)?\s+(.+)$"#, options: [.regularExpression, .caseInsensitive]) {
            let body = trimmed[range].replacingOccurrences(of: lead + #"forget(?: that| about)?\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            let what = body.trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
            // "Forget it" / "forget that" mean never mind, not a memory.
            if ["it", "that", "this", "about it", "it then"].contains(what.lowercased()) { return nil }
            return .forget(what)
        }
        return nil
    }

    /// Back to "you" for reading memories aloud: "Their doctor is Dr. Patel." → "Your doctor is Dr. Patel."
    static func secondPerson(_ text: String) -> String {
        var fact = text
        let swaps: [(String, String)] = [(#"^Their\b"#, "Your"), (#"^They're\b"#, "You're"), (#"^They are\b"#, "You are"),
                                         (#"^They\b"#, "You"), (#"\btheir\b"#, "your"), (#"\bthey're\b"#, "you're"),
                                         (#"\bthey are\b"#, "you are"), (#"\bthemselves\b"#, "yourself"), (#"\bthem\b"#, "you"),
                                         (#"\btheirs\b"#, "yours"), (#"\bthey\b"#, "you")]
        for (pattern, replacement) in swaps {
            fact = fact.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return fact.hasSuffix(".") ? fact : fact + "."
    }

    /// "my insurance is Blue Cross" → "Their insurance is Blue Cross", so facts read the same however they were said.
    static func firstPerson(_ text: String) -> String {
        var fact = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let swaps: [(String, String)] = [(#"(?i)^i am\b"#, "They are"), (#"(?i)^i'm\b"#, "They're"), (#"(?i)^i\b"#, "They"),
                                         (#"(?i)^my\b"#, "Their"), (#"(?i)\bmy\b"#, "their"), (#"(?i)\bi'm\b"#, "they're"),
                                         (#"(?i)\bi am\b"#, "they are"), (#"(?i)\bme\b"#, "them"), (#"(?i)\bmine\b"#, "theirs"),
                                         (#"(?i)\bi\b"#, "they")]
        for (pattern, replacement) in swaps {
            fact = fact.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return fact
    }
}
