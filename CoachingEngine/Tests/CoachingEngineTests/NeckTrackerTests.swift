import XCTest
@testable import CoachingEngine

final class NeckTrackerTests: XCTestCase {
    private func detection(shiftedBy dx: Double = 0, nutAt nut: Int = 0, known: Bool = true,
                           confidence: Double = 0.9) -> NeckDetection {
        let geometry = FretboardGeometry(
            origin: ImagePoint(x: 100 + dx, y: 200), axis: ImagePoint(x: 1, y: 0),
            a0: 0, a1: 0, b0: 10, b1: 0, p: 800, q: -800, r: 0, slant: 0, firstLineIsHighE: true
        )
        return NeckDetection(geometry: geometry.renumbered(nutAt: nut), stringConfidence: confidence,
                             fretConfidence: confidence, fretNumbersKnown: known, visibleFrets: 0...8)
    }

    private func nutX(_ detection: NeckDetection?) -> Double? {
        detection?.geometry.imagePoint(for: .init(string: 3.5, fret: 0)).x
    }

    func testCarriesFretNumbersWhenTheNutGetsCovered() {
        var tracker = NeckTracker()
        tracker.update(with: .success(detection()), at: 0)
        // Same neck, but this frame starts counting two frets late.
        let tracked = tracker.update(with: .success(detection(shiftedBy: 2, nutAt: 2, known: false)), at: 0.2)
        XCTAssertEqual(tracked?.fretNumbersKnown, true)
        XCTAssertEqual(nutX(tracked) ?? 0, 102, accuracy: 0.5)
    }

    func testOneWrongNumberingDoesNotWin() {
        var tracker = NeckTracker()
        for i in 0..<3 { tracker.update(with: .success(detection()), at: Double(i) * 0.2) }
        let tracked = tracker.update(with: .success(detection(nutAt: 1)), at: 0.8)
        XCTAssertEqual(nutX(tracked) ?? 0, 100, accuracy: 0.5)
    }

    func testRepeatedEvidenceCorrectsTheNumbering() {
        var tracker = NeckTracker()
        tracker.update(with: .success(detection(nutAt: 1)), at: 0)
        for i in 1...4 { tracker.update(with: .success(detection()), at: Double(i) * 0.2) }
        XCTAssertEqual(nutX(tracker.current) ?? 0, 100, accuracy: 0.5)
    }

    func testJumpNeedsConfirmation() {
        var tracker = NeckTracker()
        tracker.update(with: .success(detection()), at: 0)
        var far = detection(shiftedBy: 0)
        far = NeckDetection(geometry: FretboardGeometry(
            origin: ImagePoint(x: 100, y: 500), axis: ImagePoint(x: 1, y: 0),
            a0: 0, a1: 0, b0: 10, b1: 0, p: 800, q: -800, r: 0, slant: 0, firstLineIsHighE: true
        ), stringConfidence: 0.9, fretConfidence: 0.9, fretNumbersKnown: true, visibleFrets: 0...8)
        XCTAssertEqual(tracker.update(with: .success(far), at: 0.2)?.geometry.origin.y, 200)
        XCTAssertEqual(tracker.update(with: .success(far), at: 0.4)?.geometry.origin.y, 500)
    }

    func testHoldsBrieflyThenLetsGo() {
        var tracker = NeckTracker(holdTime: 1)
        tracker.update(with: .success(detection()), at: 0)
        XCTAssertNotNil(tracker.update(with: .failure(.stringsNotFound), at: 0.5))
        XCTAssertNil(tracker.update(with: .failure(.stringsNotFound), at: 1.5))
        XCTAssertEqual(tracker.lastFailure, .stringsNotFound)
    }

    func testLowConfidenceIsNotShown() {
        var tracker = NeckTracker()
        XCTAssertNil(tracker.update(with: .success(detection(confidence: 0.4)), at: 0))
        XCTAssertEqual(tracker.lastFailure, .stringsNotFound)
    }
}

/// From picture to coaching cue, the path the app runs on every frame.
final class ImageToFeedbackTests: XCTestCase {
    private func feedback(index: (string: Double, fret: Double)) throws -> Feedback {
        var neck = SyntheticNeck()
        neck.mirrored = true
        // C major, with the index finger where the test wants it.
        neck.fingers = [index, (4, 1.6), (5, 2.6), (2.5, 3.6)]
        let detection = try NeckDetector().detect(in: neck.render(), hand: neck.hand).get()
        XCTAssertTrue(detection.fretNumbersKnown)
        let tips = zip(Finger.allCases, neck.tips).map { ImageFingertip(finger: $0, point: $1, confidence: 0.9) }
        return GeometryEngine().assess(observation: HandObservation(fingertips: tips, on: detection),
                                       target: StarterChords.cMajor, reference: .detectedNeck)
    }

    func testCorrectCMajorGivesNoCorrection() throws {
        XCTAssertEqual(try feedback(index: (2, 0.6)).cues, [])
    }

    func testWrongStringIsNamed() throws {
        XCTAssertEqual(try feedback(index: (3, 0.6)).cues,
                       [.wrongString(finger: .index, expectedString: 2, actualString: 3)])
    }

    func testWrongFretIsNamed() throws {
        XCTAssertEqual(try feedback(index: (2, 1.5)).cues,
                       [.wrongFret(finger: .index, expectedFret: 1, actualFret: 2)])
    }

    func testFingerOffTheNeckIsMissingNotMisplaced() throws {
        XCTAssertEqual(try feedback(index: (-1, 0.6)).cues, [.missingFinger(finger: .index)])
    }

    func testUnusedUncertainFingerDoesNotBlockFeedback() {
        let observation = HandObservation(fingertips: [
            .init(finger: .index, x: 1.5 / 6, y: 0.125, confidence: 0.9),
            .init(finger: .middle, x: 3.5 / 6, y: 0.375, confidence: 0.9),
            .init(finger: .ring, x: 4.5 / 6, y: 0.625, confidence: 0.9),
            .init(finger: .pinky, x: 0.5, y: 0.9, confidence: 0.35)
        ])
        let result = GeometryEngine().assess(observation: observation, target: StarterChords.cMajor,
                                             reference: NeckReference(visibleFrets: 4))
        XCTAssertEqual(result.cues, [])
    }
}
