import SwiftUI
import VaultCrypto

/// A plain 5×5 pad. Drag to draw, or click bolts one by one and press Return.
/// Phase 1 replaces the look and adds arrow keys and VoiceOver.
struct PatternPad: View {
    var onFinish: (BoltPattern) -> Void

    @State private var pattern = BoltPattern()
    @State private var pointer: CGPoint?

    private let side: CGFloat = 320
    private var spacing: CGFloat { side / CGFloat(BoltPattern.columns) }

    var body: some View {
        VStack(spacing: 12) {
            Canvas { context, _ in
                var line = Path()
                line.addLines(pattern.bolts.map(center) + (pattern.isEmpty ? [] : [pointer].compactMap { $0 }))
                context.stroke(line, with: .color(.accentColor), lineWidth: 4)
                for bolt in 0..<BoltPattern.boltCount {
                    let point = center(bolt)
                    let dot = Path(ellipseIn: CGRect(x: point.x - 11, y: point.y - 11, width: 22, height: 22))
                    context.fill(dot, with: .color(pattern.contains(bolt) ? .accentColor : .secondary))
                }
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .gesture(drag)
            .accessibilityLabel("Pattern grid")

            HStack {
                Button("Clear") { pattern.reset() }
                Button("Done") { finish() }
                    .keyboardShortcut(.defaultAction)
            }
            .disabled(pattern.isEmpty)
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if let bolt = bolt(at: value.location) { pattern.append(bolt) }
                if isDrag(value) { pointer = value.location }
            }
            .onEnded { value in
                pointer = nil
                // A click adds one bolt and waits for more; a drag is a finished pattern.
                if isDrag(value), !pattern.isEmpty { finish() }
            }
    }

    private func isDrag(_ value: DragGesture.Value) -> Bool {
        hypot(value.translation.width, value.translation.height) > spacing / 2
    }

    private func finish() {
        let drawn = pattern
        pattern.reset()
        onFinish(drawn)
    }

    private func center(_ bolt: Int) -> CGPoint {
        CGPoint(x: (CGFloat(bolt % BoltPattern.columns) + 0.5) * spacing, y: (CGFloat(bolt / BoltPattern.columns) + 0.5) * spacing)
    }

    private func bolt(at point: CGPoint) -> Int? {
        (0..<BoltPattern.boltCount).first {
            let center = center($0)
            return hypot(center.x - point.x, center.y - point.y) < spacing * 0.36
        }
    }
}
