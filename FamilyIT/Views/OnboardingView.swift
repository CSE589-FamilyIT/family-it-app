import AppKit
import SwiftUI

/// First run after download: one question per screen, read aloud, always skippable.
struct OnboardingView: View {
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    @ObservedObject var store: OnboardingStore
    @AppStorage("largerText") private var largerText = false
    @State private var name = ""
    @State private var working = false
    @State private var message: String?
    @State private var aiStatus: String?
    @State private var startAtLogin = true
    @StateObject private var talk = TalkTest()

    private var flow: OnboardingFlow { store.flow }
    private var careLink: CareLink { assistant.careLink }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    Spacer(minLength: 16)
                    screen
                    if let message {
                        Text(message).font(.callout).foregroundStyle(FamilyITColors.accent)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
                .padding(.horizontal, 32)
            }
            footer
        }
        .onAppear { name = flow.personName; announce() }
        .onChange(of: flow.step) { _, _ in message = nil; announce() }
    }

    // MARK: Screens

    @ViewBuilder private var screen: some View {
        switch flow.step {
        case .welcome:
            title("Welcome to Family IT")
            paragraph("I help with your computer. Just say or type what you need, like “Open my email” or “Check my Wi-Fi.”")
            primary("Let’s get started") { store.flow.start() }
        case .name:
            title("What should I call you?")
            ReplyComposer(text: $name, placeholder: "Your first name", actionLabel: "Continue",
                          disabled: name.trimmingCharacters(in: .whitespaces).isEmpty) { store.flow.setName(name) }
            primary("Continue") { store.flow.setName(name) }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        case .family:
            title("Is someone in your family helping you set up Family IT?")
            paragraph("If they connect, they’ll be told when you ask for help, and can see what Family IT did for you.")
            VStack(spacing: 12) {
                choice("Yes, I have a code", symbol: "number", detail: "They gave you a 6-letter code") { store.flow.choose(.haveCode) }
                choice("No, I’m setting it up myself", symbol: "person.badge.plus", detail: "I’ll give you a code to share with family") { store.flow.choose(.selfSetup) }
                choice("Not now", symbol: "clock", detail: "You can connect later in Settings") { store.flow.choose(.later) }
            }
        case .enterCode:
            title("Enter the code from your family")
            paragraph("They can find it in the Family IT caregiver app under Connect a computer.")
            FamilyCodeEntry(initialCode: flow.pendingCode ?? "") { store.flow.familyConnected() }
        case .inviteFamily:
            inviteScreen
        case .talkTest:
            title("Let’s check that I can hear you")
            paragraph("Choose Start talking and say “Hello”. If you’d rather type, that always works too.")
            Button { talk.toggle() } label: {
                Label(talk.listening ? "Stop" : "Start talking", systemImage: talk.listening ? "stop.fill" : "mic.fill")
            }.buttonStyle(PrimaryActionButtonStyle())
            if !talk.heard.isEmpty { Text("I heard: “\(talk.heard)”").font(.title3) }
            if let error = talk.error { Text(error).font(.callout).foregroundStyle(FamilyITColors.accent).multilineTextAlignment(.center) }
            secondary(talk.heard.isEmpty ? "Skip, I’ll type" : "That’s right, continue") { talk.stop(); store.flow.next() }
        case .aiSetup:
            title("Your assistant")
            if careLink.isPaired {
                paragraph("You’re connected to family, so the Family IT assistant is ready. It handles requests in your own words.")
            } else {
                paragraph("Common requests like opening apps, checking Wi-Fi, and texting family always work on this Mac. Connect to family any time to turn on the full assistant.")
                if let aiStatus { Text(aiStatus).font(.callout).foregroundStyle(FamilyITColors.muted).textSelection(.enabled) }
            }
            primary("Continue") { store.flow.next() }
        case .tryIt:
            title(flow.personName.isEmpty ? "You’re all set" : "You’re all set, \(flow.personName)")
            paragraph("Try one now, or choose Finish.")
            VStack(spacing: 10) {
                secondary("Open Safari") { finish(then: "Open Safari") }
                secondary("Check my Wi-Fi") { finish(then: "Check if I am connected to Wi-Fi") }
            }
            Toggle("Start Family IT when I log in", isOn: $startAtLogin).toggleStyle(.switch).font(.title3)
            primary("Finish") { finish(then: nil) }
        case .done:
            EmptyView()
        }
    }

    @ViewBuilder private var inviteScreen: some View {
        if let invite = careLink.invite, careLink.isPaired {
            title("Share this code with your family")
            Text(invite.code.map(String.init).joined(separator: " "))
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .textSelection(.enabled).accessibilityLabel("Code \(invite.code.map(String.init).joined(separator: " "))")
            paragraph("They install the Family IT caregiver app and enter it. It works until \(invite.expiresAt.formatted(date: .abbreviated, time: .omitted)).")
            HStack(spacing: 10) {
                secondary("Send in Messages") { share(invite.shareText) }
                secondary("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(invite.shareText, forType: .string)
                    message = "Copied. You can paste it into an email or message."
                }
            }
            primary("Continue") { store.flow.familyConnected() }
        } else {
            title("Set up Family IT for \(flow.personName.isEmpty ? "yourself" : flow.personName)")
            paragraph("I’ll make a code you can send to a family member. When they enter it, they’ll be connected to this Mac.")
            primary(working ? "Setting up…" : "Make my code") {
                working = true
                Task {
                    defer { working = false }
                    do { try await careLink.register(name: flow.personName) }
                    catch { message = (error as? LocalizedError)?.errorDescription ?? "Couldn’t reach Family IT. Check your internet and try again." }
                }
            }.disabled(working)
            secondary("Skip for now") { store.flow.choose(.later) }
        }
    }

    // MARK: Pieces

    private var footer: some View {
        HStack {
            if ![.welcome, .done].contains(flow.step) {
                Button("Back") { talk.stop(); store.flow.back() }.buttonStyle(.borderless)
            }
            Spacer()
            Text("Step \(flow.progress.current) of \(flow.progress.total)").font(.callout).foregroundStyle(FamilyITColors.muted)
            Spacer()
            Button("Skip setup") { talk.stop(); store.flow.finish() }.buttonStyle(.borderless)
                .help("You can change everything later in Settings")
        }
        .font(.body.weight(.medium)).foregroundStyle(FamilyITColors.brand)
        .padding(.horizontal, 24).padding(.vertical, 14)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: largerText ? 38 : 32, weight: .medium)).tracking(-0.8)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
    private func paragraph(_ text: String) -> some View {
        Text(text).font(.title3).foregroundStyle(FamilyITColors.muted)
            .multilineTextAlignment(.center).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }
    private func primary(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action).buttonStyle(PrimaryActionButtonStyle())
    }
    private func secondary(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action).buttonStyle(SecondaryActionButtonStyle())
    }
    private func choice(_ label: String, symbol: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.title2).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.title3.weight(.semibold))
                    Text(detail).font(.callout).foregroundStyle(FamilyITColors.muted)
                }
                Spacer()
                Image(systemName: "chevron.right")
            }
            .padding(18).frame(maxWidth: .infinity)
            .familyGlass(radius: 20, tint: FamilyITColors.brand.opacity(0.04))
        }
        .buttonStyle(.plain).foregroundStyle(FamilyITColors.brand)
    }

    private func announce() {
        let text: String
        switch flow.step {
        case .welcome: text = "Welcome to Family IT. I help with your computer."
        case .name: text = "What should I call you?"
        case .family: text = "Is someone in your family helping you set up Family IT?"
        case .enterCode: text = "Enter the code from your family."
        case .inviteFamily: text = "I’ll make a code you can send to your family."
        case .talkTest: text = "Let’s check that I can hear you."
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
        VStack(spacing: 14) {
            TextField("Code", text: $code)
                .textFieldStyle(.plain).font(.system(size: 34, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .padding(14).familyGlass(radius: 20, interactive: false)
                .frame(maxWidth: 320)
                .onSubmit(connect)
                .accessibilityLabel("Connection code")
            Button(working ? "Connecting…" : "Connect", action: connect)
                .buttonStyle(PrimaryActionButtonStyle()).disabled(!valid || working)
            if let error { Text(error).font(.callout).foregroundStyle(FamilyITColors.accent).multilineTextAlignment(.center) }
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

    func toggle() { listening ? stop() : start() }

    func start() {
        error = nil; heard = ""; listening = true
        Task {
            await recognition.start(onPartialResult: { [weak self] in self?.heard = $0 },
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
