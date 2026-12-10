import AppKit
import SwiftUI

/// First run after download: one question per screen, read aloud, always skippable.
struct OnboardingView: View {
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    @ObservedObject var store: OnboardingStore
    @State private var name = ""
    @State private var working = false
    @State private var message: String?
    @State private var aiStatus: String?
    @State private var startAtLogin = true
    @StateObject private var talk = TalkTest()
    @ObservedObject private var permissions = PermissionManager.shared

    private var flow: OnboardingFlow { store.flow }
    private var careLink: CareLink { assistant.careLink }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    screen
                    if let message {
                        Text(message).font(MamoType.caption).foregroundStyle(MamoColors.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            footer
        }
        .onAppear { name = flow.personName; announce() }
        .onChange(of: flow.step) { _, _ in message = nil; announce() }
    }

    // MARK: Screens

    @ViewBuilder private var screen: some View {
        switch flow.step {
        case .welcome:
            MamoLogoMark(size: 72).padding(.top, 8)
            title("Welcome to Mamo")
            paragraph("I help with your computer. Just say what you need, like “Open my email” or “Check my Wi-Fi.”")
            primary("Let’s get started") { store.flow.start() }
        case .name:
            title("What should I call you?")
            TextField("Your first name", text: $name)
                .textFieldStyle(.plain).font(MamoType.body)
                .padding(.horizontal, 24).frame(height: 60)
                .background(.white, in: Capsule())
                .overlay { Capsule().strokeBorder(MamoColors.hairline, lineWidth: 2) }
                .focusEffectDisabled()
                .onSubmit { if !name.trimmingCharacters(in: .whitespaces).isEmpty { store.flow.setName(name) } }
                .accessibilityLabel("Your first name")
            primary("Continue") { store.flow.setName(name) }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        case .family:
            title("Is someone in your family helping you?")
            paragraph("They’ll hear when you ask for help.")
            VStack(spacing: 12) {
                choice("Yes, I have a code", symbol: "number", detail: "Enter it next") { store.flow.choose(.haveCode) }
                choice("I’m doing it myself", symbol: "person.badge.plus", detail: "Get a code to send them") { store.flow.choose(.selfSetup) }
                choice("Not now", symbol: "clock", detail: "Connect later in Settings") { store.flow.choose(.later) }
            }
        case .enterCode:
            title("Enter the code from your family")
            paragraph("They can find it in the Mamo caregiver app under Connect a computer.")
            FamilyCodeEntry(initialCode: flow.pendingCode ?? "") { store.flow.familyConnected() }
        case .inviteFamily:
            inviteScreen
        case .permissions:
            title("Let Mamo help you")
            paragraph("Mamo needs your OK for a few things. Choose Allow on each one. You can change these any time in Settings.")
            PermissionsChecklist()
            let missing = permissions.missingRequired
            if !missing.isEmpty {
                Text("Still needed: \(missing.joined(separator: ", ")). Mamo can’t hear you or help in other apps without them.")
                    .font(MamoType.caption).foregroundStyle(MamoColors.accent).fixedSize(horizontal: false, vertical: true)
            }
            primary(missing.isEmpty ? "Continue" : "Continue anyway", symbol: "arrow.right") { store.flow.next() }
        case .talkTest:
            title("Let’s check that I can hear you")
            paragraph("Choose Start talking and say “Hello”.")
            if permissions.microphone != .authorized || permissions.speech != .authorized {
                // Without these Mamo can never hear "Hello": offer the fix right here instead of a dead end.
                Text("Mamo needs Microphone and Speech Recognition to hear you.")
                    .font(MamoType.caption).foregroundStyle(MamoColors.accent).fixedSize(horizontal: false, vertical: true)
                secondary("Allow Microphone and Speech") {
                    Task { await permissions.requestMicrophone(); await permissions.requestSpeech() }
                }
            }
            primary(talk.listening ? "Stop" : "Start talking", symbol: talk.listening ? "stop.fill" : "mic.fill") { talk.toggle() }
            if !talk.heard.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("You").font(MamoType.captionBold)
                    Text("“\(talk.heard)”").font(MamoType.body).lineLimit(3)
                }
            }
            if talk.heardHello {
                Label("I heard you!", systemImage: "checkmark.circle.fill")
                    .font(MamoType.label).foregroundStyle(.green)
            } else if !talk.listening, !talk.heard.isEmpty {
                Text("That didn’t sound like “Hello”. Choose Start talking and try again.")
                    .font(MamoType.caption).foregroundStyle(MamoColors.accent).fixedSize(horizontal: false, vertical: true)
            }
            if let error = talk.error { Text(error).font(MamoType.caption).foregroundStyle(MamoColors.accent) }
            // Only moves on once Mamo has actually heard "Hello".
            secondary("Continue") { talk.stop(); store.flow.next() }
                .disabled(!talk.heardHello)
                .accessibilityHint(talk.heardHello ? "" : "Available after Mamo hears you say Hello")
        case .aiSetup:
            title("Your assistant")
            if careLink.isPaired {
                paragraph("You’re connected to family, so the Mamo assistant is ready. It handles requests in your own words.")
            } else {
                paragraph("Common requests like opening apps, checking Wi-Fi, and texting family always work on this Mac. Connect to family any time to turn on the full assistant.")
                if let aiStatus { Text(aiStatus).font(MamoType.caption).textSelection(.enabled) }
            }
            primary("Continue") { store.flow.next() }
        case .tryIt:
            title(flow.personName.isEmpty ? "You’re all set" : "You’re all set, \(flow.personName)")
            paragraph("Try one now, or choose Finish.")
            VStack(spacing: 12) {
                secondary("Open Safari") { finish(then: "Open Safari") }
                secondary("Check my Wi-Fi") { finish(then: "Check if I am connected to Wi-Fi") }
            }
            Toggle(isOn: $startAtLogin) { Text("Start Mamo when I log in").font(MamoType.body) }
                .toggleStyle(.switch).tint(MamoColors.coal).frame(minHeight: 48)
            primary("Finish") { finish(then: nil) }
        case .done:
            EmptyView()
        }
    }

    @ViewBuilder private var inviteScreen: some View {
        if let invite = careLink.invite, careLink.isPaired {
            title("Share this code with your family")
            // One line even for 8-character codes in the default 460pt window.
            Text(invite.code)
                .font(.system(size: 40, weight: .bold, design: .monospaced))
                .tracking(6).lineLimit(1).minimumScaleFactor(0.5)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 88)
                .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .textSelection(.enabled).accessibilityLabel("Code \(invite.code.map(String.init).joined(separator: " "))")
            paragraph("They install the Mamo caregiver app and enter it. It works until \(invite.expiresAt.formatted(date: .abbreviated, time: .omitted)).")
            HStack(spacing: 12) {
                secondary("Send in Messages") { share(invite.shareText) }
                secondary("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(invite.shareText, forType: .string)
                    message = "Copied. You can paste it into an email or message."
                }
            }
            primary("Continue") { store.flow.familyConnected() }
        } else {
            title("Set up Mamo for \(flow.personName.isEmpty ? "yourself" : flow.personName)")
            paragraph("I’ll make a code you can send to a family member. When they enter it, they’ll be connected to this Mac.")
            primary(working ? "Setting up…" : "Make my code") {
                working = true
                Task {
                    defer { working = false }
                    do { try await careLink.register(name: flow.personName) }
                    catch { message = (error as? LocalizedError)?.errorDescription ?? "Couldn’t reach Mamo. Check your internet and try again." }
                }
            }.disabled(working)
            secondary("Skip for now") { store.flow.choose(.later) }
        }
    }

    // MARK: Pieces

    /// Back · Step n of 6 · Skip setup, on a hairline-topped bar like the panel's bottom bar.
    private var footer: some View {
        ZStack {
            Text("Step \(flow.progress.current) of \(flow.progress.total)").font(MamoType.caption)
            HStack {
                if ![.welcome, .done].contains(flow.step) {
                    link("Back") { talk.stop(); store.flow.back() }
                }
                Spacer()
                link("Skip setup") { talk.stop(); store.flow.finish() }
                    .help("You can change everything later in Settings")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 64)
        .overlay(alignment: .top) { Rectangle().fill(MamoColors.hairline).frame(height: 1) }
    }

    private func link(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(MamoType.captionBold).underline().padding(.horizontal, 12).frame(minHeight: 48)
        }
        .buttonStyle(MamoFillButtonStyle(fill: .clear, pressed: MamoColors.hairline.opacity(0.5), shape: Capsule()))
    }

    private func title(_ text: String) -> some View {
        Text(text).font(MamoType.title).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
    private func paragraph(_ text: String) -> some View {
        Text(text).font(MamoType.body).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }
    /// Coal pill, 60 pt, full width.
    private func primary(_ label: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol { Image(systemName: symbol) }
                Text(label)
            }
            .font(MamoType.label)
            .frame(maxWidth: .infinity, minHeight: 60)
        }
        .buttonStyle(MamoFillButtonStyle(fill: MamoColors.coal, pressed: MamoColors.coalPressed, shape: Capsule(), foreground: .white))
    }
    /// White pill with a 2 pt coal outline, 60 pt, full width.
    private func secondary(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(MamoType.label).frame(maxWidth: .infinity, minHeight: 60).padding(.horizontal, 16)
        }
        .buttonStyle(MamoFillButtonStyle(fill: .white, pressed: MamoColors.sand, shape: Capsule(), border: MamoColors.coal))
    }
    /// White card with a yellow icon disc, like the panel's result rows.
    private func choice(_ label: String, symbol: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Circle().fill(MamoColors.yellow).frame(width: 44, height: 44)
                    .overlay { Image(systemName: symbol).font(.system(size: 18, weight: .bold)) }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(MamoType.label).fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(MamoType.caption).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 16, weight: .bold))
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 16).padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MamoFillButtonStyle(fill: .white, pressed: MamoColors.sand,
                                         shape: RoundedRectangle(cornerRadius: 24, style: .continuous)))
    }

    private func announce() {
        let text: String
        switch flow.step {
        case .welcome: text = "Welcome to Mamo. I help with your computer."
        case .name: text = "What should I call you?"
        case .family: text = "Is someone in your family helping you?"
        case .enterCode: text = "Enter the code from your family."
        case .inviteFamily: text = "I’ll make a code you can send to your family."
        case .permissions: text = "Mamo needs your OK for a few things. Choose Allow on each one."
        case .talkTest: text = "Let’s check that I can hear you. Choose Start talking and say Hello."
        case .aiSetup:
            text = "Your assistant."
            if !careLink.isPaired { Task { aiStatus = await ActionPlanner().diagnostics() } }
        case .tryIt: text = "You’re all set."
        case .done: return
        }
        assistant.say(text)
    }

    private func share(_ text: String) {
        if let service = NSSharingService(named: .composeMessage), service.canPerform(withItems: [text]) {
            service.perform(withItems: [text])
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            message = "Messages isn’t available, so I copied the invitation instead."
        }
    }

    private func finish(then request: String?) {
        if startAtLogin != LoginItem.isEnabled, !LoginItem.set(startAtLogin) {
            // Not fatal: unsigned development builds can't register a login item.
        }
        store.flow.finish()
        if let request { assistant.begin(problem: request) }
    }
}

