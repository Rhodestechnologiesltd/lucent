import CoreMotion
import Foundation
import Observation

/// Detects when the phone is held still (on a tripod or braced), so the Night profile can use a
/// slower shutter. Uses the gyroscope only; needs no permission. Runs only while a profile asks.
@MainActor
@Observable
final class MotionMonitor {

    private(set) var isSteady = false

    /// Called on the main actor when `isSteady` changes.
    @ObservationIgnored var onChange: ((Bool) -> Void)?

    @ObservationIgnored private let manager = CMMotionManager()
    @ObservationIgnored private var stillSince: Date?

    /// Rotation below this (rad/s) counts as still.
    private let stillThreshold = 0.04
    /// How long it must stay still before the slower shutter is used.
    private let stillDuration: TimeInterval = 1.5

    var isRunning: Bool { manager.isGyroActive }

    func start() {
        guard manager.isGyroAvailable, !manager.isGyroActive else { return }
        manager.gyroUpdateInterval = 0.1
        manager.startGyroUpdates(to: .main) { [weak self] data, _ in
            guard let rate = data?.rotationRate else { return }
            let magnitude = (rate.x * rate.x + rate.y * rate.y + rate.z * rate.z).squareRoot()
            MainActor.assumeIsolated {
                self?.update(magnitude: magnitude)
            }
        }
    }

    func stop() {
        if manager.isGyroActive { manager.stopGyroUpdates() }
        stillSince = nil
        setSteady(false)
    }

    private func update(magnitude: Double) {
        if magnitude < stillThreshold {
            let since = stillSince ?? Date()
            stillSince = since
            if Date().timeIntervalSince(since) >= stillDuration { setSteady(true) }
        } else {
            stillSince = nil
            setSteady(false)
        }
    }

    private func setSteady(_ value: Bool) {
        guard value != isSteady else { return }
        isSteady = value
        onChange?(value)
    }
}
