import Foundation
import Security

// Connects this Mac to the caregiver app through the Supabase device API
// (contract: mamo-caregiver-app docs/device-api.md). The person pairs once with a
// six-character code; afterwards the assistant reports a recap of what happened
// (activity events) and raises alerts that notify the caregiver.
//
// Privacy: only safe action descriptions are reported. Message bodies, contact
// addresses, transcripts and screen content never leave the Mac through here.

nonisolated enum CareActivityKind: String, Codable, Sendable { case task, message, app, connectivity, help, setup }
nonisolated enum CareAlertKind: String, Codable, Sendable { case helpRequest = "help_request", scamWarning = "scam_warning", failedTask = "failed_task" }

nonisolated struct CareActivityEvent: Codable, Equatable, Sendable {
    var kind: CareActivityKind
    var actor: String = "assistant"
    var title: String
    var detail: String?
    var at: Date = Date()
}

nonisolated struct CareReply: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let author: String
    let authorName: String?
    let body: String
    let at: Date
    enum CodingKeys: String, CodingKey { case id, author, body, at, authorName = "author_name" }
    var isFromCaregiver: Bool { author == "caregiver" }
}

nonisolated struct CarePairing: Codable, Equatable, Sendable {
    let deviceId: String
    let personName: String
}

/// A family invite code the person can share (M2 self-setup).
nonisolated struct CareInvite: Codable, Equatable, Sendable {
    let code: String
    let expiresAt: Date
    var shareText: String {
        "Join me on Family IT so you can help me with my computer. Install the Family IT caregiver app and enter code \(code)."
    }
}

nonisolated struct CareTeamMember: Codable, Equatable, Sendable {
    let name: String
    let relationship: String
    let role: String
}

/// Contacts and assistant settings the family manages from the caregiver app (M5).
nonisolated struct CareConfig: Codable, Equatable, Sendable {
    struct Destination: Codable, Equatable, Sendable { let id: String; let kind: String; let value: String; let label: String? }
    struct Contact: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let nickname: String?
        let aliases: [String]
        let destinations: [Destination]
        let preferredDestinationId: String?
        enum CodingKeys: String, CodingKey {
            case id, name, nickname, aliases, destinations
            case preferredDestinationId = "preferred_destination_id"
        }
        var preferredDestination: Destination? {
            destinations.first { $0.id == preferredDestinationId } ?? destinations.first
        }
    }
    struct Preferences: Codable, Equatable, Sendable {
        let sendWithoutConfirm: Bool
        let allowMeetingNotes: Bool
        let notesFolder: String
        let aiBackend: String
        enum CodingKeys: String, CodingKey {
            case sendWithoutConfirm = "send_without_confirm", allowMeetingNotes = "allow_meeting_notes"
            case notesFolder = "notes_folder", aiBackend = "ai_backend"
        }
    }
    let contacts: [Contact]
    let preferences: Preferences?
    let careTeam: [CareTeamMember]?
}

nonisolated struct CareLinkError: LocalizedError, Equatable, Sendable {
    let status: Int
    let message: String
    var errorDescription: String? { message }
    var isUnauthorized: Bool { status == 401 }
    /// Client errors other than 401 are permanent: retrying the same body will not help.
    var isPermanent: Bool { (400..<500).contains(status) && status != 401 && status != 408 && status != 429 }
}

// MARK: - Transport and storage seams

protocol CareTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

nonisolated struct URLSessionCareTransport: CareTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

protocol CareSecretStore: AnyObject {
    func read() -> String?
    func write(_ token: String?)
}

