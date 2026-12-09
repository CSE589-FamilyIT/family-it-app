import Foundation

/// What Mamo says and does when no AI assistant is reachable: no internet and no on-device model,
/// or nothing signed in. Never a dead end: it says what still works and offers to get back online.
nonisolated enum OfflineHelp {
    static let whatStillWorks = "I can still open apps, open settings, check your Wi-Fi, take meeting notes and write notes. Try saying “Open Mail” or “Check my Wi-Fi”."

    static func plan(for request: String, online: Bool) -> ActionPlan {
        if !online {
            if InternetIntent.needsInternet(request) {
                return .init(reply: "Your Mac isn’t connected to the internet right now, so I can’t do that yet. Say “Help me get online” and I’ll walk you through it.", actions: [])
            }
            return .init(reply: "Your Mac isn’t connected to the internet, so I can only do simple things right now. \(whatStillWorks) Or say “Help me get online”.", actions: [])
        }
        return .init(reply: "I couldn’t reach my full assistant just now. \(whatStillWorks)", actions: [])
    }
}

/// Requests about the internet connection as a whole (not a specific Wi-Fi network).
nonisolated enum InternetIntent {
    /// "Help me get online", "my internet isn't working", "I'm offline", "connect to the internet".
    /// Not questions that merely mention it ("what can you do without internet?").
    static func isRequest(_ text: String) -> Bool {
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has(#"\bwithout (the )?(internet|wi-?fi|connection)\b"#) { return false }
        if has(#"\b(i'm|i am|it's|it is|we're|mac is|computer is)\s+offline\b"#) || has(#"^offline\b"#) { return true }
        if has(#"\b(no|lost( my)?|lose|losing|bad|dropped)\s+(the\s+)?(internet|connection|signal)\b"#) { return true }
        return has(#"\b(internet|online)\b"#)
            && has(#"\b(get|getting|go|going|connect|connected|connecting|fix|check|work|works|working|broken|down|help|back|test|slow|reach)\b"#)
    }

    /// Things that obviously need the internet: web, email, video calls, messages, app updates.
    static func needsInternet(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.range(of: #"\b(web|website|google|search|email|e-mail|zoom|facetime|video call|meeting|youtube|news|weather|update|download|http)\b"#,
                           options: .regularExpression) != nil
            // Texting, not "make the text bigger".
            || lower.range(of: #"\b(text|message|send)\s+(a\s+)?(my|me|him|her|them|to|message|text)\b"#, options: .regularExpression) != nil
    }
}

/// Step-by-step help when the Mac is on Wi-Fi but the internet isn't working. Pure text; the
/// view model decides which step to show from what the Mac can see.
nonisolated enum InternetHelp {
    enum Situation: Equatable {
        case online(network: String?)
        case wifiOff
        case wifiDisconnected
        /// Joined a Wi-Fi network, but no internet gets through.
        case noInternet(network: String?)
    }

    static func situation(wifi: WiFiStatus, internetWorks: Bool) -> Situation {
        switch wifi.state {
        case .disabled: return .wifiOff
        case .disconnected: return internetWorks ? .online(network: nil) : .wifiDisconnected
        case .connected: return internetWorks ? .online(network: wifi.networkName) : .noInternet(network: wifi.networkName)
        // macOS can hide the network name; trust the internet check.
        case .unavailable: return internetWorks ? .online(network: nil) : .noInternet(network: nil)
        }
    }

    static func turn(for situation: Situation) -> AssistantTurn {
        switch situation {
        case .online(let network):
            let on = network.map { " on “\($0)”" } ?? ""
            return .init(text: "Good news: you’re connected to the internet\(on). Everything should work now.", kind: .completion)
        case .wifiOff:
            return .init(text: "Wi-Fi is turned off. I’m opening Wi-Fi settings. Click the Wi-Fi switch so it turns blue, then pick your home network. When you’re done, say “Check my internet”.", kind: .instruction)
        case .wifiDisconnected:
            return .init(text: "Your Mac isn’t on a Wi-Fi network right now. Let’s join one.", kind: .instruction)
        case .noInternet(let network):
            let joined = network.map { "You’re on the Wi-Fi network “\($0)”" } ?? "Your Wi-Fi looks connected"
            return .init(text: """
                \(joined), but the internet isn’t coming through. Let’s restart your internet box, the router:
                1. Find the box with blinking lights, usually near the TV or where the internet cable comes in.
                2. Unplug its power cord. Count slowly to 30.
                3. Plug it back in. Wait about 2 minutes until the lights stop flashing.
                Then say “Check my internet” and I’ll look again. If it still doesn’t work, the internet company may have a problem. Their phone number is often on a sticker on the box.
                """, kind: .instruction)
        }
    }
}
