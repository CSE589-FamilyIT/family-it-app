import CryptoKit
import Darwin
import Foundation
import NaturalLanguage

/// On-device neural voice (Kokoro-82M) served by a tiny local sidecar.
///
/// Model files are downloaded once into Application Support after an explicit
/// request in Settings and verified by SHA-256. The sidecar binds to 127.0.0.1
/// only, requires a per-launch secret, and exits when Family IT exits. Spoken
/// text never leaves the Mac.
@MainActor final class NeuralVoiceService: ObservableObject {
    static let shared = NeuralVoiceService()

    enum State: Equatable {
        case notInstalled
        case downloading(Double)
        case installed
        case starting
        case ready
        case unavailable(String)
    }

    struct Voice: Identifiable, Hashable {
        let id: String
        let label: String
    }

    static let voices: [Voice] = [
        Voice(id: "af_heart", label: "Heart — warm, friendly (US)"),
        Voice(id: "af_bella", label: "Bella — bright, upbeat (US)"),
        Voice(id: "af_nicole", label: "Nicole — soft, calm (US)"),
        Voice(id: "af_sarah", label: "Sarah — clear, steady (US)"),
        Voice(id: "am_michael", label: "Michael — relaxed (US)"),
        Voice(id: "am_fenrir", label: "Fenrir — deep (US)"),
        Voice(id: "am_puck", label: "Puck — playful (US)"),
        Voice(id: "bf_emma", label: "Emma — gentle (UK)"),
        Voice(id: "bm_george", label: "George — classic (UK)"),
        Voice(id: "bm_fable", label: "Fable — storyteller (UK)")
    ]
    static let defaultVoice = "af_heart"

    private struct ModelFile {
        let name: String
        let url: URL
        let sha256: String
        let approximateBytes: Int64
    }

