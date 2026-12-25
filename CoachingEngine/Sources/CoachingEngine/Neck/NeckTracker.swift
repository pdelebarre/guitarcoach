import Foundation

/// Keeps the detected neck steady between frames.
///
/// Holds the last good neck through short dropouts, ignores one-off outliers,
/// and carries fret numbers over from a frame where the nut or the inlays were
/// clear to later frames where the hand covers them.
///
/// The learner can also point at the nut. That outranks the detector's own
/// numbering for as long as the neck is not lost.
public struct NeckTracker: Sendable {
    /// How long a neck stays valid without a new detection, in seconds.
    public let holdTime: Double
    /// Detections below this confidence are treated as "not found".
    public let minConfidence: Double

    public private(set) var current: NeckDetection?
    /// Why the latest frame produced no neck; `nil` when it did.
    public private(set) var lastFailure: NeckDetectionFailure?

    private var lastSeen = -Double.infinity
    private var pending: NeckDetection?
    /// How sure we are of the current fret numbers.
    private var numberingVotes = 0
    /// The current fret numbers come from the learner.
    private var nutIsConfirmed = false

    /// While true, automatic fret numbers are ignored until the learner points
    /// at the nut. Set it when they say the numbers are wrong.
    public var isAwaitingNut = false {
        didSet {
            guard isAwaitingNut else { return }
            nutIsConfirmed = false
            numberingVotes = 0
            current = current?.renumbered(by: 0, known: false)
        }
    }

    public init(holdTime: Double = 1.5, minConfidence: Double = 0.6) {
        self.holdTime = holdTime
        self.minConfidence = minConfidence
    }

    /// Feeds one detection result taken at `time` seconds.
    @discardableResult
    public mutating func update(with result: Result<NeckDetection, NeckDetectionFailure>, at time: Double) -> NeckDetection? {
        if time - lastSeen > holdTime { reset() }
        switch result {
        case .failure(let failure):
            lastFailure = failure
        case .success(let detection) where detection.confidence < minConfidence:
            lastFailure = detection.stringConfidence < minConfidence ? .stringsNotFound : .fretsNotFound
        case .success(let detection):
            lastFailure = nil
            accept(detection, at: time)
        }
        return current
    }

    /// Forgets the neck, for example when the picture was rotated.
    public mutating func reset() {
        lastFailure = nil
        lastSeen = -.infinity
        nutIsConfirmed = false
        current = nil
        pending = nil
        numberingVotes = 0
    }

    /// Numbers the frets from a point on the nut, in image pixels. Returns
    /// false when there is no neck there, or too few frets on its body side for
    /// the point to be the nut.
    public mutating func setNut(at point: ImagePoint) -> Bool {
        guard let position = current?.geometry.position(at: point),
              position.string > -1, position.string < 8 else { return false }
        return moveNut(by: Int(position.fret.rounded()))
    }

    /// Moves the nut by whole frets, positive toward the body.
    public mutating func moveNut(by frets: Int) -> Bool {
        guard let neck = current, neck.visibleFrets.upperBound - frets >= 3 else { return false }
        current = neck.renumbered(by: -frets, known: true)
        nutIsConfirmed = true
        isAwaitingNut = false
        return true
    }

    private mutating func accept(_ found: NeckDetection, at time: Double) {
        let detection = isAwaitingNut ? found.renumbered(by: 0, known: false) : found
        guard let previous = current else {
            current = detection
            numberingVotes = detection.fretNumbersKnown ? 1 : 0
            lastSeen = time
            return
        }
        guard let shift = Self.fretShift(from: previous, to: detection) else {
            // Numbers from the learner cannot be carried over to another place,
            // so keep them until the neck they belong to is really gone.
            guard !nutIsConfirmed else { return }
            // Somewhere else entirely: believe it only when seen twice.
            if let pending, Self.fretShift(from: pending, to: detection) != nil {
                current = detection
                numberingVotes = detection.fretNumbersKnown ? 1 : 0
                self.pending = nil
                lastSeen = time
            } else {
                pending = detection
            }
            return
        }
        pending = nil
        lastSeen = time
        if detection.fretNumbersKnown, !nutIsConfirmed {
            if !previous.fretNumbersKnown {
                current = detection
                numberingVotes = 1
                return
            }
            if shift == 0 {
                numberingVotes = min(numberingVotes + 1, 5)
                current = detection
                return
            }
            numberingVotes -= 1
            if numberingVotes < 0 {
                numberingVotes = 1
                current = detection
                return
            }
        }
        // Keep the established numbers on the new, fresher position.
        current = detection.renumbered(by: shift, known: previous.fretNumbersKnown)
    }

    /// Whole frets to add to `b`'s numbers to agree with `a`, or `nil` when the
    /// two do not describe the same neck in about the same place.
    static func fretShift(from a: NeckDetection, to b: NeckDetection) -> Int? {
        let middle = Double(b.visibleFrets.lowerBound + b.visibleFrets.upperBound) / 2
        var shifts: [Double] = []
        for string in [1.0, 6] {
            for fret in [middle - 1, middle + 1] {
                let point = b.geometry.imagePoint(for: FretboardPosition(string: string, fret: fret))
                guard let position = a.geometry.position(at: point),
                      abs(position.string - string) < 0.6 else { return nil }
                shifts.append(position.fret - fret)
            }
        }
        let shift = (shifts.reduce(0, +) / Double(shifts.count)).rounded()
        guard shifts.allSatisfy({ abs($0 - shift) < 0.35 }) else { return nil }
        return Int(shift)
    }
}

extension NeckDetection {
    func renumbered(by shift: Int, known: Bool) -> NeckDetection {
        NeckDetection(
            geometry: geometry.renumbered(nutAt: -shift),
            stringConfidence: stringConfidence,
            fretConfidence: fretConfidence,
            fretNumbersKnown: known,
            visibleFrets: max(0, visibleFrets.lowerBound + shift)...max(0, visibleFrets.upperBound + shift)
        )
    }
}
