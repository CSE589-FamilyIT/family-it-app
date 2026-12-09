import AppKit
import SwiftUI

/// Mamo's one surface: the fixed 400 × 600 panel (Direction 1 · Option E, visual design "MainVisual").
/// Top: stone + Mamo + ×. Middle: You · Mamo · result. Bottom: one big talk button raised over the bar.
struct PanelView: View {
    @ObservedObject var model: PanelModel
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var stone
    @ObservedObject private var permissions = PermissionManager.shared

    var body: some View {
        let phase = model.phase
        ZStack {
            VStack(spacing: 0) {
                header(phase)
                if assistant.onboarding.flow.isComplete {
                    if assistant.isRecordingMeeting { recordingStrip }
                    conversation(phase)
                    bottomBar(phase).zIndex(1)
                } else if phase != .splash {
                    // Family setup runs inside the panel, after the splash on first launch.
                    OnboardingView(store: assistant.onboarding)
                } else {
                    Spacer(minLength: 0)
                }
            }
            if phase == .splash {
                SplashView(stone: stone, title: PanelCopy.splashTitle(person: model.personName),
                           family: model.familyName)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .frame(width: MamoPanelController.size.width, height: MamoPanelController.size.height)
        .background {
            ZStack {
                panelBackground
                // Drag any empty part of the panel to move it; Mamo remembers where you put it.
                WindowDragArea(onMoved: model.moved)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(MamoColors.coal.opacity(0.12)) }
        .foregroundStyle(MamoColors.coal)
        .tint(MamoColors.coal)
        .preferredColorScheme(.light)
        .sheet(isPresented: Binding(get: { assistant.pendingPairCode != nil }, set: { if !$0 { assistant.pendingPairCode = nil } })) {
            pairSheet
        }
    }

    // MARK: Header

    private func header(_ phase: PanelPhase) -> some View {
        HStack(spacing: 12) {
            if phase == .splash {
                Color.clear.frame(width: 24, height: 24)
            } else {
                MamoLogoMark(size: 24).matchedGeometryEffect(id: "stone", in: stone)
            }
            Text("Mamo").font(MamoType.label)
            Spacer(minLength: 0)
            if phase != .splash {
                Button(action: model.openSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(MamoFillButtonStyle(fill: .white, pressed: MamoColors.sand, shape: Circle()))
                .frame(width: 48, height: 48)
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings")
                .accessibilityLabel("Settings")
            }
            Button(action: model.hide) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(MamoFillButtonStyle(fill: .white, pressed: MamoColors.sand, shape: Circle()))
            .frame(width: 48, height: 48)
            .accessibilityLabel("Hide Mamo")
        }
        .padding(.leading, 24).padding(.trailing, 8)
        .frame(height: 64)
        .background(WindowDragArea(onMoved: model.moved))
        .help("Drag to move Mamo")
        .overlay(alignment: .bottom) { Rectangle().fill(MamoColors.hairline).frame(height: 1) }
    }

    private var recordingStrip: some View {
        HStack(spacing: 12) {
            Label("Taking meeting notes", systemImage: "record.circle.fill").font(MamoType.captionBold)
            Spacer(minLength: 0)
            Button("Stop notes", action: assistant.stopMeetingNotes)
                .buttonStyle(MamoFillButtonStyle(fill: .white, pressed: MamoColors.sand, shape: Capsule()))
                .font(MamoType.captionBold)
        }
        .padding(.horizontal, 24).padding(.vertical, 8)
    }

    // MARK: Conversation

    private func conversation(_ phase: PanelPhase) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    CaregiverReplyBanner()
                    content(phase)
                    Color.clear.frame(height: 0).id("end")
                }
                // 72 pt of clear space at the foot, so nothing sits under the raised talk button.
                .padding(.top, 24).padding(.horizontal, 24).padding(.bottom, 72)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            // Anchored to the bottom: the newest content is always in view.
            .onChange(of: scrollKey(phase)) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private func scrollKey(_ phase: PanelPhase) -> String {
        "\(phase)|\(assistant.heardText)|\(assistant.currentTurn?.text ?? "")|\(assistant.actionChoices.count)"
    }

    @ViewBuilder private func content(_ phase: PanelPhase) -> some View {
        switch phase {
        case .splash:
            EmptyView()
        case .welcome:
            mamoLine(PanelCopy.welcome)
        case .listening(let answering):
            if answering, let question = turnText { mamoLine(question) }
            if !assistant.heardText.isEmpty { youLine(assistant.heardText) }
        default:
            if !assistant.heardText.isEmpty { youLine(assistant.heardText) }
            if let line = turnText { mamoLine(line) }
            else if phase == .ready { mamoLine(assistant.isOnline ? PanelCopy.ready : PanelCopy.readyOffline) }
            if phase == .ready, !permissions.missingRequired.isEmpty { permissionReminder }
            extras(phase)
        }
    }

    private var turnText: String? {
        let text = assistant.currentTurn?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private func youLine(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("You").font(MamoType.captionBold)
            Text("“\(text)”").font(MamoType.body).lineSpacing(4)
                .lineLimit(6).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func mamoLine(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mamo").font(MamoType.captionBold)
            Text(text).font(Self.font(forReply: text)).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// A needed permission is off (e.g. after an update, or setup was skipped): one tap to fix it in Settings.
    private var permissionReminder: some View {
        Button(action: model.openSettings) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 22)).foregroundStyle(MamoColors.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mamo needs your OK").font(MamoType.label)
                    Text("Turn on \(permissions.missingRequired.joined(separator: ", ")) in Settings.")
                        .font(MamoType.caption).lineLimit(2).minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MamoFillButtonStyle(fill: .white, pressed: MamoColors.sand, shape: RoundedRectangle(cornerRadius: 20, style: .continuous)))
        .accessibilityHint("Opens Mamo Settings")
    }

    /// Short replies stay big; longer ones step down so they fit the 400 pt panel without endless scrolling.
    static func font(forReply text: String) -> Font {
        switch text.count {
        case ..<90: MamoType.headline
        case ..<220: .system(size: 20, weight: .semibold)
        default: .system(size: 18, weight: .regular)
        }
    }

    @ViewBuilder private func extras(_ phase: PanelPhase) -> some View {
        switch phase {
        case .asking:
            VStack(spacing: 12) {
                ForEach(assistant.actionChoices, id: \.id) { choice in
                    Button { assistant.selectAction(choice) } label: {
                        Text(choice.spokenLabel).font(MamoType.label).lineLimit(2).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                            .padding(.horizontal, 32)
                    }
                    .buttonStyle(MamoFillButtonStyle(fill: .white, pressed: MamoColors.sand, shape: Capsule(),
                                                     border: MamoColors.coal))
                }
            }
        case .waiting:
            if let action = assistant.pendingAction {
                coalButton(action.type == .sendMessage ? "Send it" : "Continue", action: assistant.confirmAction)
            } else {
                coalButton("I did it", action: assistant.didCompleteInstruction)
            }
        case .result:
            if let result = assistant.lastResult { ResultCard(text: result) }
        default:
            EmptyView()
        }
    }

    private func coalButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(MamoType.label)
                .frame(minHeight: 60).padding(.horizontal, 32)
        }
        .buttonStyle(MamoFillButtonStyle(fill: MamoColors.coal, pressed: MamoColors.coalPressed, shape: Capsule(), foreground: .white))
    }

    // MARK: Bottom bar

    private func bottomBar(_ phase: PanelPhase) -> some View {
        ZStack(alignment: .top) {
            Color.clear.frame(height: 132)
            VStack(spacing: 24) {
                BigTalkButton(kind: phase.bigButton, action: model.bigButtonTapped)
                    .accessibilityLabel(phase.buttonAccessibilityLabel)
                FnLabel(text: phase.label ?? "")
                    .frame(width: 320, height: 32)
            }
            .offset(y: -48) // the button sits half above the bar
        }
        .frame(height: 132)
    }

    @ViewBuilder private var panelBackground: some View {
        if reduceTransparency {
            Color.white
        } else {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                MamoColors.sand.opacity(0.92)
            }
        }
    }

    private var pairSheet: some View {
        VStack(spacing: 18) {
            Text("Connect to your family").font(MamoType.title)
            Text("Check that this code matches the one your family sent, then choose Connect.").font(MamoType.body)
                .multilineTextAlignment(.center)
            FamilyCodeEntry(initialCode: assistant.pendingPairCode ?? "") { assistant.pendingPairCode = nil }
            Button("Not now") { assistant.pendingPairCode = nil }.buttonStyle(.borderless)
        }
        .padding(32).frame(width: 380)
        .environmentObject(assistant)
    }
}

// MARK: - Splash

/// First launch only: the stone pops in with one small wiggle, says hi, then glides into the header logo.
private struct SplashView: View {
    let stone: Namespace.ID
    let title: String
    let family: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stoneIn = false
    @State private var titleIn = false
    @State private var cardIn = false
    @State private var wiggle: Double = 0

