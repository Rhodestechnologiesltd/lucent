import SwiftUI

/// A horizontal ruler you drag with one thumb. Each tick is one stop (a third-stop for ISO,
/// shutter and EV); the value under the centre mark is the one applied. A light tick of haptics
/// marks every stop and a firmer bump marks the end of the range.
///
/// VoiceOver: the dial is one adjustable element; swipe up or down to change it by one stop.
struct QuickDial: View {
    /// Number of stops.
    let count: Int
    /// The stop currently applied (from the model).
    let index: Int
    /// Points of drag per stop. Smaller means faster.
    var spacing: CGFloat = 12
    /// Whether the control is under manual control (accent) or following the camera (quiet).
    var isManual: Bool
    /// Long ticks with a label, e.g. full stops.
    let isMajor: (Int) -> Bool
    /// Label for a major tick; nil draws the tick without text.
    let tickLabel: (Int) -> String?
    /// What VoiceOver reads for a stop.
    let valueText: (Int) -> String
    let accessibilityTitle: String
    let onChange: (Int) -> Void

    @State private var dragStart: Int?
    @State private var dragOffset: CGFloat = 0
    @State private var lastSent: Int?
    @State private var detents = 0
    @State private var endHits = 0
    @State private var atEnd = false

    var body: some View {
        Canvas { context, size in
            draw(in: &context, size: size)
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(drag)
        .sensoryFeedback(.selection, trigger: detents)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.8), trigger: endHits)
        .accessibilityElement()
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(count > 0 ? valueText(clamp(index)) : "")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(by: 1)
            case .decrement: step(by: -1)
            @unknown default: break
            }
        }
    }

    // MARK: - Interaction

    private var drag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard count > 1 else { return }
                let start = dragStart ?? clamp(index)
                if dragStart == nil { dragStart = start }
                // Dragging left brings higher values to the centre, like moving a ruler.
                let raw = Double(start) - Double(value.translation.width / spacing)
                let target = Int(raw.rounded())
                let clamped = clamp(target)
                let pastEnd = target != clamped
                if pastEnd && !atEnd { endHits += 1 }
                atEnd = pastEnd
                dragOffset = value.translation.width
                if clamped != (lastSent ?? start) {
                    lastSent = clamped
                    detents += 1
                    onChange(clamped)
                }
            }
            .onEnded { _ in
                dragStart = nil
                lastSent = nil
                dragOffset = 0
                atEnd = false
            }
    }

    private func step(by delta: Int) {
        let next = clamp(index + delta)
        guard next != index else { return }
        onChange(next)
    }

    private func clamp(_ value: Int) -> Int { min(max(value, 0), max(count - 1, 0)) }

    /// Fractional position while dragging, so the ruler moves smoothly under the thumb.
    private var position: Double {
        guard let start = dragStart else { return Double(clamp(index)) }
        let raw = Double(start) - Double(dragOffset / spacing)
        return min(max(raw, 0), Double(max(count - 1, 0)))
    }

    // MARK: - Drawing

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard count > 0 else { return }
        let mid = size.width / 2
        let baseline = size.height - 6
        let pos = position
        let visible = Int((mid / spacing).rounded(.up)) + 1
        let first = max(0, Int(pos) - visible)
        let last = min(count - 1, Int(pos) + visible)
        let tickColor = isManual ? Palette.ink : Palette.quiet

        if first <= last {
            for i in first...last {
                let x = mid + CGFloat(Double(i) - pos) * spacing
                // Fade towards the edges so the centre reads first.
                let fade = max(0.15, 1 - abs(x - mid) / mid)
                let major = isMajor(i)
                let height: CGFloat = major ? 14 : 7
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: baseline))
                tick.addLine(to: CGPoint(x: x, y: baseline - height))
                context.stroke(tick, with: .color(tickColor.opacity(fade)), lineWidth: major ? 1.5 : 1)
                if major, let label = tickLabel(i) {
                    let text = Text(label)
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(tickColor.opacity(fade))
                    context.draw(text, at: CGPoint(x: x, y: baseline - height - 9), anchor: .center)
                }
            }
        }

        // Centre mark: the value that is applied.
        var mark = Path()
        mark.move(to: CGPoint(x: mid, y: baseline + 4))
        mark.addLine(to: CGPoint(x: mid, y: baseline - 22))
        context.stroke(mark, with: .color(Palette.ink), lineWidth: isManual ? 2.5 : 1.5)
    }
}

/// Builds dial descriptions for each control from the model's stops.
enum DialScales {
    /// ISO full stops are powers of two from 100 (25, 50, 100, 200 …).
    static func isFullIsoStop(_ iso: Double) -> Bool {
        let stops = log2(iso / 100)
        return abs(stops - stops.rounded()) < 0.06
    }

    /// Shutter full stops sit near powers of two (1/1000 ≈ 2⁻¹⁰, 1/125 ≈ 2⁻⁷, 1/60 ≈ 2⁻⁶ …).
    static func isFullShutterStop(_ seconds: Double) -> Bool {
        let stops = log2(seconds)
        return abs(stops - stops.rounded()) < 0.12
    }

    /// EV in third-stops across the lens's range.
    static func evStops(_ range: ClosedRange<Double>) -> [Double] {
        let lo = (range.lowerBound * 3).rounded(.up) / 3
        let count = Int(((range.upperBound - lo) * 3).rounded(.down)) + 1
        return (0..<max(count, 1)).map { lo + Double($0) / 3 }
    }

    static let kelvinStops: [Double] = stride(from: 2000.0, through: 10000.0, by: 100).map { $0 }
}
