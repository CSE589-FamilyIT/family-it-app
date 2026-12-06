import AppKit
import SwiftUI

/// Mamo brand palette (from heymamo brand tokens).
enum MamoColors {
    /// Teal #113C42: logo, primary text, primary buttons.
    static let brand = Color(red: 0x11 / 255, green: 0x3C / 255, blue: 0x42 / 255)
    /// Soft teal #2B4C51: secondary text.
    static let muted = Color(red: 0x2B / 255, green: 0x4C / 255, blue: 0x51 / 255)
    /// Alert red #A02424: errors and the stop state.
    static let accent = Color(red: 0xA0 / 255, green: 0x24 / 255, blue: 0x24 / 255)
    /// Sand #EDEBE2: window background.
    static let warmBackground = Color(red: 0xED / 255, green: 0xEB / 255, blue: 0xE2 / 255)
    static let strongText = brand
    /// Sun #EEDC5B: friendly highlight.
    static let sun = Color(red: 0xEE / 255, green: 0xDC / 255, blue: 0x5B / 255)
    /// Blush #E4B9AE: warm secondary highlight.
    static let blush = Color(red: 0xE4 / 255, green: 0xB9 / 255, blue: 0xAE / 255)
    /// Line #D2D3CB: dividers and hairlines.
    static let line = Color(red: 0xD2 / 255, green: 0xD3 / 255, blue: 0xCB / 255)

    // Design-system names (mamo tokens.json). coal/sand/yellow/pink/hairline are the colors above.
    static let coal = brand
    static let sand = warmBackground
    static let yellow = sun
    static let pink = blush
    static let hairline = line
    /// #0A2A2F: pressed fill of coal buttons.
    static let coalPressed = Color(red: 0x0A / 255, green: 0x2A / 255, blue: 0x2F / 255)
    /// #D8C64A: pressed fill of yellow buttons.
    static let yellowPressed = Color(red: 0xD8 / 255, green: 0xC6 / 255, blue: 0x4A / 255)
    /// #6B7C7E: label of a disabled control.
    static let disabledText = Color(red: 0x6B / 255, green: 0x7C / 255, blue: 0x7E / 255)
}

/// Type scale for the app (tokens.json "App (iOS / macOS)"). Figtree in the design; system font until it's bundled.
enum MamoType {
    static let display = Font.system(size: 40, weight: .bold)      // 40/44
    static let title = Font.system(size: 28, weight: .bold)        // 28/36
    static let splash = Font.system(size: 32, weight: .bold)       // 32/40 (panel splash)
    static let headline = Font.system(size: 24, weight: .bold)     // 24/32
    static let body = Font.system(size: 20, weight: .regular)      // 20/28
    static let label = Font.system(size: 20, weight: .bold)        // 20/28
    static let caption = Font.system(size: 16, weight: .regular)   // 16/24
    static let captionBold = Font.system(size: 16, weight: .bold)
}

/// The Mamo "rock" silhouette, traced from the brand SVG (200×200 viewBox).
struct MamoRockShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 200
        let ox = rect.midX - 100 * s, oy = rect.midY - 100 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var path = Path()
        path.move(to: p(65.91, 51.2))
        path.addCurve(to: p(138, 44), control1: p(88.76, 38.63), control2: p(126.28, 41.91))
        path.addCurve(to: p(180, 106), control1: p(165.64, 48.92), control2: p(184, 70))
        path.addCurve(to: p(112, 168), control1: p(176, 142), control2: p(150, 166))
        path.addCurve(to: p(26, 132), control1: p(78, 170), control2: p(39.87, 162.06))
        path.addCurve(to: p(65.91, 51.2), control1: p(14, 106), control2: p(25.91, 73.2))
        path.closeSubpath()
        return path
    }
}

/// The smiling face drawn on the rock: two eyes and a smile.
struct MamoFaceShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 200
        let ox = rect.midX - 100 * s, oy = rect.midY - 100 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var path = Path()
        path.addEllipse(in: CGRect(x: ox + 79 * s, y: oy + 97 * s, width: 14 * s, height: 14 * s))
        path.addEllipse(in: CGRect(x: ox + 118.5 * s, y: oy + 92.5 * s, width: 15 * s, height: 15 * s))
        var smile = Path()
        smile.move(to: p(90, 126))
        smile.addQuadCurve(to: p(130, 122), control: p(110, 141))
        path.addPath(smile.strokedPath(StrokeStyle(lineWidth: 6 * s, lineCap: .round)))
        return path
    }
}