    var body: some View {
        ZStack(alignment: .top) {
            MamoColors.sand
            MamoLogoMark(size: 120)
                .matchedGeometryEffect(id: "stone", in: stone)
                .rotationEffect(.degrees(wiggle), anchor: UnitPoint(x: 0.5, y: 0.85))
                .scaleEffect(stoneIn ? 1 : 0.82)
                .opacity(stoneIn ? 1 : 0)
                .position(x: 200, y: 200)
            Text(title).font(MamoType.splash).multilineTextAlignment(.center)
                .frame(width: 352)
                .position(x: 200, y: 312)
                .opacity(titleIn ? 1 : 0).offset(y: titleIn ? 0 : 8)
            card
                .position(x: 200, y: 392)
                .opacity(cardIn ? 1 : 0).offset(y: cardIn ? 0 : 8)
        }
        .frame(width: 400, height: 600)
        .accessibilityElement(children: .combine)
        .onAppear(perform: play)
    }

    private var card: some View {
        HStack(spacing: 14) {
            Circle().fill(MamoColors.yellow).frame(width: 48, height: 48)
                .overlay { Text(String((family ?? "F").prefix(1))).font(MamoType.label) }
                .accessibilityHidden(true)
            cardText.font(MamoType.body).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12).padding(.leading, 12).padding(.trailing, 20)
        .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: 336)
    }