    private static let files: [ModelFile] = [
        ModelFile(name: "kokoro-v1.0.onnx",
                  url: URL(string: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx")!,
                  sha256: "7d5df8ecf7d4b1878015a32686053fd0eebe2bc377234608764cc0ef3636a6c5",
                  approximateBytes: 325_532_387),
        ModelFile(name: "voices-v1.0.bin",
                  url: URL(string: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin")!,
                  sha256: "bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d",
                  approximateBytes: 28_214_398)
    ]

    @Published private(set) var state: State = .notInstalled

    var isReady: Bool { state == .ready }
    var statusText: String {
        switch state {
        case .notInstalled: "Not downloaded yet (about 350 MB, one time)."
        case let .downloading(progress): "Downloading natural voice… \(Int(progress * 100))%"
        case .installed: "Downloaded. Starting soon."
        case .starting: "Starting natural voice… (first start can take a minute)"
        case .ready: "Natural voice is ready. Runs entirely on this Mac."
        case let .unavailable(reason): reason
        }
    }

    private var process: Process?
    private var keepAlive: FileHandle?
    private var port: Int?
    private var token = ""
    private var startTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?

    private init() {
        state = Self.filesPresent ? .installed : .notInstalled
        terminationObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { NeuralVoiceService.shared.shutdown() } }
    }

    // MARK: Files

    static var modelDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FamilyIT/Voice", isDirectory: true)
    }
    private static func path(_ file: ModelFile) -> URL { modelDirectory.appendingPathComponent(file.name) }
    private static var filesPresent: Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: path($0).path) }
    }

    /// Downloads and verifies the model, then starts the voice.
    func install() {
        guard installTask == nil else { return }
        if case .ready = state { return }
        installTask = Task { [weak self] in
            guard let self else { return }
            defer { installTask = nil }
            do {
                try FileManager.default.createDirectory(at: Self.modelDirectory, withIntermediateDirectories: true)
                let total = Self.files.reduce(0) { $0 + $1.approximateBytes }
                var completed: Int64 = 0
                for file in Self.files {
                    let destination = Self.path(file)
                    if FileManager.default.fileExists(atPath: destination.path),
                       await Self.sha256(of: destination) == file.sha256 {
                        completed += file.approximateBytes
                        continue
                    }
                    state = .downloading(Double(completed) / Double(total))
                    let base = completed
                    let temporary = try await Downloader.download(file.url) { [weak self] fraction in
                        let overall = (Double(base) + fraction * Double(file.approximateBytes)) / Double(total)
                        Task { @MainActor in self?.state = .downloading(min(overall, 1)) }
                    }
                    guard await Self.sha256(of: temporary) == file.sha256 else {
                        try? FileManager.default.removeItem(at: temporary)
                        throw VoiceError.checksum
                    }
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: temporary, to: destination)
                    completed += file.approximateBytes
                }
                state = .installed
                await start()
            } catch {
                state = .unavailable((error as? VoiceError)?.message
                    ?? "The natural voice could not be downloaded. Check your internet connection and try again.")
            }
        }
    }

    private nonisolated static func sha256(of url: URL) async -> String {
        await Task.detached(priority: .utility) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    // MARK: Sidecar lifecycle

    /// Starts the voice when the model is already downloaded. Safe to call repeatedly.
    func startIfInstalled() {
        guard Self.filesPresent else { return }
        Task { await start() }
    }

    func start() async {
        if process?.isRunning == true, port != nil { state = .ready; return }
        if let startTask { await startTask.value; return }
        let task = Task { await launch() }
        startTask = task
        await task.value
        startTask = nil
    }

    private func launch() async {
        guard Self.filesPresent else { state = .notInstalled; return }
        guard let script = Bundle.main.url(forResource: "familyit_voice_server", withExtension: "py") else {
            state = .unavailable("The natural voice helper is missing from this build.")
            return
        }
        guard let uv = Self.locateUV() else {
            state = .unavailable("Natural voice needs the free “uv” tool. Install it with: brew install uv — then reopen Family IT.")
            return
        }
        state = .starting
        shutdown(resetState: false)

        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = uv
        child.arguments = ["run", "--quiet", "--script", script.path,
                           "--model", Self.path(Self.files[0]).path,
                           "--voices", Self.path(Self.files[1]).path]
        child.currentDirectoryURL = Self.modelDirectory
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        for key in Array(env.keys) where key.hasSuffix("API_KEY") || key.hasSuffix("TOKEN") { env.removeValue(forKey: key) }
        child.environment = env

        let secret = UUID().uuidString
        do { try child.run() } catch {
            state = .unavailable("The natural voice could not start. Using the system voice instead.")
            return
        }
        process = child
        keepAlive = input.fileHandleForWriting
        token = secret
        try? input.fileHandleForWriting.write(contentsOf: Data((secret + "\n").utf8))

        // First launch may need uv to fetch Python packages; allow a few minutes.
        let announced = await Self.readPort(from: output.fileHandleForReading, timeout: 240)
        guard process === child, child.isRunning, let announced else {
            if process === child {
                shutdown(resetState: false)
                state = .unavailable("The natural voice did not start in time. Using the system voice instead.")
            }
            return
        }
        port = announced
        state = .ready
        child.terminationHandler = { [weak self] ended in
            Task { @MainActor in
                guard let self, self.process === ended else { return }
                self.process = nil; self.port = nil; self.keepAlive = nil
                self.state = Self.filesPresent ? .installed : .notInstalled
            }
        }
    }

    private nonisolated static func readPort(from handle: FileHandle, timeout: TimeInterval) async -> Int? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(nil) }
            DispatchQueue.global(qos: .userInitiated).async {
                var buffer = Data()
                while true {
                    let bytes = handle.availableData
                    if bytes.isEmpty { once.resume(nil); return }
                    buffer.append(bytes)
                    if let newline = buffer.firstIndex(of: 0x0A) {
                        let object = try? JSONSerialization.jsonObject(with: buffer[..<newline]) as? [String: Any]
                        once.resume(object?["port"] as? Int)
                        // Keep draining so the sidecar never blocks on a full pipe.
                        while !handle.availableData.isEmpty {}
                        return
                    }
                }
            }
        }
    }

    private nonisolated final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Int?, Never>?
        init(_ continuation: CheckedContinuation<Int?, Never>) { self.continuation = continuation }
        func resume(_ value: Int?) {
            lock.lock(); let pending = continuation; continuation = nil; lock.unlock()
            pending?.resume(returning: value)
        }
    }

    private static func locateUV() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/uv", "\(home)/.cargo/bin/uv", "/opt/homebrew/bin/uv", "/usr/local/bin/uv"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    func shutdown() { shutdown(resetState: true) }

    private func shutdown(resetState: Bool) {
        let running = process
        process = nil; port = nil
        try? keepAlive?.close(); keepAlive = nil
        if let running, running.isRunning {
            running.terminate()
            let pid = running.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if running.isRunning { kill(pid, SIGKILL) } }
        }
        if resetState, state == .ready || state == .starting {
            state = Self.filesPresent ? .installed : .notInstalled
        }
    }

    // MARK: Synthesis

    /// Returns 24 kHz mono WAV data for one short passage.
    func synthesize(_ text: String, voice: String, speed: Double) async throws -> Data {
        guard let port, state == .ready else { throw VoiceError.notReady }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/speak")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-FamilyIT-Token")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "voice": voice, "speed": speed])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { throw VoiceError.synthesis }
        return data
    }

    enum VoiceError: Error {
        case notReady, synthesis, checksum
        var message: String {
            switch self {
            case .checksum: "The downloaded voice did not pass its safety check. Please try again."
            case .notReady, .synthesis: "The natural voice is not available right now."
            }
        }
    }
}

