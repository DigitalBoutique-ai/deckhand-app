import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

/// Liquid Glass on macOS 26, materials on macOS 15.
extension View {
    @ViewBuilder
    func glassPanel(radius: CGFloat = 18, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint), in: .rect(cornerRadius: radius))
            } else {
                self.glassEffect(.regular, in: .rect(cornerRadius: radius))
            }
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1))
        }
    }

    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }

    @ViewBuilder
    func glassID<ID: Hashable & Sendable>(_ id: ID, in ns: Namespace.ID) -> some View {
        if #available(macOS 26, *) { self.glassEffectID(id, in: ns) } else { self }
    }
}

/// Wraps content in a GlassEffectContainer on macOS 26 so neighbouring glass shapes blend and morph.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// Deckhand brand palette (INTLO Labs). Teal is the brand accent, amber the secondary,
/// green only ever means connected/online and red means something needs attention.
/// Never purple, violet, indigo or magenta (scripts/no-purple.sh).
enum Palette {
    static let teal = Color(red: 0.184, green: 0.639, blue: 0.710)   // #2FA3B5 brand accent
    static let amber = Color(red: 0.847, green: 0.569, blue: 0.227)  // #D8913A secondary
    static let green = Color(red: 0.204, green: 0.78, blue: 0.349)   // #34C759 connected only
    static let red = Color(red: 0.878, green: 0.325, blue: 0.239)    // #E0533D needs attention
    /// Kept for older call sites; the brand accent replaces system blue.
    static let blue = teal
}

/// Product name, version and the links shown in the panel and in Settings.
enum AppInfo {
    static let name = "Deckhand"
    static let maker = "INTLO Labs"
    static let tagline = "A touch deck for your Mac."
    static let helpURL = URL(string: "https://intlo.com/p/deckhand/help")!
    static let sourceURL = URL(string: "https://github.com/DigitalBoutique-ai/deckhand-app")!
    static let makerURL = URL(string: "https://intlo.com")!

    /// "0.9.0" → "0.9"; drops a trailing ".0" patch so the label reads like a release name.
    static var shortVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.9.0"
        let parts = v.split(separator: ".")
        if parts.count == 3, parts[2] == "0" { return parts[0] + "." + parts[1] }
        return v
    }
    /// "0.9 Beta"
    static var versionLabel: String { shortVersion + " Beta" }
}

/// Small "BETA" capsule shown next to the wordmark.
struct BetaPill: View {
    var body: some View {
        Text("BETA")
            .font(.system(size: UIScale.s(8), weight: .bold, design: .rounded))
            .tracking(0.8)
            .foregroundStyle(Palette.teal)
            .padding(.horizontal, UIScale.s(5)).padding(.vertical, UIScale.s(1.5))
            .background(Capsule().fill(Palette.teal.opacity(0.14)))
            .overlay(Capsule().strokeBorder(Palette.teal.opacity(0.45), lineWidth: 1))
            .accessibilityLabel("Beta")
    }
}

/// The app mark: the deck grid on a teal tile.
struct AppMark: View {
    var size: CGFloat = UIScale.s(36)
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [Palette.teal, Palette.teal.opacity(0.78)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image(systemName: "square.grid.3x3.fill")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white))
            .overlay(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1))
            .frame(width: size, height: size)
            .shadow(color: Palette.teal.opacity(0.25), radius: 6, y: 2)
            .accessibilityHidden(true)
    }
}

/// Small status dot with a soft halo.
struct StatusDot: View {
    var color: Color
    var size: CGFloat = UIScale.s(8)
    var body: some View {
        Circle().fill(color)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.25)).frame(width: size * 2, height: size * 2))
            .frame(width: size * 2, height: size * 2)
    }
}

/// Uppercase caption used as a section title inside the panel's cards.
struct SectionLabel: View {
    var title: String
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: UIScale.s(9.5), weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
    }
}

enum QRCode {
    static func image(for text: String, size: CGFloat = 220) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let scale = size / out.extent.width
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }
}

/// Mac UI scale: the menu-bar panel and Settings run 1.5x the system sizes so they're easy to
/// read and hit on a big desktop display (owner request, 2026-12-03). macOS has no Dynamic Type, so the
/// sizes are explicit: system body 13, callout 12, caption 10 (pt), each times `scale`.
enum UIScale {
    static let scale: CGFloat = 1.5
    static func s(_ v: CGFloat) -> CGFloat { v * scale }
}

extension Font {
    static let dhBody = Font.system(size: UIScale.s(13))
    static let dhHeadline = Font.system(size: UIScale.s(13), weight: .semibold)
    static let dhCallout = Font.system(size: UIScale.s(12))
    static let dhCaption = Font.system(size: UIScale.s(10))
    static let dhMono = Font.system(size: UIScale.s(12), design: .monospaced)
    static let dhMonoSmall = Font.system(size: UIScale.s(10), design: .monospaced)
}

/// "Powered by Intlo" footer: a quiet line under the content, linking to intlo.com.
struct PoweredByIntlo: View {
    var body: some View {
        HStack(spacing: UIScale.s(4)) {
            Text("Powered by").foregroundStyle(.tertiary)
            Link(destination: AppInfo.makerURL) {
                Text("Intlo").fontWeight(.semibold).foregroundStyle(.secondary)
            }
            .help("intlo.com")
            Text(verbatim: "·").foregroundStyle(.tertiary)
            Text(verbatim: "Deckhand \(AppInfo.versionLabel)").foregroundStyle(.tertiary)
        }
        .font(.dhCaption)
        .frame(maxWidth: .infinity)
    }
}
