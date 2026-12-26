import XCTest
@testable import CoachingEngine

final class NeckDetectorTests: XCTestCase {
    private func detect(_ neck: SyntheticNeck, file: StaticString = #filePath, line: UInt = #line) throws -> NeckDetection {
        switch NeckDetector().detect(in: neck.render(), hand: neck.hand) {
        case .success(let detection): return detection
        case .failure(let failure):
            XCTFail("Expected a neck, got \(failure)", file: file, line: line)
            throw failure
        }
    }

    /// Checks every string at frets 1...5, and that fingertips land in the
    /// right cell.
    private func assertMatches(_ detection: NeckDetection, _ neck: SyntheticNeck,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(detection.fretNumbersKnown, "fret numbering unknown", file: file, line: line)
        var worst = 0.0
        for string in 1...6 {
            for fret in 1...5 {
                let truth = neck.imagePoint(string: Double(string), fret: Double(fret))
                let found = detection.geometry.imagePoint(for: .init(string: Double(string), fret: Double(fret)))
                worst = max(worst, (found - truth).length)
            }
        }
        let stringGap = 7.2 * neck.scale
        XCTAssertLessThan(worst, 0.5 * stringGap, "grid is off by \(worst) px", file: file, line: line)
        for (tip, truth) in zip(neck.tips, neck.fingers) {
            guard let position = detection.geometry.position(at: tip) else {
                XCTFail("fingertip not placed", file: file, line: line)
                continue
            }
            XCTAssertEqual(position.string, truth.string, accuracy: 0.45, file: file, line: line)
            XCTAssertEqual(position.fret, truth.fret, accuracy: 0.35, file: file, line: line)
        }
    }

    func testFindsStringsAndFretsUnderAHand() throws {
        let neck = SyntheticNeck()
        assertMatches(try detect(neck), neck)
    }

    func testMirroredFrontCameraKeepsStringAndFretNumbers() throws {
        var neck = SyntheticNeck()
        neck.mirrored = true
        assertMatches(try detect(neck), neck)
    }

    func testTiltedNecks() throws {
        for angle in [150.0, 160, 185, 200] {
            var neck = SyntheticNeck()
            neck.angle = angle
            assertMatches(try detect(neck), neck)
        }
    }

    func testNeckInAnUnusualPlaceInTheFrame() throws {
        // The old mapping assumed one fixed box; the neck may be anywhere.
        for y in [250.0, 850] {
            var neck = SyntheticNeck()
            neck.nut = ImagePoint(x: 560, y: y)
            assertMatches(try detect(neck), neck)
        }
    }

    func testLightFretboardAndDimLight() throws {
        var maple = SyntheticNeck()
        maple.fretboard = 170
        maple.stringTone = 95
        maple.fretTone = 110
        assertMatches(try detect(maple), maple)

        var dim = SyntheticNeck()
        dim.gain = 0.4
        dim.noise = 4
        assertMatches(try detect(dim), dim)
    }

    func testNeckWithoutInlaysUsesTheNut() throws {
        var neck = SyntheticNeck()
        neck.inlays = false
        assertMatches(try detect(neck), neck)
    }

    func testHiddenNutWithoutInlaysDoesNotClaimFretNumbers() {
        // Nut outside the picture and nothing to count from.
        var neck = SyntheticNeck()
        neck.inlays = false
        neck.nut = ImagePoint(x: 800, y: 560)
        neck.fingers = [(2, 4.5), (4, 5.5), (5, 6.5), (3, 7.5)]
        if case .success(let detection) = NeckDetector().detect(in: neck.render(), hand: neck.hand) {
            XCTAssertFalse(detection.fretNumbersKnown)
        }
    }

    func testLastHandStillGuidesOnceTheHandIsGone() throws {
        // The learner lifts the hand; the neck is where the hand was.
        var neck = SyntheticNeck()
        neck.drawsHand = false
        let guide = neck.hand.withoutHand
        assertMatches(try NeckDetector().detect(in: neck.render(), hand: guide).get(), neck)
    }

    func testNoGuitarIsAFailureNotAGuess() {
        // Regression: the previous detector returned an invented grid.
        var neck = SyntheticNeck()
        neck.drawsGuitar = false
        for seed in 1...5 {
            neck.seed = UInt64(seed)
            if case .success = NeckDetector().detect(in: neck.render(), hand: neck.hand) {
                XCTFail("Found a neck in a picture without a guitar")
            }
        }
    }

    func testFarAwayHandAsksToComeCloser() {
        var neck = SyntheticNeck()
        neck.scale = 0.4
        XCTAssertEqual(NeckDetector().detect(in: neck.render(), hand: neck.hand), .failure(.tooFarAway))
    }

    func testGeometryRoundTrips() throws {
        let geometry = try detect(SyntheticNeck()).geometry
        for string in [1.0, 3.5, 6] {
            for fret in [0.0, 2.5, 7] {
                let there = geometry.imagePoint(for: .init(string: string, fret: fret))
                let back = try XCTUnwrap(geometry.position(at: there))
                XCTAssertEqual(back.string, string, accuracy: 0.05)
                XCTAssertEqual(back.fret, fret, accuracy: 0.05)
            }
        }
    }
}
