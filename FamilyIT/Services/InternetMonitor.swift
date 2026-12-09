import Foundation
import Network

/// Whether this Mac can reach the internet. `isOnline` is the system's quick answer (a usable network
/// route exists); `check()` confirms it with one small request, which also catches a Wi-Fi network
/// that is joined but has no working internet (router down, hotel sign-in page).
nonisolated final class InternetMonitor: @unchecked Sendable {
    static let shared = InternetMonitor()

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var satisfied = true
    private var listeners: [UUID: @Sendable (Bool) -> Void] = [:]

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in self?.update(path.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "mamo.internet-monitor"))
    }

    var isOnline: Bool { lock.withLock { satisfied } }

    /// Called on a background queue whenever online/offline changes. Returns a token for `removeListener`.
    @discardableResult
    func onChange(_ listener: @escaping @Sendable (Bool) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { listeners[id] = listener }
        return id
    }

    func removeListener(_ id: UUID) { _ = lock.withLock { listeners.removeValue(forKey: id) } }

    private func update(_ value: Bool) {
        let changed: [@Sendable (Bool) -> Void]? = lock.withLock {
            guard satisfied != value else { return nil }
            satisfied = value
            return Array(listeners.values)
        }
        changed?.forEach { $0(value) }
    }

    /// True only if a real request gets through. Apple's captive-portal check page returns "Success".
    func check(timeout: TimeInterval = 4) async -> Bool {
        guard isOnline else { return false }
        var request = URLRequest(url: URL(string: "http://captive.apple.com/hotspot-detect.html")!, timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return String(decoding: data, as: UTF8.self).contains("Success")
    }
}
