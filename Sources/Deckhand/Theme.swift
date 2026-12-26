import SwiftUI
import AppKit

/// Orion Glass for the Mac windows, dark and light. The colours match Resources/client/orion.css.
enum Orion {
    static let ground = dynamic(dark: 0x060B14, light: 0xE4EBF3)
    static let ink = dynamic(dark: 0xF4FAFF, light: 0x0D1D30)
    static let muted = dynamic(dark: 0x8CA1B5, light: 0x506479)
    static let cardTop = dynamic(dark: 0x1D2A3D, light: 0xFFFFFF)
    static let cardBottom = dynamic(dark: 0x0C1422, light: 0xE6EDF6)
    static let edgeTop = dynamic(dark: 0xE1F2FF, light: 0xFFFFFF, darkAlpha: 0.42, lightAlpha: 1)
    static let edgeBottom = dynamic(dark: 0xA0CDF0, light: 0x789BBE, darkAlpha: 0.12, lightAlpha: 0.36)
    static let shadow = dynamic(dark: 0x000000, light: 0x2C4A6B, darkAlpha: 0.55, lightAlpha: 0.22)
    static let well = dynamic(dark: 0x050A12, light: 0xD5DFEB)
    static let glow = dynamic(dark: 0x408CCD, light: 0x5696CD, darkAlpha: 0.34, lightAlpha: 0.2)
    static let barTop = hex(0x3F7FB5)
    static let barBottom = hex(0x2C5F8E)

    private static func ns(_ v: Int, _ a: Double) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: CGFloat(a))
    }
    static func hex(_ v: Int) -> Color { Color(nsColor: ns(v, 1)) }
    static func dynamic(dark: Int, light: Int, darkAlpha: Double = 1, lightAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? ns(dark, darkAlpha) : ns(light, lightAlpha)
        })
    }
}

/// Light or dark for every Deckhand window on the Mac. Dark unless the switch says otherwise.
/// Each phone and tablet keeps its own choice.
enum Appearance {
    static let key = "appearance"
    static var isLight: Bool { UserDefaults.standard.string(forKey: key) == "light" }
    @MainActor static func apply(light: Bool) {
        NSApplication.shared.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
    }
}

/// The window ground: navy (or pale blue-white) with Orion's blue light from the top.
struct OrionBackground: View {
    var body: some View {
        ZStack {
            Orion.ground
            RadialGradient(colors: [Orion.glow, .clear], center: .init(x: 0.15, y: 0), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Orion.glow.opacity(0.55), .clear], center: .init(x: 1, y: 0.8), startRadius: 0, endRadius: 440)
        }
        .ignoresSafeArea()
    }
}

/// A raised glass slab: lit top edge, soft shadow.
struct RaisedGlass: View {
    var radius: CGFloat
    var tint: Color? = nil
    var shadow: CGFloat = 8
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(LinearGradient(colors: [Orion.cardTop, Orion.cardBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.fill(tint ?? .clear))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Orion.edgeTop, Orion.edgeBottom], startPoint: .top, endPoint: .bottom),
                                        lineWidth: 1))
            .shadow(color: Orion.shadow, radius: shadow, x: shadow * 0.4, y: shadow * 0.6)
    }
}

/// Raised buttons that press in; the prominent one is filled with Orion blue.
struct OrionButtonStyle: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, prominent: prominent) }

    private struct Face: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size

        var body: some View {
            let big = size == .large
            let radius = UIScale.s(big ? 9 : 7)
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .font(.dhCallout.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(prominent ? Color.white : configuration.role == .destructive ? Palette.red : Orion.ink)
                .padding(.horizontal, UIScale.s(8))
                .frame(minHeight: UIScale.s(big ? 28 : 23))
                .background {
                    if configuration.isPressed {
                        shape.fill(prominent ? Orion.barBottom : Orion.well)
                    } else if prominent {
                        shape.fill(LinearGradient(colors: [Orion.barTop, Orion.barBottom], startPoint: .top, endPoint: .bottom))
                            .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 1))
                            .shadow(color: Orion.shadow, radius: 4, x: 1, y: 2)
                    } else {
                        RaisedGlass(radius: radius, shadow: 4)
                    }
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.42)
        }
    }
}

/// The deck's sun / moon switch: a recessed pill with a raised knob.
struct ThemeSwitch: View {
    @AppStorage(Appearance.key) private var appearance = "dark"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var light: Bool { appearance == "light" }

    var body: some View {
        SwiftUI.Button {
            appearance = light ? "dark" : "light"
            Appearance.apply(light: appearance == "light")
        } label: {
            ZStack(alignment: light ? .leading : .trailing) {
                Capsule().fill(Orion.well.shadow(.inner(color: Orion.shadow, radius: 3, x: 1, y: 2)))
                    .overlay(Capsule().strokeBorder(Orion.edgeBottom, lineWidth: 1))
                RaisedGlass(radius: UIScale.s(10), shadow: 3)
                    .frame(width: UIScale.s(20), height: UIScale.s(20))
                    .overlay(Image(systemName: light ? "sun.max.fill" : "moon.fill")
                        .font(.system(size: UIScale.s(10), weight: .semibold))
                        .foregroundStyle(Palette.blue))
                    .padding(UIScale.s(2))
            }
            .frame(width: UIScale.s(44), height: UIScale.s(24))
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.3), value: light)
        }
        .buttonStyle(.plain)
        .help(light ? "Switch to dark" : "Switch to light")
        .accessibilityLabel("Light mode")
        .accessibilityValue(light ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A settings page: each section is a raised glass card under its own heading.
struct OrionFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: UIScale.s(14)) {
                ForEach(sections: configuration.content) { section in
                    VStack(alignment: .leading, spacing: UIScale.s(6)) {
                        if !section.header.isEmpty { section.header.padding(.horizontal, UIScale.s(4)) }
                        VStack(alignment: .leading, spacing: UIScale.s(9)) { section.content }
                            .padding(UIScale.s(12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RaisedGlass(radius: UIScale.s(12)))
                        if !section.footer.isEmpty { section.footer.padding(.horizontal, UIScale.s(4)) }
                    }
                }
            }
            .padding(UIScale.s(16))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(OrionRowToggle())
        .labeledContentStyle(OrionRowContent())
        .textFieldStyle(.roundedBorder)
        .buttonStyle(OrionButtonStyle())
    }
}

private struct OrionRowToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: UIScale.s(8))
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden().toggleStyle(.switch).tint(Orion.barTop)
        }
    }
}

private struct OrionRowContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline) {
            configuration.label
            Spacer(minLength: UIScale.s(8))
            configuration.content.multilineTextAlignment(.trailing)
        }
    }
}
