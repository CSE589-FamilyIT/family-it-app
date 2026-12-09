import AppKit
import Combine
import SwiftUI

/// Small status bar that drops out of the MacBook camera notch when fn is used while the Mamo panel is closed,
/// so talking to Mamo never covers the app being used. Macs without a notch get the same pill just below the
/// menu bar. Tapping it opens the full panel.
@MainActor final class NotchOverlay: ObservableObject {
    @Published private(set) var isShown = false
    @Published var handsFree = false
    @Published private(set) var geometry = Geometry(hasNotch: false, notchWidth: 0, notchHeight: 0)

    struct Geometry: Equatable {
        var hasNotch: Bool
        var notchWidth: CGFloat
        var notchHeight: CGFloat
        var expandedWidth: CGFloat { max(400, notchWidth + 140) }
    }

    private static let panelSize = NSSize(width: 480, height: 260)
    private var panel: NotchPanel?
    private weak var assistant: VoiceAssistantViewModel?
    private var openMain: (() -> Void)?
    private var observation: AnyCancellable?
    private var hideWork: DispatchWorkItem?

    func attach(_ assistant: VoiceAssistantViewModel, openMain: @escaping () -> Void) {
        self.assistant = assistant
        self.openMain = openMain
        // objectWillChange fires before the new value lands, so evaluate on the next turn of the run loop.
        observation = assistant.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.evaluate() }
        }
    }

    func show() {
        guard let assistant else { return }
        let panel = self.panel ?? makePanel(assistant)
        self.panel = panel
        place(panel)
        hideWork?.cancel()
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { isShown = true }
    }

    func hide() {
        hideWork?.cancel()
        withAnimation(.easeIn(duration: 0.2)) { isShown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !isShown else { return }
            panel?.orderOut(nil)
        }
    }

    private static let positionKey = "notchOrigin"

    func rememberPosition() {
        guard let panel else { return }
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Self.positionKey)
    }

    func openMamo() {
        hide()
        openMain?()
    }

    /// Keeps the panel up while Mamo is busy; tucks it away once the answer has had time to be read.
    private func evaluate() {
        guard isShown, let assistant else { return }
        // Taking notes with the panel closed: stay up as the visible "recording" sign until notes stop.
        if assistant.isRecordingMeeting, !assistant.isListening, !assistant.isPreparing { hideWork?.cancel(); return }
        switch assistant.activity {
        case .listening, .preparing, .speaking:
            hideWork?.cancel()
        case .error:
            scheduleHide(after: 6)
        case .idle:
            let text = assistant.currentTurn?.text ?? ""
            if text.isEmpty && assistant.heardText.isEmpty { scheduleHide(after: 0.4) } // cancelled or nothing heard
            else { scheduleHide(after: Self.needsYou(assistant) || Self.asksSomething(assistant) ? 15 : 6) }
        }
    }

    private func scheduleHide(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Mamo is waiting on the person: a choice, a confirmation, or Wi-Fi steps. All can be answered by voice
    /// (hold fn), so the bar never sends them to the big panel; clicking it still opens the panel.
    static func needsYou(_ assistant: VoiceAssistantViewModel) -> Bool {
        guard !assistant.isPreparing, !assistant.isListening else { return false }
        return !assistant.actionChoices.isEmpty || assistant.hasPendingAction || assistant.isWiFiFlow
    }

    /// A question or instructions: answered by holding fn again, so it stays up longer than a plain "Done".
    static func asksSomething(_ assistant: VoiceAssistantViewModel) -> Bool {
        guard !assistant.isPreparing, !assistant.isListening, let kind = assistant.currentTurn?.kind else { return false }
        return kind == .question || kind == .instruction
    }

    private func makePanel(_ assistant: VoiceAssistantViewModel) -> NotchPanel {
        let panel = NotchPanel(size: Self.panelSize)
        let host = NSHostingView(rootView: NotchView(overlay: self, assistant: assistant))
        host.frame = NSRect(origin: .zero, size: Self.panelSize)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }

    /// Uses the screen under the pointer, hugging the notch when that screen has one.
    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let size = Self.panelSize
        if let saved = UserDefaults.standard.string(forKey: Self.positionKey) {
            let frame = NSRect(origin: NSPointFromString(saved), size: size)
            if NSScreen.screens.contains(where: { $0.frame.intersection(frame).width >= size.width * 0.6 }) {
                // Moved away from the notch: a free-floating rounded bar.
                geometry = Geometry(hasNotch: false, notchWidth: 0, notchHeight: 0)
                panel.setFrame(frame, display: false)
                return
            }
            UserDefaults.standard.removeObject(forKey: Self.positionKey)
        }
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            geometry = Geometry(hasNotch: true, notchWidth: screen.frame.width - left.width - right.width,
                                notchHeight: screen.safeAreaInsets.top)
            panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                                  width: size.width, height: size.height), display: false)
        } else {
            geometry = Geometry(hasNotch: false, notchWidth: 0, notchHeight: 0)
            panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - 8 - size.height,
                                  width: size.width, height: size.height), display: false)
        }
    }
}

