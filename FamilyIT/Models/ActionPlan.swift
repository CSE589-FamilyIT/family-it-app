import Foundation

nonisolated enum MeetingLink {
    static func isMeeting(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return false }
        return ((host == "zoom.us" || host.hasSuffix(".zoom.us")) && (url.path.hasPrefix("/j/") || url.path.hasPrefix("/my/"))) ||
            (host == "meet.google.com" && url.path.count > 2) || (host == "teams.microsoft.com" && url.path.contains("meetup-join"))
    }
}

nonisolated struct ActionPlan: Codable, Equatable, Sendable {
    var reply: String
    var actions: [ComputerAction]

    func validated() throws -> Self {
        guard reply.count <= 2000, actions.count <= 8 else { throw GuidanceError.invalidResponse }
        for action in actions { _ = try action.validated() }
        return self
    }

    static func decode(_ data: Data) throws -> Self {
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["reply", "actions"],
              let actions = object["actions"] as? [[String: Any]],
              actions.allSatisfy({ Set($0.keys).isSubset(of: ["type", "application", "element", "text", "requiresConfirmation"]) }) else {
            throw GuidanceError.invalidResponse
        }
        // Clear fields an action doesn't use; every field that's kept is still validated below.
        object["actions"] = actions.map { action -> [String: Any] in
            guard let type = action["type"] as? String, let used = ComputerAction.usedFields[type] else { return action }
            var cleaned = action
            for key in ["application", "element", "text"] where !used.contains(key) { cleaned[key] = NSNull() }
            return cleaned
        }
        do { return try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: object)).validated() }
        catch { throw GuidanceError.invalidResponse }
    }
}

