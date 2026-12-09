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

    /// Apps Mamo never opens, clicks or types into: shells and code tools, password managers, remote-control
    /// apps scammers ask people to install, installers, and system tools that can run scripts or erase disks.
    static let blockedBundleIDs: Set<String> = [
        // Shells, scripting and developer tools
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp", "com.mitchellh.ghostty",
        "org.alacritty", "net.kovidgoyal.kitty", "co.zeit.hyper", "com.github.wez.wezterm", "com.apple.ScriptEditor2",
        "com.apple.Automator", "com.apple.shortcuts", "com.apple.dt.Xcode", "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92", "com.sublimetext.4", "com.panic.Nova",
        // Passwords and keys
        "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx", "com.bitwarden.desktop", "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal",
        "com.dashlane.Dashlane", "org.keepassxc.keepassxc", "in.sinew.Enpass-Desktop", "com.nordpass.macos.NordPass",
        // Remote control (common in tech-support scams)
        "com.teamviewer.TeamViewer", "com.philandro.anydesk", "com.apple.ScreenSharing", "com.logmein.GoToAssist",
        "com.splashtop.Splashtop-Streamer", "com.connectwise.ScreenConnect", "com.rustdesk.RustDesk",
        // System tools: installers, disks, processes, accounts
        "com.apple.installer", "com.apple.DiskUtility", "com.apple.ActivityMonitor", "com.apple.MigrationAssistant",
        "com.apple.BootCampAssistant", "com.apple.DirectoryUtility", "com.apple.KeychainCircle", "com.apple.Console"
    ]
    nonisolated static let systemSettingsBundleID = "com.apple.systempreferences"
    /// System Settings pages Mamo never touches, by their ExtensionKit bundle; titles come from each bundle in every language.
    static let blockedSettingsExtensions = ["SecurityPrivacyExtension", "UsersGroups", "LoginItems", "Touch ID & Password",
                                            "LockScreen", "Sharing", "InternetAccountsSettingsExtension", "PasswordsSettingsExtension",
                                            "FileVault", "AppleIDSettings"]
    /// English fallbacks (also catch pages whose bundle isn't found on this macOS version).
    static let blockedWindowTitlesEnglish = ["Privacy & Security", "Users & Groups", "Passwords", "Login Items",
                                             "Touch ID & Password", "Lock Screen", "Sharing", "Internet Accounts", "FileVault"]
    /// Every blocked page title in every language this Mac has, loaded once.
    static let blockedWindowTitles: [String] = {
        var titles = Set(blockedWindowTitlesEnglish)
        for name in blockedSettingsExtensions {
            let url = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/\(name).appex")
            guard let bundle = Bundle(url: url) else { continue }
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let value = bundle.localizedInfoDictionary?[key] as? String { titles.insert(value) }
            }
            if let path = bundle.path(forResource: "InfoPlist", ofType: "loctable"),
               let table = NSDictionary(contentsOfFile: path) as? [String: [String: Any]] {
                for strings in table.values {
                    if let value = strings["CFBundleDisplayName"] as? String { titles.insert(value) }
                }
            }
        }
        return titles.filter { $0.count >= 4 }.sorted()
    }()
    /// Keys that delete files in Finder (Move to Trash, Empty Trash) or force-quit.
    static let blockedKeyCombos: [(key: CGKeyCode, flags: CGEventFlags)] = [
        (51, .maskCommand), (51, [.maskCommand, .maskShift]), (51, [.maskCommand, .maskShift, .maskAlternate]),
        (51, [.maskCommand, .maskAlternate]), (117, .maskCommand), (53, [.maskCommand, .maskAlternate])
    ]

    /// Set by Esc: stops typing and dragging mid-way, not just between tool calls.
    static var cancelled = false

    /// Whether `name` is one of the blocked apps, by its installed name.
    static func isBlockedApp(named name: String) -> Bool {
        let wanted = name.lowercased().replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces)
        let blockedNames: Set<String> = ["terminal", "keychain access", "passwords", "1password", "script editor", "automator",
                                         "shortcuts", "activity monitor", "disk utility", "teamviewer", "anydesk",
                                         "screen sharing", "installer", "migration assistant", "xcode", "console"]
        if blockedNames.contains(wanted) { return true }
        for id in blockedBundleIDs {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            if url.deletingPathExtension().lastPathComponent.lowercased() == wanted { return true }
        }
        return false
    }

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
            if Self.cancelled { post(mouseType: .leftMouseUp, at: start, button: .left, flags: []); throw CancellationError() }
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
        let lines = text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            // Return can move focus (submit a form, open an app from Spotlight): check again before every line.
            try checkFocusedTarget()
            let units = Array(line.utf16)
            var start = 0
            while start < units.count {
                if Self.cancelled { throw CancellationError() }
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
        let modifiers = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        if Self.blockedKeyCombos.contains(where: { $0.key == key && $0.flags == modifiers }) {
            throw DesktopError("That shortcut deletes files or force-quits apps. Mamo doesn’t do that; ask the person.")
        }
        // Same checks as typing: keys can type a password one letter at a time or flip a blocked setting.
        try checkFocusedTarget()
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
        // The window under the point, from the window server: works even where Accessibility can't read the app.
        if let owner = Self.windowOwner(at: point) {
            if owner == ProcessInfo.processInfo.processIdentifier { throw DesktopError("That is Mamo’s own window. Mamo can’t press its own buttons.") }
            try checkApp(NSRunningApplication(processIdentifier: owner))
        }
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &found) == .success, let element = found else {
            return // Accessibility can't read it (desktop, some games); the window owner was checked above.
        }
        try check(element)
        if string(element, kAXSubroleAttribute) == "AXTrashDockItem" {
            throw DesktopError("That is the Trash. Mamo doesn’t delete files; ask the person.")
        }
    }

    /// Process that owns the frontmost normal window containing `point` (global top-left coordinates).
    private static func windowOwner(at point: CGPoint) -> pid_t? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            if rect.contains(point) { return pid }
        }
        return nil
    }

    private func checkApp(_ app: NSRunningApplication?) throws {
        if Self.blockedBundleIDs.contains(app?.bundleIdentifier ?? "") {
            throw DesktopError("Mamo doesn’t control \(app?.localizedName ?? "that app"). Ask the person to do this step themselves.")
        }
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
        try checkApp(app)
    }

    private func check(_ element: AXUIElement) throws {
        var pid: pid_t = 0
        var isSystemSettings = false
        if AXUIElementGetPid(element, &pid) == .success {
            if pid == ProcessInfo.processInfo.processIdentifier { throw DesktopError("That is Mamo’s own window. Mamo can’t press its own buttons.") }
            let app = NSRunningApplication(processIdentifier: pid)
            try checkApp(app)
            isSystemSettings = app?.bundleIdentifier == Self.systemSettingsBundleID
        }
        if string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
            throw DesktopError("That is a password field. Mamo never enters passwords. Ask the person to type it themselves.")
        }
        var window: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &window) == .success,
           let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
           isSystemSettings, let title = string(window as! AXUIElement, kAXTitleAttribute),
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