    private var cardText: Text {
        let line = PanelCopy.splashCard(family: family)
        guard let family, line.hasPrefix(family) else { return Text(line) }
        return Text(family).bold() + Text(line.dropFirst(family.count))
    }

    private func play() {
        guard !reduceMotion else { stoneIn = true; titleIn = true; cardIn = true; return }
        withAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 1.6)) { stoneIn = true }
        withAnimation(.easeOut(duration: 0.9).delay(0.8)) { titleIn = true }
        withAnimation(.easeOut(duration: 0.9).delay(1.4)) { cardIn = true }
        let steps: [(Double, Double)] = [(1.3, -6), (1.58, 5), (1.9, -2.5), (2.2, 1), (2.45, 0)]
        for (time, angle) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                withAnimation(.easeInOut(duration: 0.28)) { wiggle = angle }
            }
        }
    }
}

// MARK: - Pieces

/// The one big button: 96 pt, same size and centre in every state.
private struct BigTalkButton: View {
    let kind: PanelPhase.BigButton
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if kind == .micHalo || kind == .bars { Halo(animated: !reduceMotion) }
            if kind == .stop { SpinnerRing(animated: !reduceMotion) }
            if kind != .none {
                Button(action: action) { face.frame(width: 96, height: 96) }
                    .buttonStyle(MamoFillButtonStyle(fill: MamoColors.coal, pressed: MamoColors.coalPressed, shape: Circle()))
            }
        }
        .frame(width: 96, height: 96)
    }

    @ViewBuilder private var face: some View {
        switch kind {
        case .mic, .micHalo:
            Image(systemName: "mic").font(.system(size: 36, weight: .regular)).foregroundStyle(.white)
        case .bars:
            ListeningBars(animated: !reduceMotion)
        case .stop:
            RoundedRectangle(cornerRadius: 6).fill(.white).frame(width: 24, height: 24)
        case .none:
            EmptyView()
        }
    }
}

/// Breathing halo: an 8 ↔ 18 pt coal ring. Reduce Motion: a still 10 pt ring.
private struct Halo: View {
    let animated: Bool
    @State private var out = false
    var body: some View {
        let spread: CGFloat = animated ? (out ? 18 : 8) : 10
        Circle()
            .fill(MamoColors.coal.opacity(animated ? (out ? 0.08 : 0.22) : 0.18))
            .frame(width: 96 + spread * 2, height: 96 + spread * 2)
            .onAppear {
                guard animated else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { out = true }
            }
            .accessibilityHidden(true)
    }
}

