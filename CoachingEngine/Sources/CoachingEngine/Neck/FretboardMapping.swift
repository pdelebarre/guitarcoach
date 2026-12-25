import Foundation

/// A fingertip as the hand-pose model reports it, in image pixels.
public struct ImageFingertip: Equatable, Sendable {
    public let finger: Finger
    public let point: ImagePoint
    public let confidence: Double

    public init(finger: Finger, point: ImagePoint, confidence: Double) {
        self.finger = finger
        self.point = point
        self.confidence = confidence
    }
}

extension NeckReference {
    /// The reference that matches `HandObservation(fingertips:on:)`: one cell
    /// per fret space over the first twelve frets.
    public static let detectedNeck = NeckReference(visibleFrets: 12, fretTolerance: 0.35, minConfidence: 0.6)
}

extension HandObservation {
    /// Places fingertips on a detected neck. Fingers that are not over the
    /// fretboard are left out rather than pushed onto the nearest string.
    public init(fingertips: [ImageFingertip], on neck: NeckDetection) {
        let frets = Double(NeckReference.detectedNeck.visibleFrets)
        self.init(fingertips: fingertips.compactMap { tip in
            guard let position = neck.geometry.position(at: tip.point),
                  position.string > 0.3, position.string < 6.7,
                  position.fret > -0.3, position.fret < frets else { return nil }
            return ObservedFingertip(
                finger: tip.finger,
                x: min(max((position.string - 0.5) / 6, 0), 1),
                y: max(position.fret, 0) / frets,
                confidence: tip.confidence
            )
        })
    }
}
