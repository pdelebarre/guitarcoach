import Foundation

/// The fretting-hand landmarks the neck detector uses as a guide. The hand
/// tells it where the neck is, roughly how large it is, which end is the nut
/// and which edge carries the high E string. All of this holds for mirrored
/// images and for left-handed players.
public struct HandGuide: Sendable {
    public let wrist: ImagePoint
    public let indexKnuckle: ImagePoint
    public let middleKnuckle: ImagePoint
    public let littleKnuckle: ImagePoint
    /// Index, middle, ring and little fingertips that were found.
    public let fingertips: [ImagePoint]
    /// Bones of the hand as segments; pixels near them are treated as hidden.
    public let bones: [(ImagePoint, ImagePoint)]

    public init(wrist: ImagePoint, indexKnuckle: ImagePoint, middleKnuckle: ImagePoint,
                littleKnuckle: ImagePoint, fingertips: [ImagePoint],
                bones: [(ImagePoint, ImagePoint)]) {
        self.wrist = wrist
        self.indexKnuckle = indexKnuckle
        self.middleKnuckle = middleKnuckle
        self.littleKnuckle = littleKnuckle
        self.fingertips = fingertips
        self.bones = bones
    }

    /// Approximate image scale from typical adult palm proportions. The larger
    /// of two estimates is used because foreshortening only ever shrinks them.
    var pixelsPerMillimetre: Double {
        max((middleKnuckle - wrist).length / 95, (littleKnuckle - indexKnuckle).length / 62)
    }

    var fingertipCentre: ImagePoint {
        guard !fingertips.isEmpty else { return middleKnuckle }
        return fingertips.reduce(ImagePoint(x: 0, y: 0), +) * (1 / Double(fingertips.count))
    }

    /// The same guide for a picture the hand has left: it still tells where the
    /// neck was, but no longer covers anything.
    public var withoutHand: HandGuide {
        HandGuide(wrist: wrist, indexKnuckle: indexKnuckle, middleKnuckle: middleKnuckle,
                  littleKnuckle: littleKnuckle, fingertips: fingertips, bones: [])
    }

    func scaled(by k: Double) -> HandGuide {
        HandGuide(wrist: wrist * k, indexKnuckle: indexKnuckle * k, middleKnuckle: middleKnuckle * k,
                  littleKnuckle: littleKnuckle * k, fingertips: fingertips.map { $0 * k },
                  bones: bones.map { ($0.0 * k, $0.1 * k) })
    }
}
