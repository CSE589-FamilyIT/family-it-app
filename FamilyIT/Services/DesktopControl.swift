@preconcurrency import AppKit
@preconcurrency import ScreenCaptureKit
import ApplicationServices
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Maps between screenshot pixels (what the model sees) and global screen points (what CGEvent uses).
nonisolated struct ScreenGeometry: Equatable, Sendable {
    /// Main display bounds in global points (top-left origin, as CGEvent expects).
    let frame: CGRect
    let imageWidth: Int
    let imageHeight: Int

    /// Fits a display into the image size every current Claude model accepts without downscaling:
    /// at most 1456 px on the long edge and about 1.15 megapixels.
    init(frame: CGRect) {
        let scale = min(1, 1456 / max(frame.width, frame.height), (1_150_000 / (frame.width * frame.height)).squareRoot())
        self.frame = frame
        imageWidth = max(Int((frame.width * scale).rounded()), 1)
        imageHeight = max(Int((frame.height * scale).rounded()), 1)
    }

    func point(x: Double, y: Double) throws -> CGPoint {
        guard x.isFinite, y.isFinite, x >= 0, y >= 0, x <= Double(imageWidth), y <= Double(imageHeight) else {
            throw DesktopError("Coordinate (\(Int(x)), \(Int(y))) is outside the \(imageWidth)x\(imageHeight) screenshot.")
        }
        return CGPoint(x: frame.minX + x * frame.width / Double(imageWidth),
                       y: frame.minY + y * frame.height / Double(imageHeight))
    }

    func pixel(_ point: CGPoint) -> (x: Int, y: Int) {
        (Int(((point.x - frame.minX) * Double(imageWidth) / frame.width).rounded()),
         Int(((point.y - frame.minY) * Double(imageHeight) / frame.height).rounded()))
    }
}

/// What computer use needs from macOS, for Settings.
nonisolated struct ComputerUseAccess: Equatable, Sendable {
    var accessibility: Bool
    var screenRecording: Bool
    static var current: Self { .init(accessibility: AXIsProcessTrusted(), screenRecording: CGPreflightScreenCaptureAccess()) }
}

nonisolated struct DesktopError: Error, LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// xdotool-style key names ("Return", "cmd+c", "shift+Tab") → macOS virtual key code and modifier flags.
nonisolated enum KeyCombo {
    static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "super": .maskCommand, "meta": .maskCommand,
        "shift": .maskShift, "ctrl": .maskControl, "control": .maskControl,
        "alt": .maskAlternate, "option": .maskAlternate, "opt": .maskAlternate, "fn": .maskSecondaryFn
    ]
    static let keys: [String: CGKeyCode] = {
        var map: [String: CGKeyCode] = [
            "return": 36, "enter": 36, "tab": 48, "space": 49, "backspace": 51, "delete": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "page_up": 116, "pagedown": 121, "page_down": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
            "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
            "f10": 109, "f11": 103, "f12": 111,
            "minus": 27, "equal": 24, "plus": 24, "comma": 43, "period": 47, "slash": 44
        ]
        let ansi: [(String, CGKeyCode)] = [
            ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
            ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("1", 18), ("2", 19),
            ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("=", 24), ("9", 25), ("7", 26), ("-", 27), ("8", 28),
            ("0", 29), ("]", 30), ("o", 31), ("u", 32), ("[", 33), ("i", 34), ("p", 35), ("l", 37), ("j", 38),
            ("'", 39), ("k", 40), (";", 41), ("\\", 42), (",", 43), ("/", 44), ("n", 45), ("m", 46), (".", 47), ("`", 50)
        ]
        for (name, code) in ansi { map[name] = code }
        return map
    }()

    static func parse(_ combo: String) throws -> (key: CGKeyCode, flags: CGEventFlags) {
        let parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !last.isEmpty, parts.count <= 5 else { throw DesktopError("Unknown key “\(combo)”.") }
        var flags: CGEventFlags = []
        for part in parts.dropLast() {
            guard let flag = modifiers[part] else { throw DesktopError("Unknown modifier “\(part)” in “\(combo)”.") }
            flags.insert(flag)
        }
        guard let key = keys[last] else { throw DesktopError("Unknown key “\(last)”. Use names like Return, Tab, Escape, Left, cmd+c.") }
        return (key, flags)
    }

    static func flags(_ names: [String]) throws -> CGEventFlags {
        var flags: CGEventFlags = []
        for name in names {
            guard let flag = modifiers[name.lowercased()] else { throw DesktopError("Unknown modifier “\(name)”.") }
            flags.insert(flag)
        }
        return flags
    }
}