/// The Mamo rock mark.
struct MamoLogoMark: View {
    var size: CGFloat = 36
    var body: some View {
        ZStack {
            MamoRockShape().fill(MamoColors.brand)
            MamoFaceShape().fill(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Rock mark plus the lowercase "mamo" wordmark.
struct MamoLogo: View {
    var markSize: CGFloat = 34
    var body: some View {
        HStack(spacing: markSize * 0.18) {
            MamoLogoMark(size: markSize)
            Text("mamo")
                .font(.system(size: markSize * 0.72, weight: .heavy, design: .rounded))
                .tracking(-0.5)
                .foregroundStyle(MamoColors.brand)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mamo")
    }
}

enum MamoMenuBarIcon {
    /// Template image of the rock with the face punched out, for the macOS menu bar.
    static let image: NSImage = {
        let size = NSSize(width: 22, height: 22)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(MamoRockShape().path(in: rect).cgPath)
            context.fillPath()
            context.setBlendMode(.clear)
            context.addPath(MamoFaceShape().path(in: rect).cgPath)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Mamo"
        return image
    }()
}

/// Native Liquid Glass on macOS 26; system material on older supported Macs.
/// An opaque surface preserves contrast with Reduce Transparency enabled.
private struct MamoGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let radius: CGFloat
    let tint: Color
    let interactive: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(.white, in: RoundedRectangle(cornerRadius: radius))
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(MamoColors.brand.opacity(0.18)) }
        } else if #available(macOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.tint(tint).interactive(), in: RoundedRectangle(cornerRadius: radius))
            } else {
                content.glassEffect(.regular.tint(tint), in: RoundedRectangle(cornerRadius: radius))
            }
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.75)) }
        }
    }
}

extension View {
    func mamoGlass(radius: CGFloat = 18, tint: Color = .clear, interactive: Bool = true) -> some View {
        modifier(MamoGlass(radius: radius, tint: tint, interactive: interactive))
    }
}

struct PrimaryActionButtonStyle: PrimitiveButtonStyle {
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if #available(macOS 26.0, *) {
            Button(action: configuration.trigger) {
                configuration.label.font(.title3.weight(.semibold)).padding(.horizontal, 18).padding(.vertical, 8)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule)
            .tint(MamoColors.brand).controlSize(.large)
        } else {
            Button(action: configuration.trigger) {
                configuration.label.font(.title3.weight(.semibold)).padding(.horizontal, 18).padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent).tint(MamoColors.brand).controlSize(.large)
        }
    }
}

struct SecondaryActionButtonStyle: PrimitiveButtonStyle {
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if #available(macOS 26.0, *) {
            Button(action: configuration.trigger) {
                configuration.label.font(.body.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 8)
            }
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
        } else {
            Button(action: configuration.trigger) {
                configuration.label.font(.body.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 8)
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
    }
}

struct TalkControl: View {
    @EnvironmentObject private var assistant: VoiceAssistantViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("fnPushToTalk") private var fnPushToTalk = true
    var compact = false
    var body: some View {
        Button(action: assistant.toggleListening) {
            VStack(spacing: compact ? 12 : 16) {
                Image(systemName: assistant.isListening ? "stop.fill" : "mic.fill")
                    .font(.system(size: compact ? 26 : 36, weight: .medium))
                    .foregroundStyle(assistant.isListening ? MamoColors.accent : MamoColors.brand)
                    .frame(width: compact ? 74 : 112, height: compact ? 74 : 112)
                    .mamoGlass(radius: 60, tint: MamoColors.brand.opacity(0.10))
                    .shadow(color: MamoColors.brand.opacity(0.10), radius: 22, x: 0, y: 10)
                    .padding(8)
                    .overlay { Circle().strokeBorder(MamoColors.brand.opacity(0.08), lineWidth: 1) }
                Text(assistant.isListening ? "Tap to finish" : "Tap to talk")
                    .font(.system(size: compact ? 19 : 22, weight: .semibold))
                    .foregroundStyle(MamoColors.brand)
                if !compact && fnPushToTalk && !assistant.isListening {
                    Text("or hold fn")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(MamoColors.brand.opacity(0.7))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.space, modifiers: [])
        .accessibilityLabel(assistant.isListening ? "Stop listening" : "Tap to talk")
        .disabled(!assistant.canListen)
        .opacity(!assistant.canListen ? 0.4 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: assistant.isListening)
    }
}

struct ReplyComposer: View {
    @Binding var text: String
    let placeholder: String
    let actionLabel: String
    let disabled: Bool
    let submit: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 14) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain).font(.system(size: 18))
                .focused($focused).onSubmit { if !disabled { submit() } }
                .accessibilityLabel(placeholder)
            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .foregroundStyle(MamoColors.brand)
                    .mamoGlass(radius: 21, tint: MamoColors.brand.opacity(0.12))
            }
            .buttonStyle(.plain).disabled(disabled)
            .opacity(disabled ? 0.35 : 1)
            .accessibilityLabel(actionLabel).help(actionLabel)
        }
        .padding(.leading, 22).padding(.trailing, 8).padding(.vertical, 8)
        .mamoGlass(radius: 30, interactive: false)
        .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(MamoColors.brand.opacity(focused ? 0.45 : 0.12), lineWidth: focused ? 2 : 1) }
    }
}

struct ActivityStatusView: View {
    let activity: AssistantActivity
    var body: some View {
        if let label = activity.label {
            HStack(spacing: 9) {
                if activity == .preparing { ProgressView().controlSize(.small) }
                else { Image(systemName: activity.symbolName) }
                if activity != .preparing { Text(label).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(isError ? MamoColors.accent : MamoColors.muted)
            .multilineTextAlignment(.center).accessibilityLabel(label)
        }
    }
    private var isError: Bool { if case .error = activity { true } else { false } }
}
