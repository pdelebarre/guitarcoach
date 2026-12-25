@preconcurrency import AVFoundation
import Foundation
import Observation

/// Owns the AVFoundation capture session. Uses the front camera, mirrored like
/// the preview. Frames are processed in memory and never stored.
@MainActor
@Observable
final class CameraManager {
    enum State: Equatable, Sendable {
        case idle
        case permissionDenied
        case running
        case failed(String)
    }

    private(set) var state: State = .idle
    @ObservationIgnored private let pipeline = CapturePipeline()

    var session: AVCaptureSession { pipeline.session }

    func requestAccess() async {
        if await !AVCaptureDevice.requestAccess(for: .video) {
            state = .permissionDenied
        }
    }

    /// Starts the session. `onFrame` runs on the capture queue; while it is
    /// busy, late frames are dropped instead of piling up.
    func start(onFrame: @escaping @Sendable (CMSampleBuffer) -> Void) async {
        state = await pipeline.start(onFrame: onFrame)
    }

    func stop() {
        pipeline.stop()
        if state == .running { state = .idle }
    }

    /// Rotates frames so that they are upright in the interface. Must be the
    /// orientation the preview uses, so that overlays line up.
    func setOrientation(_ orientation: AVCaptureVideoOrientation) {
        pipeline.setOrientation(orientation)
    }
}

/// The queue-confined half of the camera: everything here except `session`
/// is only touched on `queue`.
private final class CapturePipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.pdelebarre.guitarcoach.capture", qos: .userInitiated)
    private var onFrame: (@Sendable (CMSampleBuffer) -> Void)?
    private var connection: AVCaptureConnection?
    private var orientation = AVCaptureVideoOrientation.portrait

    func start(onFrame: @escaping @Sendable (CMSampleBuffer) -> Void) async -> CameraManager.State {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                self.onFrame = onFrame
                if connection == nil, let problem = configure() {
                    continuation.resume(returning: .failed(problem))
                    return
                }
                session.startRunning()
                continuation.resume(returning: .running)
            }
        }
    }

    func stop() {
        queue.async { [self] in
            session.stopRunning()
            onFrame = nil
        }
    }

    func setOrientation(_ orientation: AVCaptureVideoOrientation) {
        queue.async { [self] in
            self.orientation = orientation
            if let connection, connection.isVideoOrientationSupported {
                connection.videoOrientation = orientation
            }
        }
    }

    /// Returns a problem description, or `nil` on success.
    private func configure() -> String? {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
            return "no_camera"
        }
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            return "input_error"
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        // The first plane of this format is the brightness image the neck
        // detector needs, so no colour conversion is required.
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { return "output_error" }
        session.addOutput(output)
        guard let connection = output.connection(with: .video) else { return "output_error" }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        if connection.isVideoOrientationSupported {
            connection.videoOrientation = orientation
        }
        self.connection = connection
        return nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        onFrame?(sampleBuffer)
    }
}
