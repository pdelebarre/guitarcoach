import CoachingEngine
import CoreVideo
import Vision

/// Runs Vision hand-pose detection and reports landmarks in image pixels with
/// a top-left origin. It knows nothing about the guitar; placing the hand on
/// the fretboard is the job of `NeckDetector` and `HandObservation`.
struct HandPoseRecognizer {
    struct Hand: Sendable {
        /// `nil` when the palm is too uncertain to guide the neck search.
        var guide: HandGuide?
        var fingertips: [ImageFingertip]
    }

    private typealias Joint = VNHumanHandPoseObservation.JointName

    private static let minJointConfidence: Float = 0.3
    private static let tips: [(Finger, Joint)] = [
        (.index, .indexTip), (.middle, .middleTip), (.ring, .ringTip), (.pinky, .littleTip)
    ]
    private static let chains: [[Joint]] = [
        [.wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip],
        [.wrist, .indexMCP, .indexPIP, .indexDIP, .indexTip],
        [.wrist, .middleMCP, .middlePIP, .middleDIP, .middleTip],
        [.wrist, .ringMCP, .ringPIP, .ringDIP, .ringTip],
        [.wrist, .littleMCP, .littlePIP, .littleDIP, .littleTip],
        [.indexMCP, .middleMCP, .ringMCP, .littleMCP]
    ]

    /// Finds up to two hands, because the strumming hand is often in view too.
    /// The buffer must already be upright; `CameraManager` guarantees that.
    func hands(in pixelBuffer: CVPixelBuffer) throws -> [Hand] {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        try VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up).perform([request])

        let width = Double(CVPixelBufferGetWidth(pixelBuffer))
        let height = Double(CVPixelBufferGetHeight(pixelBuffer))
        return try (request.results ?? []).map { observation in
            var points: [Joint: ImagePoint] = [:]
            var confidences: [Joint: Double] = [:]
            for (joint, point) in try observation.recognizedPoints(.all)
            where point.confidence > Self.minJointConfidence {
                // Vision's origin is bottom-left; everything else here is top-left.
                points[joint] = ImagePoint(x: Double(point.location.x) * width,
                                           y: (1 - Double(point.location.y)) * height)
                confidences[joint] = Double(point.confidence)
            }
            let fingertips = Self.tips.compactMap { finger, joint in
                points[joint].map {
                    ImageFingertip(finger: finger, point: $0, confidence: confidences[joint] ?? 0)
                }
            }
            return Hand(guide: Self.guide(from: points, fingertips: fingertips), fingertips: fingertips)
        }
    }

    private static func guide(from points: [Joint: ImagePoint], fingertips: [ImageFingertip]) -> HandGuide? {
        guard let wrist = points[.wrist], let index = points[.indexMCP],
              let middle = points[.middleMCP], let little = points[.littleMCP] else { return nil }
        let bones = chains.flatMap { chain in
            zip(chain, chain.dropFirst()).compactMap { a, b -> (ImagePoint, ImagePoint)? in
                guard let from = points[a], let to = points[b] else { return nil }
                return (from, to)
            }
        }
        return HandGuide(wrist: wrist, indexKnuckle: index, middleKnuckle: middle, littleKnuckle: little,
                         fingertips: fingertips.map(\.point), bones: bones)
    }
}
