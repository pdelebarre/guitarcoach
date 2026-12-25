import AVFoundation
import SwiftUI
import UIKit

/// Shows the camera and keeps it upright in the interface. Reports the
/// orientation it uses, so that analysed frames are rotated the same way and
/// overlays line up with the picture.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onOrientationChange: (AVCaptureVideoOrientation) -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer?.videoGravity = .resizeAspect
        view.previewLayer?.session = session
        view.onOrientationChange = onOrientationChange
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.onOrientationChange = onOrientationChange
    }

    final class PreviewView: UIView {
        var onOrientationChange: ((AVCaptureVideoOrientation) -> Void)?
        private var reported: AVCaptureVideoOrientation?

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }

        override init(frame: CGRect) {
            super.init(frame: frame)
            // Turning from one landscape side to the other does not trigger a
            // layout pass, so listen for device rotation as well.
            NotificationCenter.default.addObserver(
                self, selector: #selector(deviceRotated),
                name: UIDevice.orientationDidChangeNotification, object: nil
            )
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateOrientation()
        }

        @objc private func deviceRotated() {
            // The interface orientation settles shortly after the device one.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.updateOrientation()
            }
        }

        private func updateOrientation() {
            guard let interface = window?.windowScene?.interfaceOrientation else { return }
            let orientation: AVCaptureVideoOrientation
            switch interface {
            case .portraitUpsideDown: orientation = .portraitUpsideDown
            case .landscapeLeft: orientation = .landscapeLeft
            case .landscapeRight: orientation = .landscapeRight
            default: orientation = .portrait
            }
            if let connection = previewLayer?.connection, connection.isVideoOrientationSupported,
               connection.videoOrientation != orientation {
                connection.videoOrientation = orientation
            }
            if reported != orientation {
                reported = orientation
                onOrientationChange?(orientation)
            }
        }
    }
}
