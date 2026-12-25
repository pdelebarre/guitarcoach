import AVFoundation
import CoachingEngine
import Foundation
import Observation

/// Wires camera capture, frame analysis and the coaching engine into a single
/// observable state the UI renders. Coaches only when the strings, the frets
/// and their numbers were found; otherwise it says what to change in the setup.
@MainActor
@Observable
final class PracticeViewModel {
    let camera = CameraManager()
    @ObservationIgnored private let analyzer = FrameAnalyzer()
    @ObservationIgnored private let engine = GeometryEngine()

    var currentChord = StarterChords.cMajor
    private(set) var feedback = Feedback(cues: [])
    private(set) var analysis: FrameAnalysis?
    private(set) var isMonitoring = false
    /// The learner said the fret numbers are wrong and will tap the nut.
    private(set) var isAwaitingNut = false
    private var nutTapMissed = false

    var areFretsNumbered: Bool { analysis?.neck?.fretNumbersKnown == true }

    /// The neck is on screen and a tap on the nut would number its frets.
    var canSetNut: Bool { analysis?.neck?.fretNumbersKnown == false }

    var canUseCamera: Bool {
        camera.state != .permissionDenied
    }

    var primaryMessage: String {
        if case .failed = camera.state { return "The camera could not be started." }
        if let cue = feedback.cues.first { return render(cue) }
        return analysis == nil ? "Place your fingers for \(currentChord.name)." : "That looks right. Play it!"
    }

    var allMessages: [String] {
        feedback.cues.map(render)
    }

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        Task {
            await camera.requestAccess()
            guard camera.state != .permissionDenied, isMonitoring else { return }
            let analyzer = analyzer
            await camera.start { [weak self] sampleBuffer in
                // Runs on the capture queue; only the result reaches the UI.
                guard let analysis = analyzer.analyze(sampleBuffer) else { return }
                Task { @MainActor [weak self] in self?.show(analysis) }
            }
        }
    }

    func stop() {
        isMonitoring = false
        camera.stop()
        analyzer.reset()
        analysis = nil
        isAwaitingNut = false
        nutTapMissed = false
        feedback = Feedback(cues: [])
    }

    func cycleChord() {
        let all = StarterChords.all
        let currentIndex = all.firstIndex(of: currentChord) ?? 0
        currentChord = all[(currentIndex + 1) % all.count]
    }

    /// Handles a tap at `point`, in image pixels. Ignored unless the app is
    /// asking for the nut, so a stray touch cannot renumber the frets.
    func tapFretboard(at point: ImagePoint) {
        guard canSetNut else { return }
        nutWasSet(analyzer.setNut(at: point))
    }

    /// The same without aiming, for assistive technologies.
    func moveNut(by frets: Int) {
        guard analysis?.neck != nil else { return }
        nutWasSet(analyzer.moveNut(by: frets))
    }

    /// Asks for the nut when the fret numbers are wrong, or cancels that.
    func toggleAwaitingNut() {
        isAwaitingNut.toggle()
        nutTapMissed = false
        analyzer.setAwaitingNut(isAwaitingNut)
    }

    private func nutWasSet(_ success: Bool) {
        nutTapMissed = !success
        if success { isAwaitingNut = false }
    }

    private func show(_ analysis: FrameAnalysis) {
        guard isMonitoring else { return }
        self.analysis = analysis
        if !canSetNut { nutTapMissed = false }
        let next: Feedback
        if let problem = analysis.problem {
            next = Feedback(cues: [.lowConfidence(reason: Self.reason(for: problem))])
        } else if let neck = analysis.neck {
            next = engine.assess(observation: HandObservation(fingertips: analysis.fingertips, on: neck),
                                 target: currentChord, reference: .detectedNeck)
        } else {
            return
        }
        if next != feedback { feedback = next }
    }

    private static func reason(for problem: FrameAnalysis.Problem) -> String {
        switch problem {
        case .noHand, .neck(.handNotUsable): return "hand_not_detected"
        case .neck(.tooFarAway): return "too_far_away"
        case .neck(.stringsNotFound): return "strings_not_found"
        case .neck(.fretsNotFound): return "frets_not_found"
        case .fretNumbersUnknown: return "nut_not_visible"
        }
    }

    private func render(_ cue: FeedbackCue) -> String {
        switch cue {
        case .wrongFret(let finger, let expected, let actual):
            return "\(finger.displayName.capitalized) finger is on fret \(actual); move it to fret \(expected)."
        case .wrongString(let finger, let expected, let actual):
            return "\(finger.displayName.capitalized) finger is on string \(actual); move it to string \(expected)."
        case .fingerTooFarFromFret(let finger):
            return "\(finger.displayName.capitalized) finger is too far from the fret; place it just behind the fret."
        case .missingFinger(let finger):
            return "Place your \(finger.displayName) finger on the string."
        case .excessiveHandRotation(let degrees):
            return "Rotate your hand \(abs(degrees) > 0 ? "slightly" : "") so it faces the camera."
        case .lowConfidence(let reason):
            switch reason {
            case "too_far_away":
                return "Move closer so the strings are easier to see."
            case "strings_not_found":
                return "I can see your hand but not the strings. Face the fretboard to the camera and add light."
            case "frets_not_found":
                return "I can see the strings but not the frets. Show more of the neck and avoid glare."
            case "nut_not_visible":
                return nutTapMissed
                    ? "That spot can't be the nut. Tap the bar where the strings meet the headstock."
                    : "I found the neck. Tap the nut, the bar where the strings meet the headstock."
            default:
                return "I can't see your hand clearly. Reposition it in the frame."
            }
        }
    }
}
