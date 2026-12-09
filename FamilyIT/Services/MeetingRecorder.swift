@preconcurrency import AVFoundation
import AppKit
@preconcurrency import Speech
@preconcurrency import ScreenCaptureKit
import Foundation

/// Notes for any conversation: the microphone (people in the room, or the person on a call) plus everything
/// the Mac plays (the other side of FaceTime, Zoom, Meet, Teams, WhatsApp, a phone call relayed from iPhone…).
/// With no call it simply listens to the room. Audio only: no screen output is registered, and no audio is
/// written to disk.
@MainActor final class MeetingRecorder: ObservableObject {
    /// Speaker labels in the transcript and summary.
    nonisolated static let roomLabel = "In the room"
    nonisolated static let callLabel = "On the call"
    /// Call apps Mamo recognizes, to name the note ("FaceTime call") and tell the person what it's hearing.
    nonisolated static let callApps: [(bundleID: String, name: String)] = [
        ("com.apple.FaceTime", "FaceTime"), ("us.zoom.xos", "Zoom"), ("com.microsoft.teams2", "Teams"),
        ("com.microsoft.teams", "Teams"), ("com.cisco.webexmeetingsapp", "Webex"), ("Cisco-Systems.Spark", "Webex"),
        ("net.whatsapp.WhatsApp", "WhatsApp"), ("com.skype.skype", "Skype"), ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.hnc.Discord", "Discord"), ("com.apple.iChat", "Messages"), ("ru.keepcoder.Telegram", "Telegram"),
        ("com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan", "Google Meet"), ("com.doximity.Doximity", "Doximity"),
    ]
    /// The call app open when notes started, if any.
    @Published private(set) var callApp: String?
    @Published private(set) var isRecording = false
    @Published private(set) var transcript = ""
    @Published private(set) var status = ""
    private var stream: SCStream?
    private var engine: AVAudioEngine?
    private var microphone: MeetingTranscriber?
    private var remote: MeetingTranscriber?
    private var output: MeetingAudioOutput?
    private var segments: [UUID: (Date, String, String)] = [:]
    private var started = Date()
    private var recordingID = UUID()
    private var limitReached = false

    func start() async throws {
        guard !isRecording else { return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw AssistantFailure("Allow Microphone access to take meeting notes.") }
        let speech = await Self.requestSpeechAuthorization()
        guard speech else { throw AssistantFailure("Allow Speech Recognition access to transcribe meeting notes.") }
        guard SFSpeechRecognizer(locale: Locale(identifier: "en-US"))?.supportsOnDeviceRecognition == true else {
            throw AssistantFailure("On-device English speech recognition is unavailable on this Mac.")
        }
        segments = [:]; transcript = ""; started = Date(); recordingID = UUID(); limitReached = false
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        callApp = Self.callApps.first { running.contains($0.bundleID) }?.name
        let id = recordingID
        let update: @Sendable (UUID, Date, String, String) -> Void = { [weak self] segment, date, source, text in
            Task { @MainActor [weak self] in
                guard let self, self.recordingID == id, !self.limitReached else { return }
                self.segments[segment] = (date, source, text)
                self.transcript = self.segments.values.sorted { $0.0 < $1.0 }.map {
                    "[\(Int($0.0.timeIntervalSince(self.started)))s \($0.1)] \($0.2)"
                }.joined(separator: "\n")
                if self.transcript.count > 200_000 {
                    self.limitReached = true
                    self.status = "The notes limit was reached. Stop and save these notes before starting another."
                    Task { await self.stop() }
                }
            }
        }
        let failure: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor in self?.status = message }
        }
        let mic = MeetingTranscriber(source: Self.roomLabel, update: update, failure: failure)
        microphone = mic
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { await stop(); throw AssistantFailure("No microphone is available.") }
        Self.installMicrophoneTap(on: input, format: format, transcriber: mic)
        self.engine = engine
        do { try engine.start() } catch {
            await stop()
            throw AssistantFailure("The microphone couldn’t start. Check Microphone access for Mamo in System Settings.")
        }

        // Everything the Mac plays except Mamo itself: the other side of any call, in any app or browser.
        // Needs Screen & System Audio Recording; without it, notes still work from the microphone alone.
        var computerSound = false
        if CGPreflightScreenCaptureAccess(),
           let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
           let display = content.displays.first {
            let other = MeetingTranscriber(source: Self.callLabel, update: update, failure: failure)
            remote = other
            let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.capturesAudio = true; config.excludesCurrentProcessAudio = true
            config.sampleRate = 16_000; config.channelCount = 1
            config.width = 2; config.height = 2
            let output = MeetingAudioOutput(transcriber: other, failure: failure)
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            do {
                try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: DispatchQueue(label: "FamilyIT.meeting.audio"))
                try await stream.startCapture()
                self.output = output; self.stream = stream
                computerSound = true
            } catch {
                other.finish(); other.cancel(); remote = nil
            }
        }
        do { try Task.checkCancellation() } catch { await stop(); throw error }
        isRecording = true
        status = Self.statusLine(callApp: callApp, computerSound: computerSound)
    }

    // These callbacks run on system background threads (the permission answer, the audio thread). Closures
    // written inside this main-actor class would be main-actor isolated, and Swift 6 traps when they're called
    // off the main thread, crashing Mamo as soon as notes start. Creating them in nonisolated functions avoids it.
    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    private nonisolated static func installMicrophoneTap(on input: AVAudioInputNode, format: AVAudioFormat, transcriber: MeetingTranscriber) {
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in transcriber.append(buffer) }
    }

    nonisolated static func statusLine(callApp: String?, computerSound: Bool) -> String {
        guard computerSound else {
            return "Taking notes from the microphone. To also hear the other side of calls, allow Screen & System Audio Recording for Mamo."
        }
        if let callApp { return "Taking notes from the microphone and your \(callApp) call." }
        return "Taking notes from the microphone and anything your Mac plays."
    }

    /// Title for the saved note: "Notes with Dr. Patel – Dec 9, 2026", "FaceTime call notes – Dec 9, 2026".
    nonisolated static func noteTitle(label: String?, callApp: String?, date: Date) -> String {
        let day = date.formatted(.dateTime.month(.abbreviated).day().year())
        if let label = label?.trimmingCharacters(in: .whitespaces), !label.isEmpty {
            return "Notes with \(label) – \(day)"
        }
        if let callApp { return "\(callApp) call notes – \(day)" }
        return "Conversation notes – \(day)"
    }

    // These callbacks run on system background threads (the permission answer, the audio thread). Closures
    // written inside this main-actor class would be main-actor isolated, and Swift 6 traps when they're called
    // off the main thread, crashing Mamo as soon as notes start. Creating them in nonisolated functions avoids it.
    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    private nonisolated static func installMicrophoneTap(on input: AVAudioInputNode, format: AVAudioFormat, transcriber: MeetingTranscriber) {
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in transcriber.append(buffer) }
    }

    func stop() async {
        isRecording = false
        engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil
        try? await stream?.stopCapture(); stream = nil; output = nil
        microphone?.finish(); remote?.finish()
        // Give Apple's final result callbacks a short opportunity to settle.
        try? await Task.sleep(for: .milliseconds(900))
        microphone?.cancel(); remote?.cancel(); microphone = nil; remote = nil
    }
    func clear() { recordingID = UUID(); transcript = ""; segments = [:]; status = ""; callApp = nil }
    var startedAt: Date { started }
}

