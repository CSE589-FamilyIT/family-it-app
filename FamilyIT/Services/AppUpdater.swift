import AppKit
import Foundation
import ServiceManagement

/// Release feed published next to the DMG by Scripts/release.sh (M3).
nonisolated struct AppRelease: Codable, Equatable, Sendable {
    let version: String
    let build: String?
    let url: URL
    let notes: String?
    let minimumSystemVersion: String?
}

/// Checks the release feed on launch and once a day. Installing is one click: it opens the
/// notarized DMG; the person drags the new app over the old one (permissions are kept because
/// every release is signed with the same Developer ID).
@MainActor final class AppUpdater: ObservableObject {
    static let defaultFeed = URL(string: "https://mamo.app/appcast.json")!
    @Published private(set) var available: AppRelease?
    @Published private(set) var lastChecked: Date?
    private let feed: URL
    private let currentVersion: String
    private let transport: any CareTransport
    private var timer: Task<Void, Never>?

    init(feed: URL? = nil, currentVersion: String = CareLink.appVersion, transport: any CareTransport = URLSessionCareTransport()) {
        self.feed = feed
            ?? (Bundle.main.object(forInfoDictionaryKey: "FamilyITUpdateFeedURL") as? String).flatMap(URL.init(string:))
            ?? Self.defaultFeed
        self.currentVersion = currentVersion
        self.transport = transport
    }

    func start() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(86_400))
            }
        }
    }

    func check() async {
        do {
            let (data, status) = try await transport.send(URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
            guard status == 200 else { return }
            let release = try JSONDecoder().decode(AppRelease.self, from: data)
            lastChecked = Date()
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            let supported = release.minimumSystemVersion.map { !Self.isNewer($0, than: osVersion) } ?? true
            available = supported && Self.isNewer(release.version, than: currentVersion) && release.url.scheme == "https" ? release : nil
        } catch {}
    }

    func install() {
        guard let available else { return }
        NSWorkspace.shared.open(available.url)
    }

    /// Numeric dotted-version comparison ("1.10" > "1.9"). Non-numeric parts count as 0.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] { v.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 } }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

/// "Start Family IT when I log in" so help and family updates stay available.
@MainActor enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    @discardableResult
    static func set(_ enabled: Bool) -> Bool {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return true
        } catch { return false }
    }
}
