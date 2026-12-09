import AppKit
import Combine
import SwiftUI

/// What the panel view needs besides the assistant: the first-launch intro and the panel's own actions.
@MainActor final class PanelModel: ObservableObject {
    @Published var intro: PanelPhase.Intro?
    let assistant: VoiceAssistantViewModel
    var hide: () -> Void = {}
    /// The person dragged the panel somewhere else.
    var moved: () -> Void = {}
    var openSettings: () -> Void = {}

    init(assistant: VoiceAssistantViewModel) {
        self.assistant = assistant
    }

    var phase: PanelPhase {
        PanelPhase.derive(intro: intro, activity: assistant.activity, isBusy: assistant.isPreparing,
                          hasChoices: !assistant.actionChoices.isEmpty,
                          isWaitingForUser: Self.isWaitingForUser(assistant), outcome: assistant.outcome)
    }

    /// A step only the person can do: a draft to review, or a Wi-Fi step in System Settings.
    static func isWaitingForUser(_ assistant: VoiceAssistantViewModel) -> Bool {
        if assistant.pendingAction != nil { return true }
        return assistant.isWiFiFlow && assistant.wifiState == .waitingForUser && assistant.currentTurn?.kind == .instruction
    }

    var personName: String {
        let paired = assistant.careLink.personName
        return paired.isEmpty ? assistant.onboarding.flow.personName : paired
    }

    var familyName: String? { assistant.careLink.careTeam.first?.name }

    /// The big button: mic → listen, bars → finish, Stop → stop the task.
    func bigButtonTapped() {
        switch phase.bigButton {
        case .mic, .micHalo:
            intro = nil
            assistant.startListening()
        case .bars:
            assistant.finishListening()
        case .stop:
            assistant.cancel()
        case .none:
            break
        }
    }
}

/// Owns the menu bar icon and the one 400 × 600 panel under it (top right of the screen).
@MainActor final class MamoPanelController: NSObject {
    static let size = NSSize(width: 400, height: 600)
    private static let introSeenKey = "panelIntroSeen"

    let assistant: VoiceAssistantViewModel
    let model: PanelModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = MamoPanelWindow(size: MamoPanelController.size)
    private let menu: MamoStatusMenu
    private let fnMonitor = FnKeyMonitor()
    /// fn while the panel is closed: a small bar under the notch instead of the full panel.
    private let notch = NotchOverlay()
    /// This fn press started listening (so letting go, or a shortcut, ends it).
    private var startedByHold = false
    private var escMonitor: Any?
    private var observation: AnyCancellable?
    private var settingsWindow: NSWindow?
    private var wasOnboarded: Bool
    private var lastIconListening = false