/// Code entry used in onboarding, the mamo://pair sheet and Settings.
struct FamilyCodeEntry: View {
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    let initialCode: String
    let onConnected: () -> Void
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    private var valid: Bool { code.filter { $0.isLetter || $0.isNumber }.count >= 4 }

    var body: some View {
        VStack(spacing: 16) {
            TextField("Code", text: $code)
                .textFieldStyle(.plain).font(.system(size: 32, weight: .bold, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 72)
                .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(MamoColors.hairline, lineWidth: 2) }
                .focusEffectDisabled()
                .onSubmit(connect)
                .accessibilityLabel("Connection code")
            Button(action: connect) {
                Text(working ? "Connecting…" : "Connect").font(MamoType.label)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            .buttonStyle(MamoFillButtonStyle(fill: MamoColors.coal, pressed: MamoColors.coalPressed, shape: Capsule(), foreground: .white))
            .disabled(!valid || working)
            if let error { Text(error).font(MamoType.caption).foregroundStyle(MamoColors.accent) }
        }
        .onAppear { if code.isEmpty { code = initialCode } }
    }

    private func connect() {
        guard valid, !working else { return }
        working = true; error = nil
        Task {
            defer { working = false }
            do {
                try await assistant.careLink.pair(code: code)
                await assistant.careLink.refreshConfig()
                assistant.say("You’re connected to \(assistant.careLink.careTeam.first?.name ?? "your family").")
                onConnected()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn’t connect. Check your internet and try again."
            }
        }
    }
}

/// Small microphone check for onboarding.
@MainActor final class TalkTest: ObservableObject {
    @Published private(set) var heard = ""
    @Published private(set) var listening = false
    @Published private(set) var error: String?
    private let recognition = SpeechRecognitionService()

    /// The check passes only when Mamo actually heard a greeting.
    var heardHello: Bool { OnboardingFlow.isGreeting(heard) }

    func toggle() { listening ? stop() : start() }

    func start() {
        error = nil; heard = ""; listening = true
        Task {
            await recognition.start(onPartialResult: { [weak self] text in
                                        self?.heard = text
                                        // Heard it: stop listening right away so the person doesn't have to.
                                        if OnboardingFlow.isGreeting(text) { self?.stop() }
                                    },
                                    onAutomaticFinish: { [weak self] in self?.heard = $0; self?.listening = false },
                                    onError: { [weak self] in
                                        self?.listening = false
                                        self?.error = ($0 as? LocalizedError)?.errorDescription ?? "I couldn’t hear you. You can type instead."
                                    })
        }
    }

    func stop() {
        guard listening else { return }
        let text = recognition.stopAndReturnTranscript()
        if !text.isEmpty { heard = text }
        listening = false
    }
}