/// Screenshots, mouse and keyboard for Mamo's computer use. Every input is checked against hard blocks
/// here, in the app, so a confused or manipulated model still can't reach them.
@MainActor final class DesktopController {
    /// Stamped on every event Mamo posts, so the Esc-to-stop monitor can tell them from the person's keys.
    nonisolated static let eventMarker: Int64 = 0x4D414D4F // "MAMO"

    /// Apps Mamo never clicks or types into.
    static let blockedBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.apple.ScriptEditor2", "com.apple.Automator"
    ]
    /// System Settings windows Mamo never touches.
    static let blockedWindowTitles = ["Privacy & Security", "Users & Groups", "Passwords", "Login Items", "Touch ID & Password", "Lock Screen"]

    private(set) var geometry: ScreenGeometry?
    private let systemWide = AXUIElementCreateSystemWide()

    static var permissionsProblem: String? {
        if !AXIsProcessTrusted() { return "Allow Accessibility access for Mamo in System Settings → Privacy & Security → Accessibility, then try again." }
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            return "Allow Screen Recording for Mamo in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen Mamo."
        }
        return nil
    }

    /// JPEG of the main display, Mamo's own windows excluded.
    func screenshot() async throws -> (jpeg: Data, geometry: ScreenGeometry) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw DesktopError("No display found.")
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let geometry = ScreenGeometry(frame: CGDisplayBounds(display.displayID))
        let config = SCStreamConfiguration()
        config.width = geometry.imageWidth
        config.height = geometry.imageHeight
        config.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw DesktopError("Could not encode the screenshot.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw DesktopError("Could not encode the screenshot.") }
        self.geometry = geometry
        return (data as Data, geometry)
    }

    private func currentGeometry() throws -> ScreenGeometry {
        guard let geometry else { throw DesktopError("Take a screenshot first so coordinates match the screen.") }
        return geometry
    }

    // MARK: Mouse

    func click(x: Double, y: Double, button: String, count: Int, modifiers: [String]) throws {
        let point = try currentGeometry().point(x: x, y: y)
        try checkTarget(at: point)
        let flags = try KeyCombo.flags(modifiers)
        let (down, up, mouse): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case "right": (.rightMouseDown, .rightMouseUp, .right)
        case "middle": (.otherMouseDown, .otherMouseUp, .center)
        default: (.leftMouseDown, .leftMouseUp, .left)
        }
        post(mouseType: .mouseMoved, at: point, button: mouse, flags: [])
        for clickState in 1...max(1, min(count, 3)) {
            for type in [down, up] {
                guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: mouse) else { continue }
                event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
                event.flags = flags
                Self.send(event)
            }
        }
    }

    func move(x: Double, y: Double) throws {
        post(mouseType: .mouseMoved, at: try currentGeometry().point(x: x, y: y), button: .left, flags: [])
    }

    func drag(fromX: Double, fromY: Double, toX: Double, toY: Double) async throws {
        let geometry = try currentGeometry()
        let start = try geometry.point(x: fromX, y: fromY), end = try geometry.point(x: toX, y: toY)
        try checkTarget(at: start)
        try checkTarget(at: end)
        post(mouseType: .mouseMoved, at: start, button: .left, flags: [])
        post(mouseType: .leftMouseDown, at: start, button: .left, flags: [])
        for step in 1...12 {
            let t = Double(step) / 12
            post(mouseType: .leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t), button: .left, flags: [])
            try await Task.sleep(for: .milliseconds(15))
        }
        post(mouseType: .leftMouseUp, at: end, button: .left, flags: [])
    }

    func scroll(x: Double, y: Double, direction: String, amount: Int) throws {
        post(mouseType: .mouseMoved, at: try currentGeometry().point(x: x, y: y), button: .left, flags: [])
        let lines = Int32(max(1, min(amount, 25)))
        let (vertical, horizontal): (Int32, Int32) = switch direction {
        case "up": (lines, 0)
        case "down": (-lines, 0)
        case "left": (0, lines)
        case "right": (0, -lines)
        default: throw DesktopError("Scroll direction must be up, down, left or right.")
        }
        if let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0) {
            Self.send(event)
        }
    }

    func cursorPosition() throws -> (x: Int, y: Int) {
        try currentGeometry().pixel(CGEvent(source: nil)?.location ?? .zero)
    }

    private func post(mouseType: CGEventType, at point: CGPoint, button: CGMouseButton, flags: CGEventFlags) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: mouseType, mouseCursorPosition: point, mouseButton: button) else { return }
        event.flags = flags
        Self.send(event)
    }

    private static func send(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: eventMarker)
        event.post(tap: .cghidEventTap)
    }

    // MARK: Keyboard

    func type(_ text: String) async throws {
        try checkFocusedTarget()
        let lines = text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let units = Array(line.utf16)
            var start = 0
            while start < units.count {
                let chunk = Array(units[start..<min(start + 16, units.count)])
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    Self.send(event)
                }
                start += 16
                try await Task.sleep(for: .milliseconds(8))
            }
            if index < lines.count - 1 { try press("Return", repeat: 1) }
        }
    }

    func press(_ combo: String, repeat count: Int) throws {
        let (key, flags) = try KeyCombo.parse(combo)
        try checkFrontmostApp()
        for _ in 0..<max(1, min(count, 20)) {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { continue }
                event.flags = flags
                Self.send(event)
            }
        }
    }

    // MARK: Hard blocks

    private func checkTarget(at point: CGPoint) throws {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &found) == .success, let element = found else {
            return // Nothing readable there (desktop, some games): allow.
        }
        try check(element)
    }

    private func checkFocusedTarget() throws {
        try checkFrontmostApp()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let value = focused, CFGetTypeID(value) == AXUIElementGetTypeID() else { return }
        try check(value as! AXUIElement)
    }

    private func checkFrontmostApp() throws {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return } // Keys go to the app below Mamo's panel.
        if Self.blockedBundleIDs.contains(app.bundleIdentifier ?? "") {
            throw DesktopError("Mamo doesn’t control \(app.localizedName ?? "that app"). Ask the person to do this step themselves.")
        }
    }

    private func check(_ element: AXUIElement) throws {
        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success {
            if pid == ProcessInfo.processInfo.processIdentifier { throw DesktopError("That is Mamo’s own window. Mamo can’t press its own buttons.") }
            let app = NSRunningApplication(processIdentifier: pid)
            if Self.blockedBundleIDs.contains(app?.bundleIdentifier ?? "") {
                throw DesktopError("Mamo doesn’t control \(app?.localizedName ?? "that app"). Ask the person to do this step themselves.")
            }
        }
        if string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
            throw DesktopError("That is a password field. Mamo never enters passwords. Ask the person to type it themselves.")
        }
        var window: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &window) == .success,
           let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
           let title = string(window as! AXUIElement, kAXTitleAttribute),
           Self.blockedWindowTitles.contains(where: { title.localizedCaseInsensitiveContains($0) }) {
            throw DesktopError("Mamo doesn’t change \(title) settings. Ask the person or their family to do this step.")
        }
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
