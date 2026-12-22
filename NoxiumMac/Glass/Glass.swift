import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

enum Glass {
    /// For screenshots on test Macs, which run with Reduce Transparency on.
    static var alwaysClear = false

    static let text = Color(hex: 0xF5F5F7)
    static let quiet = Color(hex: 0xB9B9C0)
    static let warning = Color(hex: 0xFFC266)
    static let coral = Color(hex: 0xFF5E57)
    static let green = Color(hex: 0x3DDC84)

    /// Colour appears only where the person's own action is: the pattern, its pad and a drop.
    static let spectrum: [(Double, Double, Double)] = [
        (0xFF, 0x5E, 0x57), (0xFF, 0xB3, 0x40), (0x3D, 0xDC, 0x84), (0x3D, 0x9B, 0xFF), (0xB6, 0x6D, 0xFF),
    ]
    static let spectrumColors = spectrum.map { Color(.sRGB, red: $0.0 / 255, green: $0.1 / 255, blue: $0.2 / 255) }

    static func spectrum(at t: Double) -> Color {
        let x = min(max(t, 0), 1) * Double(spectrum.count - 1)
        let i = min(Int(x), spectrum.count - 2)
        let f = x - Double(i)
        let (a, b) = (spectrum[i], spectrum[i + 1])
        return Color(.sRGB, red: (a.0 + (b.0 - a.0) * f) / 255, green: (a.1 + (b.1 - a.1) * f) / 255, blue: (a.2 + (b.2 - a.2) * f) / 255)
    }

    /// Runs clockwise from coral at the bottom left.
    static let ring = AngularGradient(colors: spectrumColors + [spectrumColors[0]], center: .center, startAngle: .degrees(135), endAngle: .degrees(495))
}

/// Blurs what is behind the window, with the window's own corners.
struct WindowBlur: NSViewRepresentable {
    var radius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        view.maskImage = mask
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Fill, sheen and edge lines shared by every piece of glass.
struct GlassSurface: ViewModifier {
    enum Backdrop { case window, content, none }
    var radius: CGFloat
    var fill: Double
    var backdrop: Backdrop

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var isSolid: Bool { !Glass.alwaysClear && (reduceTransparency || contrast == .increased) }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                ZStack {
                    if isSolid {
                        shape.fill(Color(hex: 0x0C0C0E))
                    } else {
                        switch backdrop {
                        case .window: WindowBlur(radius: radius)
                        case .content: shape.fill(.ultraThinMaterial)
                        case .none: EmptyView()
                        }
                        shape.fill(Color(hex: 0x09090B).opacity(fill))
                        shape.fill(LinearGradient(stops: [
                            .init(color: .white.opacity(0.13), location: 0),
                            .init(color: .white.opacity(0.02), location: 0.34),
                            .init(color: .clear, location: 1),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .accessibilityHidden(true)
            }
            .overlay {
                shape.strokeBorder(.white.opacity(isSolid ? 0.45 : 0.11), lineWidth: 1).allowsHitTesting(false)
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.40), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.12)), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func glass(radius: CGFloat, fill: Double, backdrop: GlassSurface.Backdrop = .content) -> some View {
        modifier(GlassSurface(radius: radius, fill: fill, backdrop: backdrop))
    }

    /// Sidebar and cards.
    func card(radius: CGFloat = 20) -> some View { glass(radius: radius, fill: 0.34, backdrop: .none) }
}

struct MainButton: ButtonStyle {
    var height: CGFloat = 46
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color(hex: 0x0A0A0C))
            .padding(.horizontal, 26)
            .frame(minHeight: height)
            .background(Capsule().fill(Glass.text.opacity(configuration.isPressed ? 0.8 : 1)))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Capsule())
    }
}

struct QuietButton: ButtonStyle {
    var height: CGFloat = 46
    var isCompact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: isCompact ? 13 : 14, weight: .semibold))
            .foregroundStyle(Glass.text)
            .padding(.horizontal, isCompact ? 15 : 22)
            .frame(minHeight: height)
            .background(Capsule().fill(.white.opacity(configuration.isPressed ? 0.22 : 0.13)))
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Capsule())
    }
}

struct IconButton: View {
    var symbol: String
    var label: String
    var isOn = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Glass.text)
                .frame(width: 40, height: 40)
                .background(Circle().fill(.white.opacity(isOn ? 0.18 : 0.0001)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Close, minimise and zoom.
struct WindowButtons: View {
    var actions: WindowActions
    var canZoom = false
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            light(0xFF5F57, "xmark", "Close", actions.close)
            light(0xFEBC2E, "minus", "Minimise", actions.minimise)
            light(0x28C840, "plus", "Zoom", canZoom ? actions.zoom : {})
        }
        .onHover { isHovering = $0 }
    }

    private func light(_ hex: UInt32, _ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(Color(hex: hex)).frame(width: 12, height: 12)
                .overlay { if isHovering { Image(systemName: symbol).font(.system(size: 7, weight: .heavy)).foregroundStyle(.black.opacity(0.6)) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// An empty strip that moves the window, since there is no title bar.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}