/// Conservative grammar: complete commands run locally; unfamiliar wording goes to the planner.
nonisolated enum ActionRouter {
    static func route(_ request: String) -> ActionPlan? {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        func plan(_ actions: [ComputerAction]) -> ActionPlan { .init(reply: "", actions: actions) }
        if lower.range(of: #"^(?:(?:can|could|would) you (?:please )?|please )?(?:don't|do not|never)\s"#, options: .regularExpression) != nil {
            return .init(reply: "Okay, I won’t take that action.", actions: [])
        }
        // Message content is opaque. Never split it into additional commands or open links from it.
        if let match = captures(#"^(?:(?:can|could|would) you (?:please )?|please )?(?:(?:open messages and )?)(text|message|tell|send a message to|draft (?:a message|a text) to|write (?:a message|a text) to)\s+(.+?)(?:\s+(?:that|saying|say)\s+|\s*:\s*)(.+)$"#, text), match.count == 3 {
            let draft = match[0].lowercased().hasPrefix("draft") || match[0].lowercased().hasPrefix("write")
            return plan([.init(type: draft ? .draftMessage : .sendMessage, application: match[1], text: match[2])])
        }
        if let match = captures(#"^(?:(?:can|could) you (?:please )?|please )?(?:send|text|share) (?:the |my )?(?:meeting |visit )?(?:notes|summary) to (.+?)[.!?]*$"#, text) {
            return plan([.init(type: .shareSummary, application: match[0])])
        }
        if lower.range(of: #"\b(stop|finish|end)\b.*\b(recording|taking notes|meeting notes)\b"#, options: .regularExpression) != nil ||
            ["stop recording", "stop taking notes", "finish my notes", "the meeting is over"].contains(lower) {
            return plan([.init(type: .stopRecording)])
        }
        // Notes for any conversation: "take notes", "record this call", "transcribe my visit with Dr. Patel".
        // Not "start a call with Mom" (that's a call, not notes). "Start a meeting then take notes" is two steps.
        if !lower.contains(" then "), lower.range(of: #"\b(take|start|keep|begin)\b.*\bnotes\b"#, options: .regularExpression) != nil ||
            lower.range(of: #"\b(record|transcribe)\b.*\b(meeting|call|conversation|visit|appointment|this|talk|chat)\b"#, options: .regularExpression) != nil {
            let with = captures(#"\bwith\s+(?:my\s+)?(.+?)(?:\s+(?:please|now|for me))?[.!?]*$"#, text)?.first
            let label = with.flatMap { ComputerAction.isSafeText($0, maximum: 60) ? $0 : nil }
            return plan([.init(type: .startRecording, element: label)])
        }
        if let note = captures(#"^(?:(?:can|could) you |please )?(?:create|make|write|save) (?:a )?note (?:called|named|titled) (.+?) (?:saying|with|:)\s*(.+)$"#, text) {
            return plan([.init(type: .createNote, element: note[0], text: note[1])])
        }
        // Task text is opaque like message content: never split it into more commands.
        if let task = captures(#"^(?:mamo,? )?(?:(?:can|could|would) you (?:please )?|please )?(?:use (?:the|my) (?:computer|mac|screen)|take over(?: the (?:computer|mouse|screen))?) (?:and |to )?(.+?)[.!?]*$"#, text) {
            return plan([.init(type: .useComputer, text: task[0])])
        }
        // Only split explicit sequencing outside message/note content.
        if let range = lower.range(of: " and then ") ?? lower.range(of: " then ") {
            let offset = lower.distance(from: lower.startIndex, to: range.lowerBound)
            let end = lower.distance(from: lower.startIndex, to: range.upperBound)
            if let first = route(String(text.prefix(offset))), let second = route(String(text.dropFirst(end))),
               first.actions.count + second.actions.count <= 8 {
                return plan(first.actions + second.actions)
            }
            return nil
        }
        // The person's own Zoom meeting and microphone. Exact phrasings only; anything looser goes to the planner.
        let command = lower.replacingOccurrences(of: #"^(?:mamo,? )?(?:(?:can|could|would) you (?:please )?|please )?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
        if command.range(of: #"^start (?:a |the |my )?(?:new )?(?:zoom )?(?:meeting|call)(?: (?:in|on) zoom)?$"#, options: .regularExpression) != nil,
           command.contains("meeting") || command.contains("zoom") {
            return plan([.init(type: .startZoomMeeting)])
        }
        if let mic = captures(#"^(mute|unmute) (?:me|myself|my (?:zoom )?(?:microphone|mic)|zoom)(?: (?:in|on) zoom)?$"#, command) {
            return plan([.init(type: mic[0] == "mute" ? .muteZoomMicrophone : .unmuteZoomMicrophone)])
        }
        if lower.range(of: #"\b(join|open|find)\b.*\b(meeting|appointment|invite|invitation)\b"#, options: .regularExpression) != nil,
           !lower.contains("http") { return plan([.init(type: .findMeeting)]) }
        if WiFiIntent.matches(text), lower.range(of: #"\b(check|connected|ready|status)\b"#, options: .regularExpression) != nil {
            return plan([.init(type: .checkWiFi)])
        }
        for setting in ComputerAction.settings where lower.contains(setting.lowercased()) && lower.contains("settings") {
            return plan([.init(type: .openSettings, element: setting)])
        }
        // Web searches: "open Chrome and search up the latest news", "search the weather using my Safari",
        // "google…". The browser is pulled out wherever it's mentioned, so it never ends up in the query.
        if let search = WebSearch.parse(text) {
            return plan([.init(type: .searchWeb, application: search.browser, text: search.query)])
        }
        if let match = captures(#"^(?:(?:can|could|would) you (?:please )?|please )?(?:open|launch|start|open up)\s+(.+?)(?: for me| please)?[.!?]*$"#, text) {
            let target = match[0]
            if target.hasPrefix("https://") || target.hasPrefix("http://") {
                let action = ComputerAction(type: .openURL, text: target)
                return (try? action.validated()) == nil ? nil : plan([action])
            }
            guard !target.lowercased().contains(" and "), target.count <= 80 else { return nil }
            return plan([.init(type: .openApplication, application: target)])
        }
        if let url = URL(string: text), ["https", "http"].contains(url.scheme ?? "") {
            return plan([.init(type: .openURL, text: text)])
        }
        return nil
    }

    static func authorizesSending(_ request: String) -> Bool {
        let lower = request.lowercased().replacingOccurrences(of: "’", with: "'")
        if let plan = route(request), plan.actions.contains(where: { $0.type == .sendMessage || $0.type == .shareSummary }) {
            return true
        }
        guard !lower.contains("don't"), !lower.contains("do not"), !lower.contains("draft"), !lower.contains("write a message"),
              !["how ", "what ", "why ", "when ", "should "].contains(where: lower.hasPrefix) else { return false }
        return lower.range(of: #"\b(send|text|message|tell|share)\b"#, options: .regularExpression) != nil
    }

    private static func captures(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } }
    }
}


/// Understands spoken web searches and turns them into a clean query plus an optional browser.
nonisolated enum WebSearch {
    static let browserPattern = #"(safari|google chrome|chrome|firefox|mozilla firefox|microsoft edge|edge|arc|brave)"#

    /// nil when `text` isn't clearly a web search ("search my photos for…" goes to the planner).
    static func parse(_ text: String) -> (query: String, browser: String?)? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var browser: String?
        func take(_ pattern: String) -> Bool {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let range = Range(match.range, in: rest) else { return false }
            if match.numberOfRanges > 1, let name = Range(match.range(at: 1), in: rest) { browser = String(rest[name]) }
            rest.replaceSubrange(range, with: " ")
            return true
        }
        // "open (my) Chrome and (then)…" at the start, or "in / on / using / with (my / the) Chrome" anywhere.
        _ = take(#"^(?:(?:can|could|would) you (?:please )?|please )?(?:open|launch|start|go to|use)\s+(?:up\s+)?(?:my\s+|the\s+)?"# + browserPattern + #"\s+(?:and|then|to)\s+(?:then\s+)?"#)
        _ = take(#"\s+(?:in|on|using|with|via|through)\s+(?:my\s+|the\s+)?"# + browserPattern + #"(?:\s+browser)?\b"#)
        rest = rest.trimmingCharacters(in: .whitespaces)
        let lead = #"^(?:(?:can|could|would) you (?:please )?|please )?"#
        let explicit = #"(?:search(?: up| for| the web for| online for| google for| the internet for)?|look up(?: online)?|google|find)\s+"#
        guard let range = rest.range(of: lead + explicit, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let verb = rest[range].lowercased()
        var query = String(rest[range.upperBound...])
        // Tidy the query: no "for me", "please", "online", trailing punctuation, or a leading "up"/"about".
        for pattern in [#"[.!?]+$"#, #"(?i)^(?:up|for|about)\s+"#, #"(?i)\s+(?:for me|please|now|online|on the internet|on google)\s*$"#, #"[.!?,]+$"#] {
            query = query.replacingOccurrences(of: pattern, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        }
        guard !query.isEmpty, query.count <= 200 else { return nil }
        // Without a browser, only clear web searches count: "search the web for…", "google…", news, weather.
        let clearlyWeb = browser != nil || verb.contains("web") || verb.contains("online") || verb.contains("internet")
            || verb.contains("google") || query.range(of: #"(?i)\b(news|headlines|weather|forecast|score|scores)\b"#, options: .regularExpression) != nil
        guard clearlyWeb else { return nil }
        // "search for my photos" / "find my glasses" are about this Mac, not the web.
        if browser == nil, query.range(of: #"(?i)^(my|the)\s+(photos?|pictures?|files?|documents?|notes?|emails?|messages?|glasses|keys)\b"#, options: .regularExpression) != nil {
            return nil
        }
        return (query, browser)
    }

    /// News searches open Google's News tab; everything else regular results.
    static func url(for query: String) -> URL? {
        var components = URLComponents(string: "https://www.google.com/search")
        var items = [URLQueryItem(name: "q", value: query)]
        if query.range(of: #"(?i)\b(news|headlines)\b"#, options: .regularExpression) != nil { items.append(URLQueryItem(name: "tbm", value: "nws")) }
        components?.queryItems = items
        return components?.url
    }
}