/// Device token lives in the login Keychain; the server keeps only its hash.
final class KeychainCareSecretStore: CareSecretStore {
    private let service = "com.familyit.carelink"
    private let account = "device-token"
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func write(_ token: String?) {
        SecItemDelete(query as CFDictionary)
        guard let token, let data = token.data(using: .utf8) else { return }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
}

final class MemoryCareSecretStore: CareSecretStore {
    private var token: String?
    init(_ token: String? = nil) { self.token = token }
    func read() -> String? { token }
    func write(_ token: String?) { self.token = token }
}

// MARK: - Help triggers

/// Decides when a help session should reach the caregiver.
/// - Explicit requests for family help → urgent `help_request`.
/// - The assistant failing, or "I need more help", twice in one session → `help_request`.
/// - A single failed action → `failed_task` (info; caregivers choose whether it pushes).
/// - Everything else → recap activity only.
nonisolated enum CareTriggers {
    static let escalationThreshold = 2

    static func isFamilyHelpRequest(_ text: String) -> Bool {
        let t = text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "'")).inverted)
            .joined()
        let family = "(my )?(family|son|daughter|kids|children|grandson|granddaughter|caregiver|helper)"
        let patterns = [
            "\\b(ask|get|call|alert|notify|contact|tell|let) \(family)( know)?( for help| to help| that i need help| i need help)",
            "\\b(get|ask for|need|want) help from \(family)",
            "\\b(get|call|alert|notify|contact) \(family)\\s*$",
            "\\bi (need|want) (a real person|a human|a person|someone to help me|my family)",
            "\\b(send|raise) (an )?(alert|help request)",
        ]
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil }
    }

    static func activityKind(for actions: [ActionType]) -> CareActivityKind {
        if actions.contains(where: { [.sendMessage, .draftMessage, .shareSummary].contains($0) }) { return .message }
        if actions.contains(.checkWiFi) { return .connectivity }
        if !actions.isEmpty, actions.allSatisfy({ [.openApplication, .focusApplication].contains($0) }) { return .app }
        return .task
    }

    /// Recap title/detail for completed actions, built only from safe descriptions.
    static func summary(for actions: [ComputerAction]) -> (title: String, detail: String?) {
        let types = actions.map(\.type)
        let title: String
        if types.contains(.sendMessage) { title = "Sent a message" }
        else if types.contains(.shareSummary) { title = "Shared meeting notes" }
        else if types.contains(.draftMessage) { title = "Prepared a message draft" }
        else if types.contains(.findMeeting) { title = "Opened a meeting link" }
        else if types.contains(.startRecording) { title = "Started meeting notes" }
        else if types.contains(.stopRecording) { title = "Stopped meeting notes" }
        else if types.contains(.createNote) { title = "Created a note" }
        else if types.contains(.checkWiFi) { title = "Checked Wi-Fi" }
        else if let app = actions.first(where: { $0.type == .openApplication })?.application, types.allSatisfy({ $0 == .openApplication }) {
            title = actions.count == 1 ? "Opened \(app)" : "Opened \(actions.count) apps"
        }
        else { title = actions.first.map { String($0.safeLogDescription.dropLast(while: { $0 == "." })) } ?? "Finished a task" }
        let detail = actions.count > 1 ? actions.map { "• " + $0.safeLogDescription }.joined(separator: "\n") : nil
        return (title, detail)
    }

    /// The person's own words, unless they might carry a message body, note text or a code.
    static func shareableRequest(_ text: String) -> String? {
        let lowered = text.lowercased()
        let private_ = ["text ", "message", "tell ", "send ", "email", "write", "draft", "note", "password", "passcode", "pin ", "say ", "saying"]
        guard !private_.contains(where: lowered.contains),
              lowered.range(of: #"\d{4,}"#, options: .regularExpression) == nil else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(200))
    }
}

nonisolated private struct CareFailureBody: Decodable { let error: String }

nonisolated private extension String {
    func dropLast(while predicate: (Character) -> Bool) -> Substring {
        var s = Substring(self)
        while let last = s.last, predicate(last) { s = s.dropLast() }
        return s
    }
}

// MARK: - CareLink

@MainActor final class CareLink: ObservableObject {
    static let defaultBaseURL = URL(string: "https://wmflelrqtvegdokmcbhc.supabase.co/functions/v1/device-api")!
    static let outboxLimit = 200

    @Published private(set) var pairing: CarePairing?
    @Published private(set) var lastError: String?
    /// The help request currently open, if any. Caregiver replies appear in `replies`.
    @Published private(set) var openAlertId: String?
    @Published private(set) var replies: [CareReply] = []
    @Published private(set) var invite: CareInvite?
    @Published private(set) var careTeam: [CareTeamMember] = []
    /// Called after each successful /config fetch so settings and contacts can be applied.
    var onConfig: ((CareConfig) -> Void)?
    var onUnpair: (() -> Void)?
    var isPaired: Bool { pairing != nil }
    var personName: String { pairing?.personName ?? "" }
    var latestCaregiverReply: CareReply? { replies.last(where: \.isFromCaregiver) }
    /// Called with each new caregiver reply so the assistant can read it aloud.
    var onCaregiverReply: ((CareReply) -> Void)?

