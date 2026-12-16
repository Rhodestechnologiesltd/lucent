@preconcurrency import AVFoundation
import SwiftUI

/// Shows the live camera feed using Apple's own preview layer (the lowest-latency option).
/// Taps are converted to camera coordinates here, because only the preview layer knows how the
/// image is scaled and rotated on screen.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// Called with the tap in camera coordinates (0–1) and in view coordinates.
    /// true fills the view (cropping the sides of the 3:4 picture); false shows the whole picture.
    var fill: Bool = false
    var onTap: (_ devicePoint: CGPoint, _ viewPoint: CGPoint) -> Void = { _, _ in }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        view.onTap = onTap
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.onTap = onTap
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if uiView.previewLayer.videoGravity != gravity { uiView.previewLayer.videoGravity = gravity }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var onTap: (CGPoint, CGPoint) -> Void = { _, _ in }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // layerClass guarantees the type.
            layer as! AVCaptureVideoPreviewLayer
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        }

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            let viewPoint = recognizer.location(in: self)
            let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: viewPoint)
            onTap(devicePoint, viewPoint)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The interface is portrait-only, so the preview is always upright at 90°.
            if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        }
    }
}
