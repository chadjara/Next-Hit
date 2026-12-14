import SwiftUI
import UIKit

enum Booth {
    static let background = Color(rgb: 0x101313)
    static let field = Color(rgb: 0x1C2020)
    static let raised = Color(rgb: 0x2C3231)
    static let line = Color(rgb: 0x363C3B)
    static let border = Color(rgb: 0x555F5C)
    static let ink = Color(rgb: 0xF7F6EF)
    static let muted = Color(rgb: 0xAFB9B6)
    static let accent = Color(rgb: 0xA0EAC8)
    static let accentInk = Color(rgb: 0x10261D)
    static let error = Color(rgb: 0xFFB5AF)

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

private extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

struct BoothButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : 15, style: .continuous)
        let primaryFill = enabled ? Booth.accent : Color(rgb: 0x2C4037)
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
                if !prominent { shape.strokeBorder(Booth.line) }
            }
            .opacity(configuration.isPressed ? 0.72 : 1)
            .contentShape(shape)
    }
}

struct BoothBrand: View {
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach([10, 19, 13], id: \.self) { height in
                    Capsule().fill(Booth.accentInk).frame(width: 3, height: CGFloat(height))
                }
            }
            .frame(width: 35, height: 35)
            .background(Booth.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = min(center.x, center.y)
            func disc(_ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                       width: radius * 2, height: radius * 2))
            }
            context.fill(disc(r), with: .color(Color(rgb: 0x181C1C)))
            context.stroke(disc(r - 0.75), with: .color(Booth.border), lineWidth: 1)
            let grooves = diameter < 80 ? 4 : 11
            for index in 0...grooves {
                let radius = r * (0.45 + 0.46 * CGFloat(index) / CGFloat(grooves))
                context.stroke(disc(radius), with: .color(Booth.line), lineWidth: max(0.6, r * 0.013))
                for angle in [-58.0, 122.0] {
                    var arc = Path()
                    arc.addArc(center: center, radius: radius, startAngle: .degrees(angle),
                               endAngle: .degrees(angle + 32), clockwise: false)
                    context.stroke(arc, with: .color(Booth.border), lineWidth: max(0.8, r * 0.02))
                }
            }
            context.fill(disc(r * 0.36), with: .color(label))
            context.stroke(disc(r * 0.27), with: .color(Booth.accentInk.opacity(0.32)), lineWidth: 0.8)
            context.fill(disc(r * 0.07), with: .color(Booth.background))
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

struct EventStatus: View {
    let phase: EventPhase
    var body: some View {
        let color = phase == .open ? Booth.accent : Booth.muted
        HStack(spacing: 6) {
            if phase == .open {
                Circle().fill(color).frame(width: 7, height: 7)
            } else {
                Image(systemName: phase == .draft ? "clock" : "lock.fill")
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
            .overlay { shape.strokeBorder(focused ? Booth.accent : Booth.border, lineWidth: focused ? 1.5 : 1) }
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
                    .accessibilityHidden(true)
            }
        }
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

extension View {
    func boothList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Booth.background.ignoresSafeArea())
            .preferredColorScheme(.dark)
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
            .preferredColorScheme(.dark)
            .navigationBarTitleDisplayMode(.inline)
    }
}
