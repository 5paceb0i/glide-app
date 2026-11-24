import AppKit
import SwiftUI

// MARK: - Colours

/// Glide's palette. Dark-first, with light-mode counterparts (resolved per appearance).
enum Theme {
    static let accent = dynamic(dark: 0x7C5CFF, light: 0x6A4CF5)
    static let accentSoft = dynamic(dark: 0x7C5CFF, light: 0x6A4CF5, alphaDark: 0.18, alphaLight: 0.12)
    static let record = dynamic(dark: 0xF2455A, light: 0xE5374C)
    static let clip = dynamic(dark: 0x3D8BFF, light: 0x2F7BF0)
    static let zoom = dynamic(dark: 0xA772FF, light: 0x8F58F0)

    /// Behind the preview.
    static let canvas = dynamic(dark: 0x0D0D11, light: 0xE9E9EF)
    /// Toolbars, side panel, timeline area.
    static let surface = Color(nsColor: surfaceNS)
    static let surfaceNS = dynamicNS(dark: 0x16161B, light: 0xF7F7FA)
    /// Cards and controls on a surface.
    static let raised = dynamic(dark: 0x1F1F26, light: 0xFFFFFF)
    static let border = dynamic(dark: 0xFFFFFF, light: 0x000000, alphaDark: 0.08, alphaLight: 0.09)
    static let hover = dynamic(dark: 0xFFFFFF, light: 0x000000, alphaDark: 0.07, alphaLight: 0.05)
    static let pressed = dynamic(dark: 0xFFFFFF, light: 0x000000, alphaDark: 0.12, alphaLight: 0.09)
    static let textMuted = dynamic(dark: 0x9A9AA8, light: 0x6B6B78)

    static let radius: CGFloat = 8
    static let cardRadius: CGFloat = 12
    static let hoverAnimation = Animation.easeOut(duration: 0.14)
    static let pressAnimation = Animation.spring(response: 0.22, dampingFraction: 0.7)

    private static func dynamic(dark: UInt32, light: UInt32, alphaDark: CGFloat = 1, alphaLight: CGFloat = 1) -> Color {
        Color(nsColor: dynamicNS(dark: dark, light: light, alphaDark: alphaDark, alphaLight: alphaLight))
    }

    private static func dynamicNS(dark: UInt32, light: UInt32, alphaDark: CGFloat = 1, alphaLight: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: isDark ? alphaDark : alphaLight)
        }
    }
}

// MARK: - Pointer cursor

private struct PointerCursor: ViewModifier {
    let resize: Bool
    @State private var pushed = false

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(resize ? .columnResize : .link)
        } else {
            content
                .onHover { inside in
                    if inside, !pushed {
                        (resize ? NSCursor.resizeLeftRight : NSCursor.pointingHand).push()
                        pushed = true
                    } else if !inside, pushed {
                        NSCursor.pop()
                        pushed = false
                    }
                }
                .onDisappear {
                    if pushed { NSCursor.pop(); pushed = false }
                }
        }
    }
}

extension View {
    /// Pointing-hand cursor over clickable things.
    func pointerCursor() -> some View { modifier(PointerCursor(resize: false)) }
    /// Left-right resize cursor (trim handles, zoom edges).
    func resizeCursor() -> some View { modifier(PointerCursor(resize: true)) }

    /// Tracks hover with the standard hover animation.
    func hoverState(_ hovering: Binding<Bool>) -> some View {
        onHover { h in withAnimation(Theme.hoverAnimation) { hovering.wrappedValue = h } }
    }
}

// MARK: - Buttons

enum GlideButtonKind { case primary, secondary, ghost, danger, record }
enum GlideButtonSize { case small, regular, large }

/// Rounded button with hover (lighter / filled) and press (slight scale-down) animations and a
/// pointing-hand cursor.
struct GlideButtonStyle: ButtonStyle {
    var kind: GlideButtonKind = .secondary
    var size: GlideButtonSize = .regular

    func makeBody(configuration: Configuration) -> some View {
        GlideButtonBody(configuration: configuration, kind: kind, size: size)
    }
}

