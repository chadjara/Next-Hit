import SwiftUI
import UIKit

enum Booth {
    static let background = Color(red: 23/255, green: 25/255, blue: 22/255)
    static let field = Color(red: 36/255, green: 40/255, blue: 35/255)
    static let line = Color(red: 76/255, green: 83/255, blue: 73/255)
    static let ink = Color(red: 246/255, green: 244/255, blue: 235/255)
    static let muted = Color(red: 194/255, green: 198/255, blue: 186/255)
    static let accent = Color(red: 183/255, green: 232/255, blue: 199/255)
    static let accentInk = Color(red: 20/255, green: 35/255, blue: 24/255)
    static let error = Color(red: 255/255, green: 186/255, blue: 187/255)

    static func type(_ size: CGFloat, relativeTo style: Font.TextStyle = .body, strong: Bool = false) -> Font {
        let families = strong
            ? ["Futura-Bold", "AvenirNext-DemiBold"]
            : ["Futura-Medium", "AvenirNext-Medium"]
        if let name = families.first(where: { UIFont(name: $0, size: size) != nil }) {
            return .custom(name, size: size, relativeTo: style)
        }
        return .system(style, design: .default).weight(strong ? .semibold : .regular)
    }
}

struct BoothButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Booth.type(16, strong: true))
            .foregroundStyle(prominent ? Booth.accentInk : Booth.ink)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(prominent ? Booth.accent : Booth.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if !prominent { RoundedRectangle(cornerRadius: 8).strokeBorder(Booth.line) }
            }
            .opacity(configuration.isPressed ? 0.78 : 1)
            .contentShape(Rectangle())
    }
}

struct BoothBrand: View {
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(Array([10.0, 17.0, 12.0].enumerated()), id: \.offset) { _, height in
                    Capsule().fill(Booth.accentInk).frame(width: 2.5, height: height)
                }
            }
            .frame(width: 34, height: 34)
            .background(Booth.accent, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
            Text("Next Hit").font(Booth.type(20, relativeTo: .title3, strong: true))
        }
    }
}

struct BoothMessage: View {
    let text: String
    var warning = false

    var body: some View {
        Text(text)
            .font(Booth.type(14, relativeTo: .subheadline))
            .foregroundStyle(warning ? Booth.error : Booth.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct BoothField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(Booth.type(16))
            .foregroundStyle(Booth.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 50)
            .background(Booth.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Booth.line) }
    }
}

extension Date {
    var cutoffLabel: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .long
        return formatter.string(from: self)
    }
}

extension View {
    func boothList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Booth.background)
            .preferredColorScheme(.dark)
    }

    func boothRow() -> some View {
        listRowBackground(Booth.background)
            .listRowSeparatorTint(Booth.line)
    }
}
