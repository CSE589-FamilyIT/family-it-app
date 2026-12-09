import SwiftUI
import AVFoundation
import Contacts
import ApplicationServices
import Combine

/// Polls permission state while a permissions screen is open; System Settings changes arrive without notification.
private let permissionPoll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

struct PreferencesView: View {
    @AppStorage("voiceEnabled") private var voiceEnabled = true
    @AppStorage("voiceIdentifier") private var voiceIdentifier = ""
    @AppStorage("voiceSpeed") private var speed = 0.42
    @AppStorage("voiceEngine") private var voiceEngine = SpeechSynthesizerService.Engine.natural.rawValue
    @AppStorage("naturalVoice") private var naturalVoice = NeuralVoiceService.defaultVoice
    @ObservedObject private var neural = NeuralVoiceService.shared
    @State private var preview = SpeechSynthesizerService()
    @AppStorage("largerText") private var largerText = false
    @AppStorage("backend") private var backend = Backend.auto.rawValue
    @AppStorage("notesFolder") private var notesFolder = "Mamo"
    @AppStorage(PushToTalkController.enabledKey) private var fnPushToTalk = true
    @StateObject private var contacts = ContactDirectory()
    @EnvironmentObject private var careLink: CareLink
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    @State private var pairingCode = ""
    @State private var pairing = false
    @State private var startAtLogin = LoginItem.isEnabled
    @State private var alias = "my son"
    @State private var search = ""
    @State private var detail = ""
    @State private var computerAccess = ComputerUseAccess.current
    @State private var claudeSignedIn: Bool?
    @ObservedObject private var memoryStore = MemoryStore.shared
    @AppStorage(VoiceAssistantViewModel.learningKey) private var memoryLearning = true
    @State private var confirmForgetAll = false
    var body: some View {
        Form {
            Section("Permissions") {
                PermissionsChecklist(compact: true)
            }
            Section("What Mamo remembers") {
                Text("Mamo remembers helpful things about you, like your doctor, your insurance or who calls on Sundays, so it doesn’t have to ask again. Say “Remember that…”, “Forget…”, or “What do you remember about me?”. Memories stay on this Mac; the ones that fit a request are sent with it to the assistant. Mamo never keeps passwords, codes or card numbers.")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Learn from our conversations", isOn: $memoryLearning)
                if memoryStore.memories.isEmpty {
                    Text("Nothing yet.").foregroundStyle(.secondary)
                } else {
                    ForEach(memoryStore.memories.reversed()) { memory in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: memory.source == .told ? "person.wave.2" : "sparkles")
                                .foregroundStyle(.secondary)
                                .help(memory.source == .told ? "You told Mamo" : "Mamo picked this up")
                            Text(MemoryIntent.secondPerson(memory.text))
                            Spacer()
                            Button { memoryStore.forget(memory.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Forget this")
                        }
                    }
                    Button("Forget everything", role: .destructive) { confirmForgetAll = true }
                        .confirmationDialog("Forget everything Mamo knows about you?", isPresented: $confirmForgetAll) {
                            Button("Forget everything", role: .destructive) { memoryStore.forgetAll() }
                        }
                }
            }
            Section("Let Mamo use the computer") {
                Text("Ask Mamo to do something on the screen, like “use the computer to check my insurance claim”, and it clicks, types and scrolls for you. If it needs a detail, it asks out loud; hold fn to answer. You type passwords and press any final pay or submit button yourself. Press Esc any time to stop. Screenshots go to Claude (Anthropic) while it works.")
                    .font(.callout).foregroundStyle(.secondary)
                permissionRow("Accessibility (mouse and keyboard)", granted: computerAccess.accessibility) {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    openPrivacyPane("Privacy_Accessibility")
                }
                permissionRow("Screen Recording (seeing the screen)", granted: computerAccess.screenRecording) {
                    CGRequestScreenCaptureAccess()
                    openPrivacyPane("Privacy_ScreenCapture")
                }
                HStack {
                    Label("Claude Code signed in on this Mac", systemImage: claudeSignedIn == true ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(claudeSignedIn == true ? .green : .secondary)
                    Spacer()
                    if claudeSignedIn == nil { ProgressView().controlSize(.small) }
                    else if claudeSignedIn == false { Text("Run “claude” in Terminal to sign in").font(.caption).foregroundStyle(.secondary) }
                }
                Button("Check again") { refreshComputerAccess() }
                if !computerAccess.screenRecording {
                    HStack {
                        Text("After turning on Screen Recording, reopen Mamo.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Reopen Mamo") { PermissionManager.relaunch() }
                    }
                }
            }
            .task { refreshComputerAccess() }
            .onReceive(permissionPoll) { _ in
                let now = ComputerUseAccess.current
                if now != computerAccess { computerAccess = now }
            }
            Section("Family connection") {
                if careLink.isPaired {
                    Label("Connected. Your family is told when you ask for help, and can see a recap of what Mamo did.", systemImage: "person.2.fill")
                    if careLink.careTeam.isEmpty {
                        Text("No one in your family has joined yet. Share an invite code below.").font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Family: " + careLink.careTeam.map { $0.relationship.isEmpty ? $0.name : "\($0.name) (\($0.relationship))" }.joined(separator: ", "))
                    }
                    if let invite = careLink.invite, invite.expiresAt > Date() {
                        HStack {
                            Text("Invite code: \(invite.code)").font(.title3.monospaced()).textSelection(.enabled)
                            Spacer()
                            Button("Copy invitation") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(invite.shareText, forType: .string)
                            }
                        }
                    }
                    Button("Invite a family member") {
                        Task {
                            do { try await careLink.createInvite(); detail = "Share the invite code with your family member." }
                            catch { detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                        }
                    }
                    if careLink.pendingEventCount > 0 {
                        Text("\(careLink.pendingEventCount) updates will be sent when the internet is back.").font(.callout).foregroundStyle(.secondary)
                    }
                    Button("Disconnect from family", role: .destructive) { careLink.unpair() }
                } else {
                    Text("Ask your family member to open the Mamo caregiver app and choose Connect a computer. Enter the 6-character code they see.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        TextField("Connection code", text: $pairingCode)
                            .textCase(.uppercase).font(.title3.monospaced())
                            .onSubmit(connect)
                        Button(pairing ? "Connecting…" : "Connect", action: connect)
                            .disabled(pairing || pairingCode.filter { $0.isLetter || $0.isNumber }.count < 4)
                    }
                }
                if let error = careLink.lastError { Text(error).font(.callout).foregroundStyle(.red) }
                if !careLink.isPaired {
                    Button("Run setup again") { assistant.onboarding.flow = OnboardingFlow() }
                }
            }
            Section("Startup and updates") {
                Toggle("Start Mamo when I log in", isOn: $startAtLogin)
                    .onChange(of: startAtLogin) { _, value in
                        if !LoginItem.set(value) { startAtLogin = LoginItem.isEnabled; detail = "macOS didn’t allow that. Check System Settings → General → Login Items." }
                    }
                if let update = assistant.updater.available {
                    HStack { Text("Version \(update.version) is available."); Spacer(); Button("Download", action: assistant.updater.install) }
                } else {
                    HStack {
                        Text("Version \(CareLink.appVersion)")
                        Spacer()
                        Button("Check for updates") { Task { await assistant.updater.check(); detail = assistant.updater.available == nil ? "You have the latest version." : "" } }
                    }
                }
            }
            Section("Reading and speech") {
                Toggle("Read responses aloud", isOn: $voiceEnabled)
                Picker("Voice", selection: $voiceEngine) {
                    Text("Natural (on this Mac)").tag(SpeechSynthesizerService.Engine.natural.rawValue)
                    Text("System voice").tag(SpeechSynthesizerService.Engine.system.rawValue)
                }
                .pickerStyle(.segmented)
                .onChange(of: voiceEngine) { _, value in
                    if value == SpeechSynthesizerService.Engine.natural.rawValue { neural.startIfInstalled() }
                }
                if voiceEngine == SpeechSynthesizerService.Engine.natural.rawValue {
                    Picker("Natural voice", selection: $naturalVoice) {
                        ForEach(NeuralVoiceService.voices) { voice in Text(voice.label).tag(voice.id) }
                    }
                    HStack {
                        Text(neural.statusText).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        switch neural.state {
                        case .notInstalled, .unavailable: Button("Download natural voice") { neural.install() }
                        case .installed: Button("Start") { neural.startIfInstalled() }
                        case .downloading, .starting: ProgressView().controlSize(.small)
                        case .ready: EmptyView()
                        }
                    }
                    Text("Uses the open Kokoro voice model. Speech is generated on this Mac; text is never sent anywhere. Until it is ready, the system voice is used.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("System voice", selection: $voiceIdentifier) {
                        Text("Best installed English voice").tag("")
                        ForEach(AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }, id: \.identifier) { voice in
                            Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                        }
                    }
                    Text("Tip: download a Premium voice in System Settings → Accessibility → Spoken Content → System Voice → Manage Voices.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack { Text("Speaking speed"); Slider(value: $speed, in: 0.25...0.55); Text(speed < 0.4 ? "Slower" : "Normal") }
                Button("Preview voice") {
                    preview.speak("Hi! I'm Mamo. Tell me what you need, and I'll take care of it, one step at a time.") {}
                }
                Toggle("Larger text", isOn: $largerText)
            }
            Section("Talk shortcut") {
                Toggle("Hold fn (🌐) to talk from any app", isOn: $fnPushToTalk)
                Text("Hold fn while you speak and let go to send. Tap fn once to keep listening hands-free, then press fn again to send. Mamo needs Accessibility permission to notice the fn key in other apps.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("If an emoji window or dictation appears when you press fn, set Keyboard → “Press 🌐 key to” → Do Nothing.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Open Accessibility settings") { PushToTalkController.openAccessibilitySettings() }
                    Button("Open Keyboard settings") { PushToTalkController.openKeyboardSettings() }
                }
            }
            Section("AI assistant") {
                Picker("Assistant", selection: $backend) {
                    Text("Automatic (recommended)").tag(Backend.auto.rawValue)
                    Text("Codex").tag(Backend.codex.rawValue)
                    Text("Claude").tag(Backend.claude.rawValue)
                }
                Text("Automatic uses your signed-in Codex or Claude installation. Common actions run locally. Explicit send requests submit immediately; draft requests prepare a preview.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Check AI setup") { Task { detail = await ActionPlanner().diagnostics() } }
            }
            Section("Notes and contacts") {
                TextField("Notes folder", text: $notesFolder)
                TextField("Contact alias (for example, my son)", text: $alias)
                Button("Load contacts") {
                    Task {
                        do { try await contacts.load(); detail = "Choose a person below to remember this alias." }
                        catch { detail = error.localizedDescription }
                    }
                }
                if !contacts.choices.isEmpty {
                    TextField("Search contacts", text: $search)
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(contacts.choices.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }.prefix(40)) { choice in
                                Button(choice.displayLabel) {
                                    contacts.saveAlias(alias, choice: choice)
                                    detail = "Remembered \(alias) as \(choice.name)."
                                }
                            }
                        }
                    }.frame(height: 100)
                }
            }
            if !detail.isEmpty { Text(detail).font(.callout).textSelection(.enabled) }
        }.formStyle(.grouped).padding()
    }
    private func permissionRow(_ title: String, granted: Bool, open: @escaping () -> Void) -> some View {
        HStack {
            Label(title, systemImage: granted ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(granted ? .green : .secondary)
            Spacer()
            if !granted { Button("Turn on…", action: open) }
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }

    private func refreshComputerAccess() {
        computerAccess = ComputerUseAccess.current
        claudeSignedIn = nil
        Task { claudeSignedIn = await BackendDiscovery.authenticated(.claude) }
    }

    private func connect() {
        guard !pairing else { return }
        pairing = true
        Task {
            defer { pairing = false }
            do { try await careLink.pair(code: pairingCode); pairingCode = ""; detail = "Connected to your family." }
            catch { detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }
}

struct SupportView: View {
    let page: String
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    @ObservedObject private var permissions = PermissionManager.shared
    @Environment(\.scenePhase) private var phase
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack { Text(page == "Permissions" ? "Your permissions" : "How Mamo works").font(.largeTitle.weight(.semibold)); Spacer(); Button("Done") { dismiss() } }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if page == "Permissions" {
                        permission("Microphone", detail: "Used only while you choose to talk. Audio recordings are never saved.",
                                   enabled: permissions.microphone == .authorized)
                        permission("Speech Recognition", detail: "Turns your spoken words into text. Apple may process speech according to your Mac’s settings.",
                                   enabled: permissions.speech == .authorized)
                        permission("Accessibility", detail: "Lets you hold fn to talk from any app, reads meeting links in your open Safari invitation, and explains Zoom preview controls under your pointer. Typed keys and page content stay on this Mac.",
                                   enabled: permissions.accessibility)
                        permission("Contacts", detail: "Finds recipients locally by name. Enable access when you want to message a contact.",
                                   enabled: permissions.contacts == .authorized)
                        permission("Screen & System Audio Recording", detail: "Lets meeting notes hear the other side of a call. After turning it on, reopen Mamo.",
                                   enabled: permissions.screenRecording)
                        if !permissions.screenRecording { Button("Reopen Mamo") { PermissionManager.relaunch() } }
                        Text("Meeting notes require Microphone, Speech Recognition, and Screen & System Audio Recording access. Recording starts only when requested; Stop notes ends capture.")
                        Button("Open capture settings") { assistant.propose(.init(type: .openSettings, element: "Screen Recording")) }
                        Text("You can turn any permission off in System Settings → Privacy & Security. Typing always remains available.")
                        Button("Refresh permission status") { permissions.refresh() }
                    } else {
                        Text("Describe what you need. Common requests run immediately on your Mac; Codex or Claude plans unfamiliar wording and complete tasks.")
                        Text("Wi-Fi status and speech transcription are processed locally. Passwords should only be entered in System Settings.")
                        Text("Explicit send requests submit immediately when the recipient is clear. Contact choices appear only when needed. Draft requests prepare a preview without sending.")
                        Text("Meeting audio is transcribed locally in memory. The actual transcript goes to your selected AI for summarization. Notes persist in Apple Notes; raw audio is never saved. ScreenCaptureKit captures the sound your Mac plays (the other side of any call), with no screen images recorded. Without Screen Recording permission, notes use the microphone only.")
                        ForEach(Array(assistant.timings.suffix(15).enumerated()), id: \.offset) { _, timing in Text(timing).font(.caption) }
                        if !assistant.actionLog.isEmpty {
                            Text("Actions this session").font(.headline)
                            ForEach(Array(assistant.actionLog.enumerated()), id: \.offset) { _, description in
                                Text(description)
                            }
                        }
                    }
                }.font(.title3).lineSpacing(4)
            }
        }
        .padding(30).frame(width: 680, height: 620)
        .background(MamoColors.warmBackground)
        .onAppear { permissions.refresh() }
        .onChange(of: phase) { _, value in if value == .active { permissions.refresh() } }
        .onReceive(permissionPoll) { _ in permissions.refresh() }
    }
    private func permission(_ name: String, detail: String, enabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(name) — \(enabled ? "Allowed" : "Not allowed yet")").font(.title2.weight(.semibold))
            Text(detail)
            Button("Open \(name) settings…") {
                dismiss()
                assistant.propose(ComputerAction(type: .openSettings, element: name))
            }
        }
    }
}
