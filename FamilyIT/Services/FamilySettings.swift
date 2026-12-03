import Foundation

/// Applies the contacts and assistant settings the family manages in the caregiver app (M5).
/// Values are cached in UserDefaults so they keep working offline.
nonisolated enum FamilySettings {
    static let contactsKey = "family.contacts"
    static let sendWithoutConfirmKey = "family.sendWithoutConfirm"
    static let allowMeetingNotesKey = "family.allowMeetingNotes"

    static func apply(_ config: CareConfig, to defaults: UserDefaults = .standard) {
        let contacts = config.contacts.filter { $0.preferredDestination != nil }
        defaults.set(try? JSONEncoder().encode(contacts), forKey: contactsKey)
        guard let prefs = config.preferences else { return }
        defaults.set(prefs.sendWithoutConfirm, forKey: sendWithoutConfirmKey)
        defaults.set(prefs.allowMeetingNotes, forKey: allowMeetingNotesKey)
        let folder = prefs.notesFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !folder.isEmpty { defaults.set(String(folder.prefix(80)), forKey: "notesFolder") }
        switch prefs.aiBackend {
        case "codex", "claude": defaults.set(prefs.aiBackend, forKey: "backend")
        default: defaults.set(Backend.auto.rawValue, forKey: "backend")
        }
    }

    /// Removes family-managed values when the Mac disconnects from family.
    static func clear(_ defaults: UserDefaults = .standard) {
        for key in [contactsKey, sendWithoutConfirmKey, allowMeetingNotesKey] { defaults.removeObject(forKey: key) }
    }

    static func contacts(_ defaults: UserDefaults = .standard) -> [CareConfig.Contact] {
        defaults.data(forKey: contactsKey).flatMap { try? JSONDecoder().decode([CareConfig.Contact].self, from: $0) } ?? []
    }

    /// Explicit "text Sam …" requests send immediately unless the family turned that off.
    static func sendsWithoutConfirmation(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: sendWithoutConfirmKey) as? Bool ?? true
    }

    /// Exact match on an alias ("my son"), name, first name or nickname of a family-managed contact.
    static func familyContact(matching query: String, defaults: UserDefaults = .standard) -> ContactChoice? {
        let key = ContactDirectory.normalize(query)
        guard !key.isEmpty else { return nil }
        let all = contacts(defaults)
        let exact = all.filter { contact in
            contact.aliases.map(ContactDirectory.normalize).contains(key)
                || ContactDirectory.normalize(contact.name) == key
                || contact.nickname.map(ContactDirectory.normalize) == key
        }
        let matches = exact.isEmpty
            ? all.filter { ContactDirectory.normalize($0.name).split(separator: " ").first.map(String.init) == key }
            : exact
        guard matches.count == 1, let contact = matches.first, let destination = contact.preferredDestination else { return nil }
        return ContactChoice(contactID: "family:\(contact.id)", name: contact.name, nickname: contact.nickname ?? "",
                             destination: destination.value, label: destination.label ?? destination.kind)
    }
}