private nonisolated final class MeetingAudioOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let transcriber: MeetingTranscriber
    let failure: @Sendable (String) -> Void
    init(transcriber: MeetingTranscriber, failure: @escaping @Sendable (String) -> Void) {
        self.transcriber = transcriber; self.failure = failure
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        transcriber.append(sampleBuffer)
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        failure("Call audio stopped being captured. The microphone is still listening; stop notes to save what was heard.")
    }
}

/// Rolls recognition requests every 45 seconds and preserves late final results by segment ID.
private nonisolated final class MeetingTranscriber: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var tasks: [SFSpeechRecognitionTask] = []
    private var timer: DispatchSourceTimer?
    private let source: String
    private let update: @Sendable (UUID, Date, String, String) -> Void
    private let failure: @Sendable (String) -> Void
    private var active = true
    private var currentID = UUID()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    init(source: String, update: @escaping @Sendable (UUID, Date, String, String) -> Void, failure: @escaping @Sendable (String) -> Void) {
        self.source = source; self.update = update; self.failure = failure
        roll()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "FamilyIT.speech.\(source)"))
        timer.schedule(deadline: .now() + 45, repeating: 45)
        timer.setEventHandler { [weak self] in self?.roll() }
        self.timer = timer; timer.resume()
    }
    private func roll() {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        request?.endAudio()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true; request.shouldReportPartialResults = true
        self.request = request
        let id = UUID(), date = Date(), source = source, update = update, failure = failure
        currentID = id
        guard let recognizer, recognizer.isAvailable else {
            failure("Speech recognition became unavailable. Some meeting notes may be incomplete."); return
        }
        tasks.removeAll { $0.state == .completed || $0.state == .canceling }
        tasks.append(recognizer.recognitionTask(with: request) { [weak self] result, error in
            if let result { update(id, date, source, result.bestTranscription.formattedString) }
            if error != nil, result == nil { failure("Some \(source.lowercased()) speech could not be transcribed. Notes may be incomplete.") }
            if result?.isFinal == true {
                DispatchQueue.global().async { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let shouldRoll = self.active && self.currentID == id
                    self.lock.unlock()
                    if shouldRoll { self.roll() }
                }
            }
        })
    }
    func append(_ buffer: AVAudioPCMBuffer) { lock.lock(); defer { lock.unlock() }; request?.append(buffer) }
    func append(_ buffer: CMSampleBuffer) { lock.lock(); defer { lock.unlock() }; request?.appendAudioSampleBuffer(buffer) }
    func finish() { lock.lock(); defer { lock.unlock() }; active = false; timer?.cancel(); timer = nil; request?.endAudio() }
    func cancel() { lock.lock(); defer { lock.unlock() }; tasks.forEach { $0.cancel() }; tasks = []; request = nil }
}
