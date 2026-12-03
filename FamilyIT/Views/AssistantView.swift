import SwiftUI

struct AssistantView: View {
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    @AppStorage("largerText") private var largerText = false
    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
    }
    private var content: some View {
        VStack(spacing: 18) {
            HStack {
                Text("Take your time.").foregroundStyle(MamoColors.muted)
                Spacer()
                Button(action: assistant.returnHome) {
                    Label("New question", systemImage: "plus")
                }.buttonStyle(SecondaryActionButtonStyle())
            }
            .font(.callout)
            CaregiverReplyBanner()
            Spacer(minLength: 12)
            if let turn = assistant.currentTurn {
                Text(turn.kind == .question ? "MAMO ASKS" : "HERE TO HELP")
                    .font(.system(size: 10, weight: .semibold)).tracking(2).foregroundStyle(MamoColors.accent)
                Text(turn.text)
                    .font(.system(size: largerText ? 38 : 30, weight: .medium))
                    .tracking(-0.5).multilineTextAlignment(.center).lineSpacing(6)
                    .frame(maxWidth: 700, minHeight: 100)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if assistant.acceptsWiFiInput { TalkControl(compact: true) }
                if assistant.isWiFiFlow {
                    Label(assistant.wifi.statusLabel, systemImage: "wifi")
                        .font(.callout.weight(.medium)).foregroundStyle(MamoColors.brand)
                    if !assistant.acceptsWiFiInput {
                        Text("Microphone and text entry are off here. Enter passwords only in System Settings.")
                            .font(.callout).foregroundStyle(MamoColors.muted).multilineTextAlignment(.center)
                    }
                    if assistant.wifi.canRetry {
                        Button("Try again", action: assistant.retryWiFi).buttonStyle(PrimaryActionButtonStyle())
                    }
                    if assistant.wifiState == .unavailable {
                        Button("Enable connection checks", action: assistant.allowWiFiChecks)
                            .buttonStyle(SecondaryActionButtonStyle())
                        Text("If access is off, enable Mamo in System Settings → Privacy & Security → Location Services. Then choose Try again and I did it. What does Wi-Fi settings show?")
                            .font(.callout).foregroundStyle(MamoColors.muted)
                        VStack(spacing: 8) {
                            Button("It says Connected") { assistant.reportWiFi(.connected) }
                            Button("Network is missing") { assistant.reportWiFi(.missingNetwork) }
                            Button("Password was not accepted") { assistant.reportWiFi(.passwordRejected) }
                        }.buttonStyle(SecondaryActionButtonStyle())
                    }
                    if assistant.wifiState == .differentNetwork {
                        Button("Yes, that is my network", action: assistant.confirmWiFiName)
                            .buttonStyle(PrimaryActionButtonStyle())
                    }
                }
                if !assistant.heardText.isEmpty {
                    Text("I heard: \(assistant.heardText)").font(.callout).foregroundStyle(MamoColors.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(assistant.actionChoices.enumerated()), id: \.element.id) { index, choice in
                    Button("\(index + 1). \(choice.spokenLabel)") { assistant.selectAction(choice) }.buttonStyle(SecondaryActionButtonStyle())
                }
                if !assistant.actionChoices.isEmpty {
                    Button("Cancel", action: assistant.cancelAction).buttonStyle(SecondaryActionButtonStyle())
                }
                ActivityStatusView(activity: assistant.activity)
                if assistant.isPreparing {
                    Button("Stop", action: assistant.cancel).buttonStyle(SecondaryActionButtonStyle()).keyboardShortcut(.cancelAction)
                }
                if assistant.canRetry { Button("Try again", action: assistant.retry).buttonStyle(PrimaryActionButtonStyle()) }
                if let action = assistant.pendingAction {
                    VStack(spacing: 16) {
                        Label("YOUR PERMISSION", systemImage: "hand.raised")
                            .font(.system(size: 10, weight: .semibold)).tracking(1.3).foregroundStyle(MamoColors.accent)
                        Text(action.type == .sendMessage ? "Send this draft?" : action.description)
                            .font(.title3.weight(.medium)).multilineTextAlignment(.center)
                        if action.type == .sendMessage, let text = action.text {
                            Text(text).font(.body).textSelection(.enabled)
                        }
                        HStack(spacing: 12) {
                            Button(action.type == .sendMessage ? "Send it" : "Continue", action: assistant.confirmAction).buttonStyle(PrimaryActionButtonStyle())
                            Button("Cancel", action: assistant.cancelAction).buttonStyle(SecondaryActionButtonStyle())
                        }
                    }
                    .padding(22).frame(maxWidth: 600)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                    .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.8)) }
                    .accessibilityElement(children: .contain)
                } else if turn.kind == .instruction && assistant.isWiFiFlow {
                    Button { assistant.didCompleteInstruction() } label: {
                        Label("I did it", systemImage: "checkmark")
                    }
                    .buttonStyle(PrimaryActionButtonStyle()).disabled(assistant.isPreparing)
                    Text("We’ll wait here until you are done.").font(.callout).foregroundStyle(MamoColors.muted)
                }
                if assistant.acceptsWiFiInput {
                ReplyComposer(text: $assistant.typedReply, placeholder: assistant.isWiFiFlow ? "Network name only — no password" : "Or type your answer",
                              actionLabel: "Send answer",
                              disabled: assistant.typedReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              assistant.isPreparing,
                              submit: assistant.submitReply)
                    .frame(maxWidth: 600).padding(.top, 4)
                }
            }
            Spacer(minLength: 8)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { assistanceButtons }
                VStack(spacing: 10) { assistanceButtons }
            }
            .disabled(assistant.isPreparing)
        }
        .padding(.horizontal, 36).padding(.vertical, 16)
    }
    @ViewBuilder private var assistanceButtons: some View {
        Button("I need more help") { assistant.needsMoreHelp() }.buttonStyle(SecondaryActionButtonStyle())
        Button { assistant.askFamilyForHelp() } label: { Label("Ask my family", systemImage: "person.2") }
            .buttonStyle(SecondaryActionButtonStyle())
            .help("Let your family know you’d like help")
        Button("Explain differently", action: assistant.explainDifferently)
            .buttonStyle(SecondaryActionButtonStyle()).accessibilityLabel("Explain that differently")
        Button { assistant.repeatInstruction() } label: { Label("Read again", systemImage: "speaker.wave.2") }
            .buttonStyle(SecondaryActionButtonStyle())
        if assistant.isWiFiFlow {
            Button("Go back", action: assistant.returnHome).buttonStyle(SecondaryActionButtonStyle())
        }
    }
}

/// Shows the latest reply from the caregiver on an open help request.
struct CaregiverReplyBanner: View {
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    var body: some View {
        if let reply = assistant.caregiverReply {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bubble.left.fill").foregroundStyle(MamoColors.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(reply.authorName ?? "Your family") says").font(.callout.weight(.semibold))
                    Text(reply.body).font(.title3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Close", action: assistant.dismissCaregiverReplies).buttonStyle(.borderless)
            }
            .padding(16).frame(maxWidth: 640)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .accessibilityElement(children: .combine)
        } else if assistant.isWaitingForFamily {
            Label("Your family has been told. Their reply will show here.", systemImage: "person.2")
                .font(.callout).foregroundStyle(MamoColors.muted)
        }
    }
}
