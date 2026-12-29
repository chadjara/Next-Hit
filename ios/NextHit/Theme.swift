import SwiftUI
import UIKit

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "nextHit.appearance"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var icon: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

// Keep the setting device-local and use the system's resolved appearance for
// all custom views, including native sheets, menus, and text input controls.
struct AppearancePreference: ViewModifier {
    @AppStorage(AppearanceMode.storageKey) private var mode = AppearanceMode.system

    func body(content: Content) -> some View {
        content.preferredColorScheme(mode.colorScheme)
    }
}

struct AppearancePicker: View {
    @AppStorage(AppearanceMode.storageKey) private var mode = AppearanceMode.system

    var body: some View {
        Menu {
            Picker("Appearance", selection: $mode) {
                ForEach(AppearanceMode.allCases) { option in
                    Label(option.title, systemImage: option.icon).tag(option)
                }
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: mode.icon).frame(width: 24)
                Text("Appearance").font(Booth.type(17))
                Spacer(minLength: 8)
                Text(mode.title)
                    .font(Booth.type(15, relativeTo: .subheadline))
                    .foregroundStyle(Booth.muted)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Booth.ink)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Appearance")
        .accessibilityValue(mode.title)
        .buttonStyle(BoothTapStyle())
    }
}

enum Booth {
    // Dynamic UIColor resolves with the effective SwiftUI/UIKit appearance.
    // Light colors retain Next Hit's lavender/teal branding, with dark ink.
    static let background = adaptive(light: 0xF8F6FB, dark: 0x110E20)
    static let field = adaptive(light: 0xFFFFFF, dark: 0x211B36)
    static let raised = adaptive(light: 0xECE7F4, dark: 0x392B59)
    static let line = adaptive(light: 0xD6CCE5, dark: 0x443665)
    static let border = adaptive(light: 0x81718F, dark: 0x79689B)
    static let ink = adaptive(light: 0x211A30, dark: 0xF8F5FF)
    static let muted = adaptive(light: 0x5C526D, dark: 0xC8BFDF)
    static let accent = adaptive(light: 0x006B58, dark: 0x52F5CF)
    static let violet = adaptive(light: 0x6235A4, dark: 0xB798FF)
    static let accentInk = adaptive(light: 0xFFFFFF, dark: 0x0B2425)
    static let error = adaptive(light: 0xA52B3E, dark: 0xFFB4BC)
    static let disabledFill = adaptive(light: 0xDEE8E4, dark: 0x20383E)
    static let recordGroove = adaptive(light: 0xD9CDE9, dark: 0x17162B)

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(uiColor: UIColor { trait in
            let rgb = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb >> 16 & 255) / 255,
                           green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static func type(_ size: CGFloat, relativeTo style: Font.TextStyle = .body, strong: Bool = false) -> Font {
        let families = strong
            ? ["Futura-Bold", "AvenirNext-DemiBold"]
            : ["Futura-Medium", "AvenirNext-Medium"]
        if let name = families.first(where: { UIFont(name: $0, size: size) != nil }) {
            return .custom(name, size: size, relativeTo: style)
        }
        return .system(style).weight(strong ? .semibold : .regular)
    }
}

private extension EnvironmentValues {
    @Entry var recordPressed = false
}

// Drive feedback from the native press so scrolling, cancellation and swipe actions still work.
struct BoothPress: ViewModifier {
    let isPressed: Bool
    let scale: CGFloat
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        effect(on: content, enabled: enabled, reduceMotion: reduceMotion)
    }

    func effect<Label: View>(on label: Label, enabled: Bool, reduceMotion: Bool) -> some View {
        let pressed = enabled && isPressed
        let moving = pressed && !reduceMotion
        let response: Animation = pressed ? .easeOut(duration: 0.08) : .spring(duration: 0.32, bounce: 0.32)
        return label
            .environment(\.recordPressed, moving)
            .scaleEffect(moving ? scale : 1)
            .opacity(pressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : response, value: pressed)
    }
}

struct BoothTapStyle: ButtonStyle {
    var scale: CGFloat = 0.98

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(BoothPress(isPressed: configuration.isPressed, scale: scale))
            .contentShape(Rectangle())
    }
}

struct BoothButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : 15, style: .continuous)
        let primaryFill = enabled ? Booth.accent : Booth.disabledFill
        configuration.label
            .font(Booth.type(compact ? 14 : 16, relativeTo: compact ? .subheadline : .body, strong: true))
            .foregroundStyle(enabled ? (prominent ? Booth.accentInk : Booth.ink) : Booth.muted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, compact ? 8 : 12)
            .padding(.horizontal, compact ? 14 : 16)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 44 : 54)
            .background(prominent ? primaryFill : Booth.field, in: shape)
            .overlay {
                if !prominent { shape.strokeBorder(Booth.border) }
            }
            .modifier(BoothPress(isPressed: configuration.isPressed, scale: compact ? 0.94 : 0.97))
            .contentShape(shape)
    }
}

struct BoothBrand: View {
    var body: some View {
        HStack(spacing: 10) {
            Image("TurntableMark")
                .resizable()
                .scaledToFit()
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)
            Text("Next Hit")
                .font(Booth.type(20, relativeTo: .title3, strong: true))
                .tracking(-0.6)
                .foregroundStyle(Booth.ink)
        }
    }
}

