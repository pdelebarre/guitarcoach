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

    // MARK: - Tapping the nut

    private func point(_ detection: NeckDetection, string: Double = 3.5, fret: Double) -> ImagePoint {
        detection.geometry.imagePoint(for: .init(string: string, fret: fret))
    }

    func testTappingTheNutNumbersTheFrets() {
        var tracker = NeckTracker()
        // Counted two frets late: the real nut is at x = 100.
        tracker.update(with: .success(detection(nutAt: 2, known: false)), at: 0)
        // A finger is not exact; land a little beside the nut.
        XCTAssertTrue(tracker.setNut(at: ImagePoint(x: 108, y: 220)))
        XCTAssertEqual(tracker.current?.fretNumbersKnown, true)
        XCTAssertEqual(nutX(tracker.current) ?? 0, 100, accuracy: 0.5)
        XCTAssertEqual(tracker.current?.visibleFrets, 2...10)
    }

    func testTappedNutFollowsTheNeckAndOutranksTheDetector() {
        var tracker = NeckTracker()
        tracker.update(with: .success(detection(nutAt: 1, known: false)), at: 0)
        XCTAssertTrue(tracker.setNut(at: ImagePoint(x: 100, y: 225)))
        // The guitar drifts while the detector keeps insisting on fret 1.
        for i in 1...10 {
            tracker.update(with: .success(detection(shiftedBy: Double(i) * 6, nutAt: 1)), at: Double(i) * 0.25)
        }
        XCTAssertEqual(nutX(tracker.current) ?? 0, 160, accuracy: 0.5)
    }

    func testTapAwayFromTheNeckOrAtItsBodyEndIsRejected() {
        var tracker = NeckTracker()
        XCTAssertFalse(tracker.setNut(at: ImagePoint(x: 100, y: 220)), "no neck yet")
        let start = detection(known: false)
        tracker.update(with: .success(start), at: 0)
        XCTAssertFalse(tracker.setNut(at: ImagePoint(x: 100, y: 500)))
        XCTAssertFalse(tracker.setNut(at: point(start, fret: 8)))
        XCTAssertEqual(tracker.current?.fretNumbersKnown, false)
    }

    func testAskingForTheNutIgnoresTheDetectorsNumbersUntilTheTap() {
        var tracker = NeckTracker()
        tracker.update(with: .success(detection(nutAt: 1)), at: 0)
        tracker.isAwaitingNut = true
        XCTAssertEqual(tracker.current?.fretNumbersKnown, false)
        XCTAssertEqual(tracker.update(with: .success(detection(nutAt: 1)), at: 0.25)?.fretNumbersKnown, false)
        // Also after the neck was lost and found again.
        XCTAssertEqual(tracker.update(with: .success(detection(nutAt: 1)), at: 9)?.fretNumbersKnown, false)
        XCTAssertTrue(tracker.setNut(at: ImagePoint(x: 100, y: 225)))
        XCTAssertFalse(tracker.isAwaitingNut)
        XCTAssertEqual(nutX(tracker.current) ?? 0, 100, accuracy: 0.5)
    }

    func testCancellingReturnsToAutomaticNumbers() {
        var tracker = NeckTracker()
        tracker.update(with: .success(detection()), at: 0)
        tracker.isAwaitingNut = true
        tracker.isAwaitingNut = false
        XCTAssertEqual(tracker.update(with: .success(detection()), at: 0.25)?.fretNumbersKnown, true)
    }

    func testNutCanBeMovedWithoutTapping() {
        var tracker = NeckTracker()
        XCTAssertFalse(tracker.moveNut(by: 1))
        tracker.update(with: .success(detection(nutAt: 1)), at: 0)
        XCTAssertTrue(tracker.moveNut(by: -1))
        XCTAssertEqual(nutX(tracker.current) ?? 0, 100, accuracy: 0.5)
    }

    func testTapIsForgottenWhenTheNeckIsLost() {
        // After a long gap the guitar may have moved by a whole fret.
        var tracker = NeckTracker()
        tracker.update(with: .success(detection(known: false)), at: 0)
        XCTAssertTrue(tracker.setNut(at: ImagePoint(x: 100, y: 225)))
        XCTAssertEqual(tracker.update(with: .success(detection(known: false)), at: 9)?.fretNumbersKnown, false)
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

final class AspectFitTests: XCTestCase {
    func testTapMapsBackToThePictureInBothOrientations() throws {
        for (w, h) in [(1080.0, 1920.0), (1920, 1080)] {
            let fit = try XCTUnwrap(AspectFit(imageWidth: w, imageHeight: h, viewWidth: 820, viewHeight: 1180))
            let point = ImagePoint(x: 300, y: 700)
            let back = fit.imagePoint(at: fit.viewPoint(for: point))
            XCTAssertEqual(back.x, point.x, accuracy: 0.001)
            XCTAssertEqual(back.y, point.y, accuracy: 0.001)
            let centre = fit.viewPoint(for: ImagePoint(x: w / 2, y: h / 2))
            XCTAssertEqual(centre.x, 410, accuracy: 0.001)
            XCTAssertEqual(centre.y, 590, accuracy: 0.001)
        }
        XCTAssertNil(AspectFit(imageWidth: 0, imageHeight: 10, viewWidth: 10, viewHeight: 10))
    }
}
