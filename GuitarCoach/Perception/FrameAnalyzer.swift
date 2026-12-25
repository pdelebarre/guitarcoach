import CoachingEngine
import CoreMedia
import CoreVideo
import Foundation
import os

/// What one camera frame told us. Holds positions only, never pixels.
struct FrameAnalysis: Sendable {
    enum Problem: Sendable {
        case noHand
        case neck(NeckDetectionFailure)
        /// The grid was found but nothing shows which fret is which.
        case fretNumbersUnknown
    }

    var imageSize: CGSize
    /// Fingertips of the fretting hand, in image pixels.
    var fingertips: [ImageFingertip]
    var neck: NeckDetection?
    /// `nil` when the frame is good enough to coach from.
    var problem: Problem?
}

/// Turns camera frames into a hand placed on a fretboard.
///
/// Hand pose runs on every delivered frame, on the capture queue, so late
/// frames are dropped by AVFoundation. The slower neck search runs on its own
/// queue, one at a time, and the latest neck is reused in between. Pixels stay
/// in memory and are released as soon as the search ends.
final class FrameAnalyzer: @unchecked Sendable {
    private struct NeckState {
        var tracker = NeckTracker()
        var imageSize = CGSize.zero
        var isSearching = false
        var lastSearch = -Double.infinity
    }

    /// Shortest time between two neck searches, in seconds.
    private static let searchInterval = 0.25

    private let recognizer = HandPoseRecognizer()
    private let detector = NeckDetector()
    private let neckQueue = DispatchQueue(label: "com.pdelebarre.guitarcoach.neck", qos: .userInitiated)
    private let state = OSAllocatedUnfairLock(initialState: NeckState())
    private let logger = Logger(subsystem: "com.pdelebarre.GuitarCoach", category: "perception")

    /// Call on the capture queue. Returns `nil` for a frame without pixels.
    func analyze(_ sampleBuffer: CMSampleBuffer) -> FrameAnalysis? {
        guard let pixelBuffer = sampleBuffer.imageBuffer else { return nil }
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds

        let hands: [HandPoseRecognizer.Hand]
        do {
            hands = try recognizer.hands(in: pixelBuffer)
        } catch {
            logger.error("Hand pose failed: \(error.localizedDescription, privacy: .public)")
            hands = []
        }

        startSearchIfIdle(pixelBuffer, size: size, guides: hands.compactMap(\.guide), time: time)
        let (neck, failure) = state.withLock { state in
            state.imageSize == size ? (state.tracker.current, state.tracker.lastFailure) : (nil, nil)
        }

        let hand = frettingHand(among: hands, on: neck)
        let problem: FrameAnalysis.Problem?
        if hand == nil {
            problem = .noHand
        } else if let neck {
            problem = neck.fretNumbersKnown ? nil : .fretNumbersUnknown
        } else {
            problem = .neck(failure ?? .stringsNotFound)
        }
        return FrameAnalysis(imageSize: size, fingertips: hand?.fingertips ?? [], neck: neck, problem: problem)
    }

    /// Forgets the neck, for example when the session stops.
    func reset() {
        state.withLock { $0.tracker = NeckTracker() }
    }

    private func startSearchIfIdle(_ pixelBuffer: CVPixelBuffer, size: CGSize, guides: [HandGuide], time: Double) {
        let shouldStart = state.withLock { state in
            if state.imageSize != size {
                // The device was rotated; old positions mean nothing now.
                state.tracker = NeckTracker()
                state.imageSize = size
            }
            guard !state.isSearching, time - state.lastSearch >= Self.searchInterval else { return false }
            if guides.isEmpty {
                state.tracker.update(with: .failure(.handNotUsable), at: time)
                state.lastSearch = time
                return false
            }
            state.isSearching = true
            state.lastSearch = time
            return true
        }
        guard shouldStart else { return }
        guard let image = GrayImage(luminanceOf: pixelBuffer) else {
            state.withLock { $0.isSearching = false }
            logger.error("Unsupported pixel format")
            return
        }
        neckQueue.async { [self] in
            let results = guides.map { detector.detect(in: image, hand: $0) }
            let result = Self.best(of: results)
            state.withLock { state in
                state.isSearching = false
                guard state.imageSize == size else { return }
                state.tracker.update(with: result, at: time)
            }
        }
    }

    private static func best(
        of results: [Result<NeckDetection, NeckDetectionFailure>]
    ) -> Result<NeckDetection, NeckDetectionFailure> {
        let found = results.compactMap { try? $0.get() }
        let ranked = found.max { a, b in
            (a.fretNumbersKnown ? 1 : 0, a.confidence) < (b.fretNumbersKnown ? 1 : 0, b.confidence)
        }
        if let ranked { return .success(ranked) }
        return results.first ?? .failure(.handNotUsable)
    }

    /// The hand with the most fingertips over the fretboard; before a neck is
    /// found, simply the hand with the most visible fingertips.
    private func frettingHand(among hands: [HandPoseRecognizer.Hand], on neck: NeckDetection?) -> HandPoseRecognizer.Hand? {
        hands.filter { !$0.fingertips.isEmpty }.max { a, b in
            func score(_ hand: HandPoseRecognizer.Hand) -> (Int, Int) {
                let onNeck = neck.map { HandObservation(fingertips: hand.fingertips, on: $0).fingertips.count } ?? 0
                return (onNeck, hand.fingertips.count)
            }
            return score(a) < score(b)
        }
    }
}

extension GrayImage {
    /// Copies the brightness plane of a bi-planar YCbCr buffer.
    init?(luminanceOf pixelBuffer: CVPixelBuffer) {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height)
        for row in 0..<height {
            let start = (base + row * stride).assumingMemoryBound(to: UInt8.self)
            pixels.append(contentsOf: UnsafeBufferPointer(start: start, count: width))
        }
        self.init(width: width, height: height, pixels: pixels)
    }
}
