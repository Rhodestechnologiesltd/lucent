import CoreMotion
import Observation
import SwiftUI

/// Reads how far the phone is tilted left or right from gravity, for the level guide.
/// Uses device motion (no permission needed), about 30 times a second, only while shown.
@MainActor
@Observable
final class LevelMonitor {

    /// Clockwise tilt in degrees; 0 is level. Nil when the phone points up or down, where a
    /// horizon has no meaning.
    private(set) var rollDegrees: Double?

    /// Within this many degrees counts as level.
    static let tolerance = 1.0

    var isLevel: Bool { rollDegrees.map { abs($0) <= Self.tolerance } ?? false }

    @ObservationIgnored private let manager = CMMotionManager()
    @ObservationIgnored private var smoothed: Double?

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let gravity = motion?.gravity else { return }
            let x = gravity.x, y = gravity.y, z = gravity.z
            MainActor.assumeIsolated {
                self?.update(x: x, y: y, z: z)
            }
        }
    }

    func stop() {
        if manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
        smoothed = nil
        rollDegrees = nil
    }

    private func update(x: Double, y: Double, z: Double) {
        // Pointing at the sky or the floor: hide the guide.
        guard abs(z) < 0.85 else {
            smoothed = nil
            rollDegrees = nil
            return
        }
        // Portrait: gravity is (0, -1, 0) when level; tilting clockwise moves it towards +x.
        let roll = atan2(x, -y) * 180 / .pi
        let next = smoothed.map { $0 + (roll - $0) * 0.35 } ?? roll
        smoothed = next
        // Only publish visible changes, to keep redraws cheap.
        if rollDegrees == nil || abs((rollDegrees ?? 0) - next) > 0.1 {
            rollDegrees = next
        }
    }
}

/// A horizon line across the viewfinder. It stays parallel to the real horizon; when the
/// phone is level it turns cyan and a light tap is felt.
struct LevelGuideView: View {
    let monitor: LevelMonitor

    private static let levelColor = Palette.focus

    var body: some View {
        if let roll = monitor.rollDegrees, abs(roll) < 45 {
            let level = monitor.isLevel
            ZStack {
                // Fixed reference: short marks at the edges of the frame's centre line.
                HStack {
                    Rectangle().frame(width: 18, height: 1)
                    Spacer()
                    Rectangle().frame(width: 18, height: 1)
                }
                .foregroundStyle(Palette.ink.opacity(0.5))
                .frame(width: 220)

                // The horizon, counter-rotated against the phone's tilt.
                HStack(spacing: 24) {
                    Rectangle().frame(width: 80, height: level ? 2 : 1)
                    Rectangle().frame(width: 80, height: level ? 2 : 1)
                }
                .foregroundStyle(level ? Self.levelColor : Palette.ink.opacity(0.85))
                .rotationEffect(.degrees(level ? 0 : -roll))

                if !level {
                    Text("\(Int(abs(roll).rounded()))°")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Palette.ink.opacity(0.85))
                        .offset(y: 14)
                }
            }
            .allowsHitTesting(false)
            .sensoryFeedback(.impact(weight: .light), trigger: level) { _, new in new }
            .accessibilityElement()
            .accessibilityLabel("Level")
            .accessibilityValue(level ? "Level" : "Tilted \(Int(abs(roll).rounded())) degrees \(roll > 0 ? "right" : "left")")
        }
    }
}
