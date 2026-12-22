import SwiftUI
import VaultCrypto

/// The 25 bolts on their glowing tile. Drag to draw, click bolts one by one, or use the arrow
/// keys and Space. Return finishes.
struct PatternPad: View {
    var state: AppModel.PadState
    var isEnabled = true
    var onFinish: (BoltPattern) -> Void

    @State private var pattern: BoltPattern
    @State private var pointer: CGPoint?
    @State private var cursor: Int?
    @State private var shake: CGFloat = 0
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: AppModel.PadState, isEnabled: Bool = true, showing pattern: BoltPattern = BoltPattern(), onFinish: @escaping (BoltPattern) -> Void) {
        self.state = state
        self.isEnabled = isEnabled
        self.onFinish = onFinish
        _pattern = State(initialValue: pattern)
    }

    static let side: CGFloat = 390
    private let spacing: CGFloat = 80

    var body: some View {
        ZStack {
            tile
            lines
            ForEach(0..<BoltPattern.boltCount, id: \.self) { bolt in
                Bolt(color: color(of: bolt), hasCursor: isFocused && cursor == bolt, reduceMotion: reduceMotion)
                    .position(center(bolt))
                    .accessibilityElement()
                    .accessibilityLabel("Bolt, row \(bolt / 5 + 1), column \(bolt % 5 + 1)")
                    .accessibilityValue(pattern.contains(bolt) ? "Selected" : "")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { add(bolt) }
            }
        }
        .frame(width: Self.side, height: Self.side)
        .contentShape(Rectangle())
        .gesture(drag)
        .modifier(Shake(amount: shake))
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(action: press)
        .opacity(isEnabled ? 1 : 0.5)
        .allowsHitTesting(isEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pattern grid")
        .accessibilityAction(named: "Done") { finish() }
        .accessibilityAction(named: "Clear") { clear() }
        .onAppear { isFocused = true }
        .onChange(of: state) { _, new in
            switch new {
            case .wrong: if !reduceMotion { withAnimation(.linear(duration: 0.4)) { shake += 1 } }
            case .idle: clear()
            case .right: break
            }
        }
    }

    private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: 44, style: .continuous)
        return ZStack {
            RoundedRectangle(cornerRadius: 50, style: .continuous).fill(Glass.ring).padding(-7).blur(radius: 15).opacity(0.85)
            shape.fill(Color(hex: 0x08080A).opacity(0.86))
            shape.strokeBorder(.white.opacity(0.10), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private var lines: some View {
        Canvas { context, _ in
            let points = pattern.bolts.map(center)
            for (index, pair) in zip(points, points.dropFirst()).enumerated() {
                var path = Path()
                path.move(to: pair.0)
                path.addLine(to: pair.1)
                let shading = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [color(of: pattern.bolts[index]), color(of: pattern.bolts[index + 1])].compactMap { $0 }),
                    startPoint: pair.0, endPoint: pair.1)
                var glow = context
                glow.opacity = 0.25
                glow.stroke(path, with: shading, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                context.stroke(path, with: shading, style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
            if let pointer, let last = pattern.bolts.last, let color = color(of: last) {
                var path = Path()
                path.move(to: center(last))
                path.addLine(to: pointer)
                context.stroke(path, with: .color(color.opacity(0.7)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Blends through the spectrum in the order drawn. Nil when the bolt isn't lit.
    private func color(of bolt: Int) -> Color? {
        guard let order = pattern.bolts.firstIndex(of: bolt) else { return nil }
        switch state {
        case .wrong: return Glass.coral
        case .right: return Glass.green
        case .idle: return Glass.spectrum(at: Double(order) / Double(max(pattern.count - 1, 6)))
        }
    }

    // MARK: Input

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                isFocused = true
                if let bolt = bolt(at: value.location) { add(bolt) }
                if isDrag(value) { pointer = value.location }
            }
            .onEnded { value in
                pointer = nil
                // A click adds one bolt and waits for more; a drag is a finished pattern.
                if isDrag(value) { finish() }
            }
    }

    private func isDrag(_ value: DragGesture.Value) -> Bool { hypot(value.translation.width, value.translation.height) > spacing / 2 }

    private func press(_ press: KeyPress) -> KeyPress.Result {
        guard isEnabled else { return .ignored }
        switch press.key {
        case .upArrow: move(0, -1)
        case .downArrow: move(0, 1)
        case .leftArrow: move(-1, 0)
        case .rightArrow: move(1, 0)
        case .space: if let cursor { add(cursor) } else { cursor = 12 }
        case .return: finish()
        case .escape, .delete: clear()
        default: return .ignored
        }
        return .handled
    }

    private func move(_ x: Int, _ y: Int) {
        guard let current = cursor else { cursor = 12; return }
        cursor = min(max(current / 5 + y, 0), 4) * 5 + min(max(current % 5 + x, 0), 4)
    }

    private func add(_ bolt: Int) {
        guard state == .idle else { return }
        pattern.append(bolt)
    }

    private func clear() { pattern.reset(); pointer = nil }

    private func finish() {
        guard !pattern.isEmpty, state == .idle else { return }
        let drawn = pattern
        onFinish(drawn)
        // While it's being checked the bolts stay lit; the next screen or a wrong answer clears them.
    }

    private func center(_ bolt: Int) -> CGPoint { CGPoint(x: 35 + CGFloat(bolt % 5) * spacing, y: 35 + CGFloat(bolt / 5) * spacing) }

    private func bolt(at point: CGPoint) -> Int? {
        (0..<BoltPattern.boltCount).first { hypot(center($0).x - point.x, center($0).y - point.y) < 28 }
    }
}

private struct Bolt: View {
    var color: Color?
    var hasCursor: Bool
    var reduceMotion: Bool

    var body: some View {
        ZStack {
            Circle().fill(color ?? Color(hex: 0x3A3A40))
            Circle().fill(RadialGradient(colors: [.white.opacity(color == nil ? 0.55 : 0.6), .clear], center: UnitPoint(x: 0.34, y: 0.28), startRadius: 0, endRadius: 12))
            Circle().fill(LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom))
            Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1)
        }
        .frame(width: 34, height: 34)
        .shadow(color: color?.opacity(0.7) ?? .black.opacity(0.6), radius: color == nil ? 3 : 10, y: color == nil ? 2 : 0)
        .overlay { if hasCursor { Circle().strokeBorder(.white, lineWidth: 2).padding(-5) } }
        .scaleEffect(color == nil || reduceMotion ? 1 : 1.0001)
        .modifier(Pop(isLit: color != nil, isOff: reduceMotion))
    }
}

/// A bolt pops from 85% to full size as it lights.
private struct Pop: ViewModifier {
    var isLit: Bool
    var isOff: Bool
    @State private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content.scaleEffect(scale).onChange(of: isLit) { _, lit in
            guard lit, !isOff else { return }
            scale = 0.85
            withAnimation(.easeOut(duration: 0.12)) { scale = 1 }
        }
    }
}

private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat { get { amount } set { amount = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: 9 * sin(amount * .pi * 6), y: 0)) }
}