/// Borderless, non-activating panel above the menu bar. Never takes focus from the app being used; transparent
/// areas pass clicks through.
final class NotchPanel: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct NotchView: View {
    @ObservedObject var overlay: NotchOverlay
    @ObservedObject var assistant: VoiceAssistantViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let geometry = overlay.geometry
        VStack(spacing: 0) {
            island(geometry)
                .scaleEffect(overlay.isShown ? 1 : 0.3, anchor: .top)
                .opacity(overlay.isShown ? 1 : 0)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func island(_ geometry: NotchOverlay.Geometry) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: geometry.hasNotch ? 0 : 22,
                                           bottomLeadingRadius: 22, bottomTrailingRadius: 22,
                                           topTrailingRadius: geometry.hasNotch ? 0 : 22)
        return VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                indicator.frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    if !detail.isEmpty {
                        Text(detail).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75))
                            .lineLimit(5).minimumScaleFactor(0.85).truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if let hint {
                HStack(spacing: 8) {
                    Text(hint).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Text("Click to open Mamo").font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .padding(.top, geometry.notchHeight + 10)
        .padding(.bottom, 16)
        .frame(width: geometry.expandedWidth)
        .background(.black, in: shape)
        .contentShape(shape)
        // Click opens Mamo; drag moves the bar (remembered until it's dragged again).
        .overlay { WindowDragArea(onClick: overlay.openMamo, onMoved: overlay.rememberPosition).clipShape(shape) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens Mamo")
    }

    /// What the person can do from here without opening the panel.
    private var hint: String? {
        if assistant.isListening { return nil }
        if assistant.computerQuestion != nil || NotchOverlay.needsYou(assistant) || NotchOverlay.asksSomething(assistant) {
            return "Hold fn to answer"
        }
        if assistant.isRecordingMeeting, !assistant.isPreparing { return "Hold fn and say “stop taking notes”" }
        return nil
    }

    @ViewBuilder private var indicator: some View {
        if assistant.isRecordingMeeting, !assistant.isListening, !assistant.isPreparing, assistant.computerQuestion == nil {
            Circle().fill(.red).frame(width: 14, height: 14)
        } else if assistant.computerQuestion != nil, !assistant.isListening {
            Image(systemName: "questionmark.bubble.fill").font(.system(size: 20)).foregroundStyle(.orange)
        } else {
            activityIndicator
        }
    }

    @ViewBuilder private var activityIndicator: some View {
        switch assistant.activity {
        case .listening:
            ListeningBars(animated: !reduceMotion)
        case .preparing:
            WhiteSpinner(animated: !reduceMotion)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 20)).foregroundStyle(.yellow)
        case .idle, .speaking:
            if NotchOverlay.needsYou(assistant) {
                Image(systemName: "hand.raised.fill").font(.system(size: 20)).foregroundStyle(.orange)
            } else {
                ZStack {
                    MamoRockShape().fill(.white)
                    MamoFaceShape().fill(.black)
                }
            }
        }
    }

    private var title: String {
        if assistant.computerQuestion != nil, !assistant.isListening { return "Mamo has a question" }
        if assistant.isRecordingMeeting, !assistant.isListening, !assistant.isPreparing { return "Taking notes" }
        switch assistant.activity {
        case .listening: return "Listening…"
        case .preparing: return "Working on it…"
        case .error: return "Something went wrong"
        case .idle, .speaking:
            if NotchOverlay.needsYou(assistant) { return "Mamo needs you" }
            if NotchOverlay.asksSomething(assistant) { return "Mamo" }
            return (assistant.currentTurn?.text ?? "").isEmpty ? "Working on it…" : "Done"
        }
    }

    private var detail: String {
        if let question = assistant.computerQuestion, !assistant.isListening { return question }
        if assistant.isRecordingMeeting, !assistant.isListening, !assistant.isPreparing {
            return assistant.meetingStatus.isEmpty ? "Listening to the conversation." : assistant.meetingStatus
        }
        switch assistant.activity {
        case .listening:
            if !assistant.heardText.isEmpty { return String(assistant.heardText.suffix(90)) }
            return overlay.handsFree ? "Press fn again to send" : "Let go of fn to send"
        case .preparing:
            return assistant.currentTurn?.text ?? ""
        case .error(let message):
            return message
        case .idle, .speaking:
            return assistant.currentTurn?.text ?? ""
        }
    }
}

/// The system spinner draws grey on black; this one stays white.
private struct WhiteSpinner: View {
    let animated: Bool
    var body: some View {
        TimelineView(.animation(paused: !animated)) { context in
            let angle = animated ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360 : 0
            Circle().trim(from: 0.08, to: 0.78)
                .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 20, height: 20)
                .rotationEffect(.degrees(angle))
        }
    }
}

private struct ListeningBars: View {
    let animated: Bool
    var body: some View {
        TimelineView(.animation(paused: !animated)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { index in
                    let phase = sin(time * 7 + Double(index) * 0.9)
                    Capsule().fill(.white)
                        .frame(width: 3.5, height: animated ? 8 + 14 * CGFloat((phase + 1) / 2) : 14)
                }
            }
        }
    }
}
