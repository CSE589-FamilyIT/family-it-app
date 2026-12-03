@preconcurrency import AVFoundation
import Foundation

@MainActor protocol SpeechOutput: AnyObject {
    func speak(_ text: String, onFinish: @escaping () -> Void)
    func stop()
}

/// Speaks assistant responses. Uses the on-device neural voice when it is
/// selected and running, otherwise the best installed system voice. If the
/// neural voice fails mid-response, the rest is spoken by the system voice so
/// the person never loses an instruction.
@MainActor
final class SpeechSynthesizerService: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate, SpeechOutput {
    enum Engine: String { case natural, system }

    private let synthesizer = AVSpeechSynthesizer()
    private let neural: NeuralVoiceService
    private var finishHandler: (() -> Void)?
    private var activeUtterance: ObjectIdentifier?
    private var neuralTask: Task<Void, Never>?
    private var generation = UUID()
    private var player: AVAudioPlayer?
    private var playbackFinished: CheckedContinuation<Void, Never>?

    init(neural: NeuralVoiceService = .shared) {
        self.neural = neural
        super.init()
        synthesizer.delegate = self
    }

    static var selectedEngine: Engine {
        Engine(rawValue: UserDefaults.standard.string(forKey: "voiceEngine") ?? "") ?? .natural
    }

    func speak(_ text: String, onFinish: @escaping () -> Void) {
        stop()
        let preferences = UserDefaults.standard
        guard preferences.object(forKey: "voiceEnabled") == nil || preferences.bool(forKey: "voiceEnabled") else {
            onFinish()
            return
        }
        let spoken = SpokenText.prepare(text)
        guard !spoken.isEmpty else { onFinish(); return }
        finishHandler = onFinish

        if Self.selectedEngine == .natural, neural.isReady {
            let current = UUID()
            generation = current
            neuralTask = Task { [weak self] in await self?.speakNaturally(spoken, generation: current) }
        } else {
            speakWithSystemVoice(spoken)
        }
    }

    func stop() {
        generation = UUID()
        neuralTask?.cancel(); neuralTask = nil
        player?.stop(); player = nil
        playbackFinished?.resume(); playbackFinished = nil
        activeUtterance = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        finishHandler = nil
    }

    // MARK: Neural voice

    private func speakNaturally(_ text: String, generation current: UUID) async {
        let chunks = SpokenText.chunks(text)
        let preferences = UserDefaults.standard
        let voice = preferences.string(forKey: "naturalVoice") ?? NeuralVoiceService.defaultVoice
        let speed = Self.naturalSpeed(fromSystemRate: preferences.double(forKey: "voiceSpeed"))
        let neural = self.neural

        // Synthesize the next sentence while the current one plays.
        var upcoming: Task<Data, Error>? = Task { try await neural.synthesize(chunks[0], voice: voice, speed: speed) }
        for index in chunks.indices {
            guard generation == current, !Task.isCancelled, let pending = upcoming else { upcoming?.cancel(); return }
            let audio: Data
            do { audio = try await pending.value } catch {
                guard generation == current else { return }
                speakWithSystemVoice(chunks[index...].joined(separator: " "))
                return
            }
            upcoming = index + 1 < chunks.count
                ? Task { try await neural.synthesize(chunks[index + 1], voice: voice, speed: speed) }
                : nil
            guard generation == current else { upcoming?.cancel(); return }
            await play(audio)
        }
        guard generation == current else { return }
        complete()
    }

    private func play(_ audio: Data) async {
        guard let next = try? AVAudioPlayer(data: audio) else { return }
        next.delegate = self
        player = next
        await withCheckedContinuation { continuation in
            playbackFinished = continuation
            if !next.play() { playbackFinished = nil; continuation.resume() }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == finished else { return }
            self.player = nil
            self.playbackFinished?.resume(); self.playbackFinished = nil
        }
    }

    /// Maps the existing system-voice slider (0.25…0.55, default 0.42) onto Kokoro speed.
    static func naturalSpeed(fromSystemRate rate: Double) -> Double {
        let systemRate = rate == 0 ? 0.42 : rate
        return min(max(1.0 + (systemRate - 0.42) * 2.0, 0.65), 1.3)
    }

    private func complete() {
        let handler = finishHandler
        finishHandler = nil
        handler?()
    }

    // MARK: System voice

    private func speakWithSystemVoice(_ text: String) {
        let preferences = UserDefaults.standard
        let utterance = AVSpeechUtterance(string: text)
        activeUtterance = ObjectIdentifier(utterance)
        let speed = preferences.double(forKey: "voiceSpeed")
        utterance.rate = speed == 0 ? 0.42 : Float(min(max(speed, 0.25), 0.55))
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.postUtteranceDelay = 0.05
        let identifier = preferences.string(forKey: "voiceIdentifier") ?? ""
        utterance.voice = AVSpeechSynthesisVoice(identifier: identifier) ?? Self.bestSystemVoice()
        synthesizer.speak(utterance)
    }

    /// Prefers Premium, then Enhanced, US English voices over the compact defaults.
    static func bestSystemVoice() -> AVSpeechSynthesisVoice? {
        let english = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice)
        }
        return english.max { lhs, rhs in
            (lhs.quality.rawValue, lhs.language == "en-US" ? 1 : 0) < (rhs.quality.rawValue, rhs.language == "en-US" ? 1 : 0)
        } ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let identifier = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance == identifier else { return }
            self.activeUtterance = nil
            self.complete()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let identifier = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard self?.activeUtterance == identifier else { return }
            self?.finishHandler = nil
            self?.activeUtterance = nil
        }
    }
}