    init(assistant: VoiceAssistantViewModel) {
        self.assistant = assistant
        model = PanelModel(assistant: assistant)
        menu = MamoStatusMenu(assistant: assistant)
        wasOnboarded = assistant.onboarding.flow.isComplete
        super.init()

        let host = NSHostingView(rootView: PanelView(model: model).environmentObject(assistant))
        host.frame = NSRect(origin: .zero, size: Self.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        if let button = statusItem.button {
            button.image = MamoMenuBarIcon.image
            button.setAccessibilityLabel("Mamo")
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        model.hide = { [weak self] in self?.hide() }
        model.moved = { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Self.positionKey)
        }
        // The panel floats above other windows, so step it aside while Settings is open.
        model.openSettings = { [weak self] in self?.hide(); self?.openSettings() }
        menu.talk = { [weak self] in self?.show(listen: true) }
        menu.openSettings = { [weak self] in self?.openSettings() }

        // objectWillChange fires before the new value lands, so look on the next turn of the run loop.
        observation = assistant.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.assistantChanged() }
        }
        fnMonitor.onEvent = { [weak self] in self?.fnEvent($0) }
        notch.attach(assistant) { [weak self] in self?.show(keepConversation: true) }
        fnMonitor.start()
        // Setup's permissions step asks for Accessibility in context; only nag at launch if setup is already done.
        if assistant.onboarding.flow.isComplete { MamoStatusMenu.promptForAccessibilityOnce() }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, panel.isKeyWindow else { return event }
            escPressed()
            return nil
        }
    }

    /// First launch (spec): family setup if nobody has done it yet, then the splash greets the person by name,
    /// then Welcome. Later launches open quietly at Ready.
    func launch() {
        if assistant.onboarding.flow.isComplete && !UserDefaults.standard.bool(forKey: Self.introSeenKey) {
            startSplash()
        } else {
            show()
        }
    }

    var isShown: Bool { panel.isVisible }

    /// `keepConversation`: opened from the notch bar, so show what it was showing instead of starting fresh.
    /// Opening is silent: "Tell me what you need." is on screen, not spoken every time.
    func show(listen: Bool = false, keepConversation: Bool = false) {
        PermissionManager.shared.refresh()
        if notch.isShown { notch.hide() }
        if !isShown {
            // Reopening clears the last conversation, unless Mamo is still in the middle of something.
            if !keepConversation, model.intro == nil, model.phase.clearsOnReopen, assistant.onboarding.flow.isComplete {
                assistant.returnHome()
            }
            place()
            panel.makeKeyAndOrderFront(nil)
            panel.invalidateShadow()
        }
        if listen {
            model.intro = nil
            assistant.startListening()
        }
        updateIcon()
    }

    /// ×, esc when idle, or the menu bar icon. Silent; apps Mamo opened stay open and nothing is undone.
    func hide() {
        if model.intro != nil {
            UserDefaults.standard.set(true, forKey: Self.introSeenKey)
            model.intro = nil
        }
        assistant.hidePanel()
        panel.orderOut(nil)
        updateIcon()
    }

    // MARK: Inputs

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            statusItem.menu = menu.makeMenu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        if !isShown {
            show()
        } else if model.phase.iconClickHides || !assistant.onboarding.flow.isComplete {
            hide()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Hold fn and talk; let go to send. A quick tap starts hands-free listening, and the next tap sends.
    private func fnEvent(_ event: FnKeyMonitor.Event) {
        guard MamoStatusMenu.fnEnabled, model.intro != .splash else { return }
        switch event {
        case .holdBegan:
            startedByHold = false
            guard !assistant.isListening else { return } // already listening hands-free: letting go sends
            startedByHold = beginListening()
        case .holdEnded:
            startedByHold = false
            assistant.finishListening()
        case .holdCancelled:
            // fn turned out to be part of a shortcut (fn+arrow): drop what this press started, send nothing.
            if startedByHold { assistant.cancelListening() }
            startedByHold = false
        case .tapped:
            if assistant.isListening { assistant.finishListening() }
            else if beginListening() { notch.handsFree = true }
        }
    }

    /// Opens the panel if needed and starts listening. Returns whether listening started.
    private func beginListening() -> Bool {
        guard assistant.onboarding.flow.isComplete else {
            if isShown { assistant.startListening() } // the setup's microphone check
            return assistant.isListening
        }
        if !isShown {
            // Panel closed: listen with the small notch bar so the app in use stays uncovered.
            if model.intro == nil, model.phase.clearsOnReopen { assistant.returnHome() }
            notch.handsFree = false
            assistant.startListening()
            if assistant.isListening { notch.show() }
        } else {
            guard model.phase.acceptsFn else { return false }
            model.intro = nil
            assistant.startListening()
        }
        return assistant.isListening
    }

    private func escPressed() {
        switch model.phase.escAction {
        case .stopTask: assistant.cancel()
        case .cancelListening: assistant.cancelListening()
        case .hide: hide()
        }
    }

    // MARK: Splash → Welcome

    private func startSplash() {
        model.intro = .splash
        show()
        let started = Date()
        assistant.say(PanelCopy.splashSpoken(person: model.personName, family: model.familyName)) { [weak self] in
            // Let the stone and words finish arriving even with voice off; then 0.7 s to read.
            let settle = max(0, 2.6 - Date().timeIntervalSince(started))
            DispatchQueue.main.asyncAfter(deadline: .now() + settle + 0.7) { self?.finishSplash() }
        }
    }

    private func finishSplash() {
        guard model.intro == .splash else { return }
        UserDefaults.standard.set(true, forKey: Self.introSeenKey)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .easeInOut(duration: 1.0)) { model.intro = .welcome }
        assistant.say(PanelCopy.spoken(PanelCopy.welcome))
    }

    // MARK: Helpers

    private func assistantChanged() {
        updateIcon()
        let onboarded = assistant.onboarding.flow.isComplete
        if onboarded && !wasOnboarded && !UserDefaults.standard.bool(forKey: Self.introSeenKey) {
            if assistant.isPreparing || assistant.isListening {
                // Setup ended on a "try it" request: let it run instead of covering it with the splash.
                UserDefaults.standard.set(true, forKey: Self.introSeenKey)
            } else {
                startSplash()
            }
        }
        wasOnboarded = onboarded
        // Panel closed: everything still works, shown in the small notch bar instead of opening the panel.
        // Work in progress, something spoken (a family reply, a result), a question, or notes being taken.
        if !isShown, !notch.isShown, model.intro == nil, assistant.onboarding.flow.isComplete,
           assistant.isPreparing || assistant.isListening || assistant.activity == .speaking
            || assistant.computerQuestion != nil || assistant.isRecordingMeeting {
            notch.show()
        }
    }

    private func updateIcon() {
        let listening = assistant.isListening
        if listening != lastIconListening {
            lastIconListening = listening
            statusItem.button?.image = listening
                ? NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: "Mamo is listening")
                : MamoMenuBarIcon.image
        }
        statusItem.button?.highlight(isShown)
    }

    /// Top right, just under the menu bar, on the screen that holds the menu bar icon.
    private static let positionKey = "panelOrigin"

    /// Where the person last dragged it, if that's still on a screen; otherwise under the menu bar icon.
    private func place() {
        if let saved = UserDefaults.standard.string(forKey: Self.positionKey) {
            let frame = NSRect(origin: NSPointFromString(saved), size: Self.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(frame).width >= Self.size.width * 0.6
                                                   && $0.visibleFrame.intersection(frame).height >= 120 }) {
                panel.setFrame(frame, display: false)
                return
            }
            UserDefaults.standard.removeObject(forKey: Self.positionKey)
        }
        guard let screen = statusItem.button?.window?.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.maxX - Self.size.width - 16, y: visible.maxY - 8 - Self.size.height,
                              width: Self.size.width, height: Self.size.height), display: false)
    }

    private func openSettings() {
        if settingsWindow == nil {
            let view = PreferencesView().frame(width: 600, height: 650)
                .environmentObject(assistant.careLink)
                .environmentObject(assistant)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Mamo Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// Borderless floating panel. It can take keyboard focus (esc, Tab) without activating Mamo, so the app the
/// person was using stays in front.
final class MamoPanelWindow: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