// Grooves and two short highlights stay crisp at both list and illustration sizes.
struct Vinyl: View {
    var diameter: CGFloat = 112
    var label = Booth.accent
    @Environment(\.recordPressed) private var recordPressed

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = min(center.x, center.y)
            func disc(_ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                       width: radius * 2, height: radius * 2))
            }
            context.fill(disc(r), with: .color(Booth.recordGroove))
            context.stroke(disc(r - 0.75), with: .color(Booth.border), lineWidth: 1)
            let grooves = diameter < 80 ? 4 : 11
            for index in 0...grooves {
                let radius = r * (0.45 + 0.46 * CGFloat(index) / CGFloat(grooves))
                context.stroke(disc(radius), with: .color(Booth.line), lineWidth: max(0.6, r * 0.013))
                for (angle, highlight) in [(-58.0, Booth.violet), (122.0, label)] {
                    var arc = Path()
                    arc.addArc(center: center, radius: radius, startAngle: .degrees(angle),
                               endAngle: .degrees(angle + 32), clockwise: false)
                    context.stroke(arc, with: .color(highlight.opacity(0.42)), lineWidth: max(0.8, r * 0.02))
                }
            }
            context.fill(disc(r * 0.36), with: .color(label))
            context.stroke(disc(r * 0.27), with: .color(Booth.accentInk.opacity(0.32)), lineWidth: 0.8)
            context.fill(disc(r * 0.07), with: .color(Booth.background))
        }
        .frame(width: diameter, height: diameter)
        .rotationEffect(.degrees(recordPressed ? -42 : 0))
        .accessibilityHidden(true)
    }
}

struct EventStatus: View {
    let phase: EventPhase
    var body: some View {
        let color: Color = switch phase {
        case .open: Booth.accent
        case .draft: Booth.violet
        case .closed: Booth.muted
        }
        HStack(spacing: 6) {
            if phase == .open {
                Circle().fill(color).frame(width: 7, height: 7)
            } else {
                Image(systemName: phase == .draft ? "clock" : "pause.fill")
                    .accessibilityHidden(true)
            }
            Text(phase.label)
        }
        .font(Booth.type(12, relativeTo: .caption, strong: true))
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct BoothMessage: View {
    let text: String
    var warning = false

    var body: some View {
        Text(text)
            .font(Booth.type(15, relativeTo: .subheadline))
            .foregroundStyle(warning ? Booth.error : Booth.muted)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct BoothField: ViewModifier {
    var focused = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .font(Booth.type(17))
            .foregroundStyle(Booth.ink)
            .padding(.horizontal, 15)
            .padding(.vertical, 5)
            .frame(minHeight: 54)
            .background(Booth.field, in: shape)
            .overlay {
                shape.strokeBorder(focused ? Booth.accent : Booth.border, lineWidth: focused ? 1.5 : 1)
                    .animation(.easeOut(duration: 0.16), value: focused)
            }
    }
}

struct FieldLabel: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title)
            .font(Booth.type(14, relativeTo: .subheadline, strong: true))
            .foregroundStyle(Booth.ink)
    }
}

struct ChoiceRow: View {
    let title: String
    let icon: String
    let selected: Bool
    var detail: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .frame(width: 24)
                .foregroundStyle(selected ? Booth.accent : Booth.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Booth.type(17)).foregroundStyle(Booth.ink)
                if let detail { BoothMessage(text: detail) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Booth.accent)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.25), value: selected)
        .padding(.vertical, 5)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension Date {
    var cutoffLabel: String {
        formatted(.dateTime.month(.abbreviated).day().hour().minute().second())
    }
}

// Keep content at an easy-to-scan width on iPad, including resizable windows.
// Compact-width windows retain the original iPhone layout.
enum BoothLayout {
    static func eventWidth(_ widthClass: UserInterfaceSizeClass?) -> CGFloat {
        widthClass == .regular ? 760 : 540
    }

    static func queueWidth(_ widthClass: UserInterfaceSizeClass?) -> CGFloat {
        widthClass == .regular ? 820 : .infinity
    }

    static func qrWidth(_ widthClass: UserInterfaceSizeClass?) -> CGFloat {
        widthClass == .regular ? 360 : 280
    }

    static func sharingWidth(_ widthClass: UserInterfaceSizeClass?) -> CGFloat {
        widthClass == .regular ? 580 : 420
    }
}

private struct BoothReadableList: ViewModifier {
    @Environment(\.horizontalSizeClass) private var widthClass

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: BoothLayout.queueWidth(widthClass))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Booth.background.ignoresSafeArea())
    }
}

extension View {
    func boothList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .modifier(BoothReadableList())
    }

    func boothRow() -> some View {
        listRowBackground(Booth.background)
            .listRowSeparatorTint(Booth.line)
    }

    func boothSheet() -> some View {
        foregroundStyle(Booth.ink)
            .background(Booth.background.ignoresSafeArea())
            .toolbarBackground(Booth.background, for: .navigationBar)
            .tint(Booth.accent)
            .modifier(AppearancePreference())
            .navigationBarTitleDisplayMode(.inline)
    }
}
