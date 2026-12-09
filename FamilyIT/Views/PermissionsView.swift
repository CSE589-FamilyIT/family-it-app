import AppKit
import AVFoundation
import Contacts
import CoreLocation
import Speech
import SwiftUI

/// The permissions Mamo needs, as a plain checklist: what each is for, a tick when it's on, and one button to
/// turn it on. Used in setup, in Settings, and from the panel's reminder. Updates by itself every second,
/// because macOS doesn't tell apps when a switch in System Settings changes.
struct PermissionsChecklist: View {
    @ObservedObject var permissions: PermissionManager = .shared
    /// Big, roomy rows for setup; tighter rows in Settings.
    var compact = false
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            group("Needed") {
                row("Microphone", "So Mamo can hear you.", symbol: "mic.fill",
                    granted: permissions.microphone == .authorized) { Task { await permissions.requestMicrophone() } }
                row("Speech Recognition", "So Mamo understands what you say. It stays on this Mac.", symbol: "waveform",
                    granted: permissions.speech == .authorized) { Task { await permissions.requestSpeech() } }
                row("Accessibility", "So you can hold fn to talk from any app, and Mamo can click and type for you.",
                    symbol: "hand.point.up.left.fill", granted: permissions.accessibility,
                    steps: "In the window that opens, turn on the switch next to Mamo.") { permissions.requestAccessibility() }
            }
            group("Recommended") {
                row("Screen & System Audio Recording", "So Mamo can see the screen to help, and hear the other side of calls for notes.",
                    symbol: "rectangle.dashed.badge.record", granted: permissions.screenRecording,
                    steps: "Turn on the switch next to Mamo, then choose Reopen Mamo.") { permissions.requestScreenRecording() }
                if !permissions.screenRecording {
                    Button("Reopen Mamo") { PermissionManager.relaunch() }
                        .buttonStyle(.link).font(compact ? .callout : MamoType.caption).padding(.leading, compact ? 34 : 44)
                }
                row("Contacts", "So “text my son” finds the right person.", symbol: "person.crop.circle.fill",
                    granted: permissions.contacts == .authorized) { Task { await permissions.requestContacts() } }
                row("Notes and Messages", "So Mamo can save your notes and send texts for you.", symbol: "note.text",
                    granted: permissions.automationGranted) { Task { await permissions.requestAutomation() } }
                row("Wi-Fi name", "So Mamo can tell which Wi-Fi you’re on. macOS calls this Location. Mamo never saves where you are.",
                    symbol: "wifi", granted: permissions.location == .authorizedAlways || permissions.location == .authorized) {
                    permissions.requestLocation()
                }
            }
        }
        .onAppear { permissions.refresh(); permissions.refreshAutomation() }
        .onReceive(poll) { _ in permissions.refresh() }
    }

    private func group(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            Text(title.uppercased()).font(.system(size: compact ? 11 : 13, weight: .bold)).foregroundStyle(.secondary)
            rows()
        }
    }

    private func row(_ name: String, _ why: String, symbol: String, granted: Bool, steps: String? = nil,
                     allow: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: compact ? 10 : 14) {
            Image(systemName: granted ? "checkmark.circle.fill" : symbol)
                .font(.system(size: compact ? 18 : 22))
                .foregroundStyle(granted ? Color.green : MamoColors.coal)
                .frame(width: compact ? 24 : 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(compact ? .body.weight(.semibold) : MamoType.label)
                Text(why).font(compact ? .callout : MamoType.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !granted, let steps {
                    Text(steps).font(compact ? .caption : .system(size: 14)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if granted {
                Text("On").font(compact ? .callout.weight(.semibold) : MamoType.captionBold).foregroundStyle(.green)
            } else {
                Button(action: allow) {
                    Text("Allow").font(compact ? .callout.weight(.semibold) : MamoType.captionBold)
                        .padding(.horizontal, compact ? 12 : 16).padding(.vertical, compact ? 5 : 8)
                }
                .buttonStyle(MamoFillButtonStyle(fill: MamoColors.coal, pressed: MamoColors.coal.opacity(0.8), shape: Capsule(),
                                                 foreground: .white))
                .accessibilityLabel("Allow \(name)")
            }
        }
        .accessibilityElement(children: .combine)
    }
}