/// Download with progress reporting; returns a temporary file the caller owns.
private nonisolated enum Downloader {
    static func download(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let box = ObservationBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                    box.observation?.invalidate()
                    if let error { continuation.resume(throwing: error); return }
                    guard let location, (response as? HTTPURLResponse)?.statusCode == 200 else {
                        continuation.resume(throwing: URLError(.badServerResponse)); return
                    }
                    let kept = FileManager.default.temporaryDirectory
                        .appendingPathComponent("familyit-voice-\(UUID().uuidString)")
                    do {
                        try FileManager.default.moveItem(at: location, to: kept)
                        continuation.resume(returning: kept)
                    } catch { continuation.resume(throwing: error) }
                }
                box.task = task
                box.observation = task.progress.observe(\.fractionCompleted) { value, _ in
                    progress(value.fractionCompleted)
                }
                task.resume()
            }
        } onCancel: { box.task?.cancel() }
    }

    private nonisolated final class ObservationBox: @unchecked Sendable {
        var task: URLSessionDownloadTask?
        var observation: NSKeyValueObservation?
    }
}

/// Prepares assistant text for a natural spoken delivery and splits it into
/// sentence-sized chunks so playback can start while later chunks synthesize.
nonisolated enum SpokenText {
    static func prepare(_ text: String) -> String {
        var spoken = text
        spoken = spoken.replacingOccurrences(of: #"https?://\S+"#, with: "the link", options: .regularExpression)
        spoken = spoken.replacingOccurrences(of: #"[*_`#>]+"#, with: "", options: .regularExpression)
        spoken = spoken.replacingOccurrences(of: "→", with: ", then ")
        spoken = spoken.replacingOccurrences(of: "&", with: " and ")
        spoken = spoken.replacingOccurrences(of: "…", with: "...")
        spoken = spoken.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return spoken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func chunks(_ text: String, maxLength: Int = 220) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { sentences.append(sentence) }
            return true
        }
        if sentences.isEmpty, !text.isEmpty { sentences = [text] }
        // Split very long sentences at commas/semicolons so the first sound comes quickly.
        return sentences.flatMap { sentence -> [String] in
            guard sentence.count > maxLength else { return [sentence] }
            var parts: [String] = [], current = ""
            for piece in sentence.split(separator: ",", omittingEmptySubsequences: true) {
                let candidate = current.isEmpty ? String(piece) : current + "," + piece
                if candidate.count > maxLength, !current.isEmpty {
                    parts.append(current.trimmingCharacters(in: .whitespaces) + ",")
                    current = String(piece)
                } else { current = candidate }
            }
            if !current.isEmpty { parts.append(current.trimmingCharacters(in: .whitespaces)) }
            return parts
        }
    }
}