    private let baseURL: URL
    private let transport: any CareTransport
    private let secrets: any CareSecretStore
    private let defaults: UserDefaults
    private var outbox: [CareActivityEvent] = []
    private var flushing = false
    private var heartbeatTask: Task<Void, Never>?
    private var replyTask: Task<Void, Never>?
    private var lastReplyAt: Date?
    var wifiName: () async -> String? = { nil }

    init(baseURL: URL? = nil, transport: any CareTransport = URLSessionCareTransport(),
         secrets: any CareSecretStore = KeychainCareSecretStore(), defaults: UserDefaults = .standard) {
        self.baseURL = baseURL
            ?? defaults.string(forKey: "careLinkBaseURL").flatMap(URL.init(string:))
            ?? Self.defaultBaseURL
        self.transport = transport
        self.secrets = secrets
        self.defaults = defaults
        if secrets.read() != nil, let data = defaults.data(forKey: Keys.pairing) {
            pairing = try? JSONDecoder().decode(CarePairing.self, from: data)
        }
        if let data = defaults.data(forKey: Keys.outbox) {
            outbox = (try? Self.decoder.decode([CareActivityEvent].self, from: data)) ?? []
        }
        if pairing != nil, let data = defaults.data(forKey: Keys.invite) {
            invite = try? Self.decoder.decode(CareInvite.self, from: data)
        }
        if pairing != nil, let data = defaults.data(forKey: Keys.team) {
            careTeam = (try? Self.decoder.decode([CareTeamMember].self, from: data)) ?? []
        }
    }

    private enum Keys {
        static let pairing = "careLink.pairing"
        static let outbox = "careLink.outbox"
        static let invite = "careLink.invite"
        static let team = "careLink.careTeam"
    }

    // MARK: Pairing

    func pair(code: String, deviceName: String = Host.current().localizedName ?? "Mac") async throws {
        let cleaned = code.uppercased().filter { $0.isLetter || $0.isNumber }
        guard cleaned.count >= 4 else { throw CareLinkError(status: 400, message: "Enter the code from your family member's app.") }
        struct Body: Encodable { let code, deviceName, appVersion: String }
        struct Person: Decodable { let id: String; let name: String }
        struct Response: Decodable { let deviceToken: String; let deviceId: String; let person: Person }
        let data = try await call("POST", "/pair", body: Body(code: cleaned, deviceName: deviceName, appVersion: Self.appVersion), authorized: false)
        let response = try Self.decoder.decode(Response.self, from: data)
        adopt(token: response.deviceToken, deviceId: response.deviceId, personName: response.person.name)
    }

