import AVFoundation

/// Lucent's settings on the Camera Control button (iPhone 16 and later).
///
/// Light double-press on the button to pick a setting (EV, ISO, Shutter, Focus), then slide to
/// change it. Each change goes through the same model methods as the on-screen dial, so both
/// always agree. Built afresh for every lens, because each lens has its own ISO and shutter range.
///
/// All AVCaptureControl work happens on `queue`; callbacks hop to the main actor.
final class CameraControls: NSObject, AVCaptureSessionControlsDelegate, @unchecked Sendable {

    struct Handlers: Sendable {
        var ev: @Sendable (Double) -> Void
        var iso: @Sendable (Int) -> Void
        var shutter: @Sendable (Int) -> Void
        var focus: @Sendable (Float) -> Void
        /// The button's overlay opened (true) or closed (false); Lucent hides its own dial.
        var fullscreen: @Sendable (Bool) -> Void
        /// The button became active: a good moment to refresh the values it shows.
        var activated: @Sendable () -> Void
    }

    struct Values: Sendable {
        var ev: Double
        var isoIndex: Int?
        var shutterIndex: Int?
        /// 0…1 lens position.
        var focus: Float
    }

    let queue = DispatchQueue(label: "app.lucent.camera.controls", qos: .userInitiated)
    /// In priority order; the session may accept fewer than all of them.
    let controls: [AVCaptureControl]

    private let handlers: Handlers
    private let evSlider: AVCaptureSlider
    private let isoPicker: AVCaptureIndexPicker?
    private let shutterPicker: AVCaptureIndexPicker?
    private let focusSlider: AVCaptureSlider
    private var isActive = false   // touched only on `queue`

    init(evRange: ClosedRange<Double>, isoLabels: [String], shutterLabels: [String], handlers: Handlers) {
        self.handlers = handlers

        let ev = AVCaptureSlider("Exposure", symbolName: "plusminus.circle",
                                 in: Float(evRange.lowerBound)...Float(evRange.upperBound), step: 1.0 / 3.0)
        ev.prominentValues = [0]
        evSlider = ev

        let iso: AVCaptureIndexPicker? = isoLabels.count > 1
            ? AVCaptureIndexPicker("ISO", symbolName: "camera.aperture", localizedIndexTitles: isoLabels) : nil
        isoPicker = iso

        let shutter: AVCaptureIndexPicker? = shutterLabels.count > 1
            ? AVCaptureIndexPicker("Shutter", symbolName: "timer", localizedIndexTitles: shutterLabels) : nil
        shutterPicker = shutter

        // 0 = near, 100 = far. A lens position, not a distance.
        let focus = AVCaptureSlider("Focus", symbolName: "camera.macro", in: 0...100, step: 1)
        focusSlider = focus

        controls = [ev, iso, shutter, focus].compactMap { $0 }
        super.init()

        ev.setActionQueue(queue) { value in handlers.ev(Double(value)) }
        iso?.setActionQueue(queue) { index in handlers.iso(index) }
        shutter?.setActionQueue(queue) { index in handlers.shutter(index) }
        focus.setActionQueue(queue) { value in handlers.focus(value / 100) }
    }

    /// Shows the current values on the button. Skipped while the person is using it, so the
    /// button never jumps under their finger.
    func show(_ values: Values) {
        queue.async { [self] in
            guard !isActive else { return }
            evSlider.value = Float(values.ev)
            if let picker = isoPicker, let index = values.isoIndex,
               picker.localizedIndexTitles.indices.contains(index) {
                picker.selectedIndex = index
            }
            if let picker = shutterPicker, let index = values.shutterIndex,
               picker.localizedIndexTitles.indices.contains(index) {
                picker.selectedIndex = index
            }
            focusSlider.value = (values.focus * 100).rounded()
        }
    }

    // MARK: - AVCaptureSessionControlsDelegate (called on `queue`)

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        handlers.activated()
    }

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {
        isActive = true
        handlers.fullscreen(true)
    }

    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {
        isActive = false
        handlers.fullscreen(false)
    }

    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        isActive = false
    }
}