private struct GlideButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: GlideButtonKind
    let size: GlideButtonSize
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: size == .small ? 11.5 : 13, weight: .regular))
            .labelStyle(TightLabelStyle())
            .foregroundStyle(foreground)
            .padding(.horizontal, size == .small ? 9 : size == .large ? 16 : 12)
            .frame(height: size == .small ? 24 : size == .large ? 36 : 30)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(background(pressed: pressed)))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(borderColor, lineWidth: 1))
            .shadow(color: shadowColor, radius: hovering && enabled ? 8 : 0, y: 2)
            .scaleEffect(pressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
            .hoverState($hovering)
            .animation(Theme.pressAnimation, value: pressed)
            .pointerCursor()
    }

    private var foreground: Color {
        switch kind {
        case .primary, .danger, .record: return .white
        case .secondary, .ghost: return .primary
        }
    }

    private func background(pressed: Bool) -> Color {
        let lift = enabled && (hovering || pressed)
        switch kind {
        case .primary: return Theme.accent.opacity(pressed ? 0.8 : lift ? 0.9 : 1)
        case .danger, .record: return Theme.record.opacity(pressed ? 0.8 : lift ? 0.9 : 1)
        case .secondary: return pressed ? Theme.pressed : lift ? Theme.hover : Theme.raised
        case .ghost: return pressed ? Theme.pressed : lift ? Theme.hover : .clear
        }
    }

    private var borderColor: Color {
        switch kind {
        case .secondary: return Theme.border
        case .primary, .danger, .record: return .white.opacity(0.12)
        case .ghost: return .clear
        }
    }

    private var shadowColor: Color {
        switch kind {
        case .primary: return Theme.accent.opacity(0.35)
        case .danger, .record: return Theme.record.opacity(0.35)
        default: return .clear
        }
    }
}

/// Square icon button: transparent, filled on hover, accent-tinted when `active`.
struct IconButtonStyle: ButtonStyle {
    var active = false
    var size: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, active: active, size: size)
    }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let active: Bool
    let size: CGFloat
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: size * 0.48, weight: .regular))
            .foregroundStyle(active ? Theme.accent : (hovering ? Color.primary : Theme.textMuted))
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: Theme.radius - 1)
                .fill(active ? Theme.accentSoft : pressed ? Theme.pressed : hovering ? Theme.hover : .clear))
            .scaleEffect(pressed ? 0.92 : 1)
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .hoverState($hovering)
            .animation(Theme.pressAnimation, value: pressed)
            .pointerCursor()
    }
}

struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

// MARK: - Inspector building blocks

/// A titled card in the side panel.
struct Card<Content: View>: View {
    let title: String?
    var trailing: AnyView? = nil
    @ViewBuilder var content: Content

    init(_ title: String? = nil, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack {
                    Text(title.uppercased())
                        .font(.system(size: 10.5, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(Theme.textMuted)
                    Spacer()
                    trailing
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.border))
        .toggleStyle(RowToggleStyle())
    }
}

/// Label on the left, control on the right.
struct SettingRow<Control: View>: View {
    let title: String
    @ViewBuilder var control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12.5))
            Spacer(minLength: 8)
            control
        }
    }
}

/// A menu picker laid out as a setting row.
struct SettingPicker<Value: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder var options: Options

    init(_ title: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        self._selection = selection
        self.options = options()
    }

    var body: some View {
        SettingRow(title) {
            Picker(title, selection: $selection) { options }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .pointerCursor()
        }
    }
}

/// Label left, animated switch right; the whole row toggles and shows a pointer.
struct RowToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        RowToggle(configuration: configuration)
    }
}

private struct RowToggle: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            configuration.label.font(.system(size: 12.5))
            Spacer(minLength: 8)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Theme.accent : Theme.pressed)
                    .overlay(Capsule().strokeBorder(Theme.border))
                    .frame(width: 32, height: 18)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                    .frame(width: 14, height: 14)
                    .padding(2)
                    .scaleEffect(hovering && enabled ? 1.06 : 1)
            }
        }
        .opacity(enabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .onTapGesture {
            guard enabled else { return }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.75)) { configuration.isOn.toggle() }
        }
        .hoverState($hovering)
        .pointerCursor()
    }
}

/// Title + value pill above a slider.
struct SettingSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String
    var scale: Double = 1
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12.5))
                Spacer()
                ValuePill(text: String(format: format, value * scale))
            }
            Slider(value: $value, in: range, onEditingChanged: onEditingChanged)
                .controlSize(.small)
                .pointerCursor()
        }
    }
}

struct ValuePill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .regular).monospacedDigit())
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Theme.hover))
    }
}

/// Small muted explanatory text.
struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