/// Spinning ring just outside the Stop button. Reduce Motion: it stops.
private struct SpinnerRing: View {
    let animated: Bool
    var body: some View {
        TimelineView(.animation(paused: !animated)) { context in
            let angle = animated ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360 : 0
            ZStack {
                Circle().stroke(MamoColors.hairline, lineWidth: 4)
                Circle().trim(from: 0, to: 0.25).stroke(MamoColors.coal, lineWidth: 4)
                    .rotationEffect(.degrees(angle - 90))
            }
            .frame(width: 108, height: 108)
        }
        .accessibilityHidden(true)
    }
}

/// Five white bars, 6 × 38 pt, rising and falling. Reduce Motion: they stop.
private struct ListeningBars: View {
    let animated: Bool
    var body: some View {
        TimelineView(.animation(paused: !animated)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<5, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 3).fill(.white)
                        .frame(width: 6, height: 38)
                        .scaleEffect(y: animated ? Self.scale(time: time, index: index) : 0.7)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

extension ListeningBars {
    /// 0.9 s cycle between 35% and 100% height; each bar starts 0.15 s after the one before.
    static func scale(time: Double, index: Int) -> CGFloat {
        let cycle: Double = 0.9
        let shifted: Double = time - Double(index) * 0.15
        let wave: Double = (sin(shifted / cycle * 2 * Double.pi) + 1) / 2
        return CGFloat(0.35 + 0.65 * wave)
    }
}

/// The label under the big button, with "fn" drawn as a keycap: "Tap or hold [fn] to talk".
private struct FnLabel: View {
    let text: String
    var body: some View {
        Group {
            if let range = text.range(of: " fn") {
                HStack(spacing: 0) {
                    Text(text[..<range.lowerBound])
                    Text("fn").font(.system(size: 18, weight: .bold))
                        .padding(.horizontal, 7)
                        .frame(minWidth: 32, minHeight: 26)
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(MamoColors.coal, lineWidth: 2) }
                        .padding(.horizontal, 5)
                    Text(text[range.upperBound...].trimmingCharacters(in: .whitespaces))
                }
            } else {
                Text(text)
            }
        }
        .font(MamoType.label)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// One line saying where the result came from, with a yellow check.
private struct ResultCard: View {
    let text: String
    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(MamoColors.yellow).frame(width: 32, height: 32)
                .overlay { Image(systemName: "checkmark").font(.system(size: 14, weight: .heavy)) }
                .accessibilityHidden(true)
            Text(text).font(MamoType.caption).lineLimit(2).minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12).padding(.horizontal, 16)
        .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// Fill + pressed fill from the tokens, with the 3 pt coal keyboard focus outline 3 pt away.
struct MamoFillButtonStyle<S: InsettableShape>: ButtonStyle {
    let fill: Color
    let pressed: Color
    let shape: S
    var border: Color? = nil
    var foreground: Color = MamoColors.coal

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, style: self)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        let style: MamoFillButtonStyle
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(isEnabled ? style.foreground : MamoColors.disabledText)
                .background(style.shape.fill(isEnabled ? (configuration.isPressed ? style.pressed : style.fill) : MamoColors.hairline))
                .overlay { if let border = style.border { style.shape.strokeBorder(border, lineWidth: 2) } }
                .overlay { if isFocused { style.shape.inset(by: -6).strokeBorder(MamoColors.coal, lineWidth: 3) } }
                .contentShape(style.shape)
                .focusEffectDisabled()
        }
    }
}


/// Drag anywhere on this to move the window; a click without moving calls `onClick`.
/// Tracks the mouse itself so it works on borderless, non-activating panels.
struct WindowDragArea: NSViewRepresentable {
    var onClick: (() -> Void)?
    var onMoved: (() -> Void)?
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { view.onClick = onClick; view.onMoved = onMoved }

    final class DragView: NSView {
        var onClick: (() -> Void)?
        var onMoved: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let start = NSEvent.mouseLocation, origin = window.frame.origin
            var moved = false
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                if next.type == .leftMouseUp { break }
                let now = NSEvent.mouseLocation
                let dx = now.x - start.x, dy = now.y - start.y
                if !moved, abs(dx) + abs(dy) < 4 { continue } // a little wobble is still a click
                moved = true
                window.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
            }
            if moved { onMoved?() } else { onClick?() }
        }
    }
}
