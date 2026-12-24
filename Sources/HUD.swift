import SwiftUI

/// Colours that read on glass in both light and dark mode.
enum Palette {
    static let accent = Color.accentColor                 // the accent colour chosen in System Settings
    static let tile = Color.primary.opacity(0.08)
    static let fill = Color.primary.opacity(0.28)
}

/// The Liquid Glass slider in System Settings > Appearance: 0 is clear, 1 is fully tinted.
/// Glass reads it when an app starts; this makes a running app pick up a change too.
enum GlassSetting {
    static var amount: Double { UserDefaults.standard.double(forKey: "NSGlassTintAmount") }
    private static var last = amount

    static func refresh() {
        guard amount != last else { return }
        last = amount
        NotificationCenter.default.post(name: Notification.Name("NSGlassEffectDiffusionDidChangeNotification"), object: nil)
    }
}

/// The clear glass of the Mac's own volume and brightness sliders: hardly any blur, edges that bend what is behind.
/// macOS offers it only privately, so `isAvailable` says whether this version still has it.
@available(macOS 26, *)
private struct ClearGlass: NSViewRepresentable {
    let radius: CGFloat
    private static let setVariant = NSSelectorFromString("set_variant:")
    static var isAvailable: Bool { NSGlassEffectView.instancesRespond(to: setVariant) }

    func makeNSView(context: Context) -> NSGlassEffectView {
        let v = NSGlassEffectView()
        v.cornerRadius = radius
        typealias Setter = @convention(c) (NSObject, Selector, Int) -> Void
        if Self.isAvailable { unsafeBitCast(v.method(for: Self.setVariant), to: Setter.self)(v, Self.setVariant, 11) }
        return v
    }
    func updateNSView(_ v: NSGlassEffectView, context: Context) {}
}

private struct GlassCard: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26, *) {
            if ClearGlass.isAvailable, !reduceTransparency {
                let base = scheme == .dark ? Color(white: 0.12) : Color.white
                content
                    .shadow(color: base.opacity(0.55), radius: 5)   // keeps text readable over busy windows
                    .background(shape.fill(base.opacity(0.85 * GlassSetting.amount)))
                    .background(ClearGlass(radius: radius))
            } else {
                content.glassEffect(.regular, in: shape)
            }
        } else {
            content.background(.regularMaterial, in: shape).overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        }
    }
}

extension View {
    /// Liquid Glass that follows light and dark mode and the Liquid Glass slider. Older systems get a blurred panel.
    func glassCard(_ radius: CGFloat) -> some View { modifier(GlassCard(radius: radius)) }

    /// A soft patch behind small text, which clear glass alone would leave tangled with the window underneath.
    func haze(_ visible: Bool = true) -> some View {
        background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(visible ? 0.7 : 0)).padding(-5).blur(radius: 7))
    }
}

struct HUD: View {
    @ObservedObject var s: Surface
    static let size = CGSize(width: 459, height: 288)   // the recording's 306 x 192, times 1.5
    static let margin: CGFloat = 30                       // room for the glass's shadow

    var body: some View {
        VStack(spacing: 4.5) {
            HStack(spacing: 4.5) {
                ForEach(Media.allCases, id: \.self) { button($0) }
            }.frame(height: 54)
            HStack(spacing: 4.5) {
                slider(s.brightness, "sun.max.fill", .brightness)
                ZStack {
                    RoundedRectangle(cornerRadius: 9).fill(Palette.tile)
                    ring
                }
                slider(s.volume.map { s.muted ? 0 : $0 }, s.muted ? "speaker.slash.fill" : "speaker.wave.3.fill", .volume)
            }
        }
        .padding(7.5)
        .frame(width: Self.size.width, height: Self.size.height)
        .glassCard(24)
        .overlay {
            if let f = s.finger {
                ZStack {
                    Circle().fill(Color.primary.opacity(0.2)).frame(width: 45, height: 45)
                    Circle().fill(.white).frame(width: 28, height: 28).shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                }
                .position(x: f.x * Self.size.width, y: f.y * Self.size.height)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: s.finger == nil)
        .foregroundStyle(.primary)
        .padding(Self.margin)
    }

    private func button(_ b: Media) -> some View {
        let on = s.zone == .button(b)
        return VStack(spacing: 5) {
            Image(systemName: b.symbol).font(.system(size: 15, weight: .semibold))
            Text(b.title).font(.system(size: 11, weight: .medium))
        }
        .haze(!on)
        .foregroundStyle(on ? Color.white : Color.primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 9).fill(on ? Palette.accent : Palette.tile))
        .animation(.easeOut(duration: 0.12), value: on)
    }

    private func slider(_ level: Double?, _ icon: String, _ zone: Zone) -> some View {
        let on = s.zone == zone && s.sliding
        return GeometryReader { g in
            ZStack(alignment: .bottom) {
                Rectangle().fill(Palette.tile)
                Rectangle().fill(on ? Palette.accent : Palette.fill).frame(height: g.size.height * (level ?? 0))
                Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                    .opacity(level == nil ? 0.3 : 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 41)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .animation(.easeOut(duration: 0.15), value: on)
    }

    private var ring: some View {
        Circle().trim(from: 0, to: abs(s.circle))
            .stroke(Palette.accent, style: .init(lineWidth: 6, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .scaleEffect(x: s.circle < 0 ? -1 : 1)
            .frame(width: 122, height: 122)
            .opacity(s.circle == 0 ? 0 : 1)
            .animation(.easeOut(duration: 0.3), value: s.circle == 0)
    }
}