    /// Self-setup: registers this Mac without a caregiver and returns a family invite code.
    @discardableResult
    func register(name: String, deviceName: String = Host.current().localizedName ?? "Mac") async throws -> CareInvite {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CareLinkError(status: 400, message: "Tell me what to call you first.") }
        struct Body: Encodable { let name, deviceName, appVersion: String }
        struct Person: Decodable { let id: String; let name: String }
        struct Response: Decodable { let deviceToken: String; let deviceId: String; let person: Person; let invite: CareInvite }
        let data = try await call("POST", "/register", body: Body(name: String(trimmed.prefix(80)), deviceName: deviceName, appVersion: Self.appVersion), authorized: false)
        let response = try Self.decoder.decode(Response.self, from: data)
        adopt(token: response.deviceToken, deviceId: response.deviceId, personName: response.person.name)
        store(invite: response.invite)
        return response.invite
    }

    /// A fresh family invite (for example to add a second family member).
    @discardableResult
    func createInvite() async throws -> CareInvite {
        let data = try await call("POST", "/invites", body: Optional<String>.none)
        let value = try Self.decoder.decode(CareInvite.self, from: data)
        store(invite: value)
        return value
    }

    private func store(invite value: CareInvite) {
        invite = value
        defaults.set(try? Self.encoder.encode(value), forKey: Keys.invite)
    }

    private func adopt(token: String, deviceId: String, personName: String) {
        secrets.write(token)
        let value = CarePairing(deviceId: deviceId, personName: personName)
        defaults.set(try? JSONEncoder().encode(value), forKey: Keys.pairing)
        pairing = value
        lastError = nil
        start()
    }

    // MARK: Config (M5)

    /// Fetches contacts, preferences and the care team set by the family.
    @discardableResult
    func refreshConfig() async -> CareConfig? {
        guard isPaired else { return nil }
        do {
            let data = try await call("GET", "/config", body: Optional<String>.none)
            let config = try Self.decoder.decode(CareConfig.self, from: data)
            if let team = config.careTeam {
                careTeam = team
                defaults.set(try? Self.encoder.encode(team), forKey: Keys.team)
            }
            onConfig?(config)
            return config
        } catch { note(error); return nil }
    }

    // MARK: Hosted assistant (M4)

    /// Plans with the hosted assistant. Returns raw ActionPlan JSON.
    func hostedPlan(request: String, context: String) async throws -> Data {
        struct Body: Encodable { let request: String; let context: String }
        return try await call("POST", "/assist/plan", body: Body(request: String(request.prefix(2000)), context: String(context.suffix(4000))), timeout: 45)
    }

    func hostedSummary(transcript: String) async throws -> String {
        struct Body: Encodable { let transcript: String }
        struct Reply: Decodable { let summary: String }
        let data = try await call("POST", "/assist/summarize", body: Body(transcript: transcript), timeout: 60)
        return try Self.decoder.decode(Reply.self, from: data).summary
    }

    func unpair() {
        stop()
        secrets.write(nil)
        defaults.removeObject(forKey: Keys.pairing)
        defaults.removeObject(forKey: Keys.outbox)
        defaults.removeObject(forKey: Keys.invite)
        defaults.removeObject(forKey: Keys.team)
        outbox = []
        invite = nil
        careTeam = []
        pairing = nil
        onUnpair?()
        openAlertId = nil
        replies = []
    }

    // MARK: Lifecycle

    /// Heartbeat every 5 minutes; flushes any queued recap events each time.
    func start() {
        guard isPaired, heartbeatTask == nil else { return }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.heartbeat()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    func stop() {
        heartbeatTask?.cancel(); heartbeatTask = nil
        replyTask?.cancel(); replyTask = nil
    }

    func heartbeat() async {
        guard isPaired else { return }
        struct Body: Encodable { let appVersion: String; let wifiName: String? }
        do {
            _ = try await call("POST", "/heartbeat", body: Body(appVersion: Self.appVersion, wifiName: await wifiName()))
            await flush()
            await refreshConfig()
        } catch { note(error) }
    }

    // MARK: Recap

    /// Queues a recap event and sends it when the network allows. Never throws.
    func record(_ event: CareActivityEvent) {
        guard isPaired else { return }
        var event = event
        event.title = String(event.title.prefix(200))
        event.detail = event.detail.map { String($0.prefix(2000)) }
        outbox.append(event)
        if outbox.count > Self.outboxLimit { outbox.removeFirst(outbox.count - Self.outboxLimit) }
        persistOutbox()
        Task { await flush() }
    }

    func flush() async {
        guard isPaired, !flushing, !outbox.isEmpty else { return }
        flushing = true
        defer { flushing = false }
        while !outbox.isEmpty {
            let batch = Array(outbox.prefix(50))
            struct Body: Encodable { let events: [CareActivityEvent] }
            do {
                _ = try await call("POST", "/activity", body: Body(events: batch))
            } catch let error as CareLinkError where error.isPermanent {
                note(error) // A malformed batch would block the queue forever; drop it.
            } catch {
                note(error); return
            }
            outbox.removeFirst(min(batch.count, outbox.count))
            persistOutbox()
        }
    }

    var pendingEventCount: Int { outbox.count }

    // MARK: Alerts

    /// Notifies the caregiver. Returns the alert id, or nil if not paired / offline.
    @discardableResult
    func raiseAlert(_ kind: CareAlertKind, title: String, detail: String) async -> String? {
        guard isPaired else { return nil }
        struct Body: Encodable { let kind: CareAlertKind; let title: String; let detail: String }
        struct Response: Decodable { let id: String }
        do {
            let data = try await call("POST", "/alerts", body: Body(kind: kind, title: String(title.prefix(200)), detail: String(detail.prefix(4000))))
            let id = try Self.decoder.decode(Response.self, from: data).id
            if kind == .helpRequest {
                openAlertId = id
                replies = []
                lastReplyAt = nil
                watchReplies(id)
            }
            return id
        } catch { note(error); return nil }
    }

    /// Adds an assistant update to the open help request's conversation.
    func postUpdate(_ body: String) async {
        guard isPaired, let id = openAlertId else { return }
        struct Body: Encodable { let body: String; let author = "assistant"; let authorName = "Family IT" }
        do { _ = try await call("POST", "/alerts/\(id)/replies", body: Body(body: String(body.prefix(2000)))) }
        catch { note(error) }
    }

    func dismissReplies() {
        replyTask?.cancel(); replyTask = nil
        openAlertId = nil
        replies = []
    }

    /// Polls caregiver replies every 15 s while the alert stays open, for up to 2 hours.
    private func watchReplies(_ id: String) {
        replyTask?.cancel()
        replyTask = Task { [weak self] in
            let deadline = Date().addingTimeInterval(7200)
            while !Task.isCancelled, Date() < deadline {
                guard let self, await self.pollReplies(id) else { return }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// Returns false when the alert is resolved or gone.
    func pollReplies(_ id: String) async -> Bool {
        struct Response: Decodable { let status: String; let replies: [CareReply] }
        var path = "/alerts/\(id)/replies"
        if let lastReplyAt { path += "?since=\(Self.iso.string(from: lastReplyAt).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")" }
        do {
            let data = try await call("GET", path, body: Optional<String>.none)
            let response = try Self.decoder.decode(Response.self, from: data)
            guard openAlertId == id else { return false }
            let known = Set(replies.map(\.id))
            let fresh = response.replies.filter { !known.contains($0.id) }
            replies += fresh
            if let last = fresh.last { lastReplyAt = last.at }
            fresh.filter(\.isFromCaregiver).forEach { onCaregiverReply?($0) }
            if response.status == "resolved" { openAlertId = nil; return false }
            return true
        } catch let error as CareLinkError where error.status == 404 || error.isUnauthorized {
            openAlertId = nil; return false
        } catch { note(error); return true }
    }

    // MARK: HTTP

    private func call<B: Encodable>(_ method: String, _ path: String, body: B?, authorized: Bool = true, timeout: TimeInterval = 20) async throws -> Data {
        guard let url = URL(string: baseURL.absoluteString + path) else { throw CareLinkError(status: 0, message: "Bad URL") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if authorized {
            guard let token = secrets.read() else { throw CareLinkError(status: 401, message: "Not connected to family.") }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, status) = try await transport.send(request)
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(CareFailureBody.self, from: data).error) ?? "The family connection is unavailable (\(status))."
            let error = CareLinkError(status: status, message: message)
            // Revoked by the caregiver: go back to the pairing screen.
            if authorized, error.isUnauthorized { unpair(); lastError = "This Mac was disconnected from your family. Enter a new code to reconnect." }
            throw error
        }
        return data
    }

    private func note(_ error: Error) {
        if let error = error as? CareLinkError, error.isUnauthorized { return }
        lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func persistOutbox() {
        defaults.set(try? Self.encoder.encode(outbox), forKey: Keys.outbox)
    }

    nonisolated static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer(); try c.encode(iso.string(from: date))
        }
        return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            if let date = iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw) { return date }
            // Postgres timestamps: "2026-12-01 18:04:00.123+00" or with T and microseconds.
            let normalized = raw.replacingOccurrences(of: " ", with: "T")
                .replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"([+-]\d{2})$"#, with: "$1:00", options: .regularExpression)
            if let date = iso.date(from: normalized) ?? ISO8601DateFormatter().date(from: normalized) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(raw)"))
        }
        return d
    }
}
