import CoachingEngine
import SwiftUI

/// Draws the detected strings, frets and fingertips over the camera picture,
/// plus where each finger should go once fret numbers are known.
struct FretboardOverlay: View {
    let analysis: FrameAnalysis
    let chord: ChordShape

    var body: some View {
        Canvas { context, size in
            guard analysis.imageSize.width > 0, analysis.imageSize.height > 0 else { return }
            // Same fit as the preview layer (.resizeAspect).
            let scale = min(size.width / analysis.imageSize.width, size.height / analysis.imageSize.height)
            let dx = (size.width - analysis.imageSize.width * scale) / 2
            let dy = (size.height - analysis.imageSize.height * scale) / 2
            func place(_ p: ImagePoint) -> CGPoint {
                CGPoint(x: dx + p.x * scale, y: dy + p.y * scale)
            }

            if let neck = analysis.neck {
                drawNeck(neck, in: &context, place: place)
                if neck.fretNumbersKnown {
                    drawTargets(neck, in: &context, place: place)
                }
            }
            for tip in analysis.fingertips {
                let c = place(tip.point)
                let ring = Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawNeck(_ neck: NeckDetection, in context: inout GraphicsContext, place: (ImagePoint) -> CGPoint) {
        func line(_ a: FretboardPosition, _ b: FretboardPosition) -> Path {
            Path { path in
                path.move(to: place(neck.geometry.imagePoint(for: a)))
                path.addLine(to: place(neck.geometry.imagePoint(for: b)))
            }
        }
        // Dashed until the frets can be numbered, so the state does not rely
        // on colour alone.
        let known = neck.fretNumbersKnown
        let dash: [CGFloat] = known ? [] : [5, 4]
        let first = known ? 0 : neck.visibleFrets.lowerBound
        let last = min(neck.visibleFrets.upperBound, first + 12)
        guard first <= last else { return }

        for string in 1...6 {
            context.stroke(
                line(.init(string: Double(string), fret: Double(first)), .init(string: Double(string), fret: Double(last))),
                with: .color(.yellow.opacity(0.85)),
                style: StrokeStyle(lineWidth: 0.8 + 0.2 * Double(string), dash: dash)
            )
        }
        for fret in first...last {
            let isNut = known && fret == 0
            context.stroke(
                line(.init(string: 0.6, fret: Double(fret)), .init(string: 6.4, fret: Double(fret))),
                with: .color(isNut ? .white : .green.opacity(0.85)),
                style: StrokeStyle(lineWidth: isNut ? 4 : 1.5, dash: dash)
            )
            if known, fret > 0 {
                let label = place(neck.geometry.imagePoint(for: .init(string: 7.3, fret: Double(fret) - 0.5)))
                context.draw(Text("\(fret)").font(.caption2.bold()).foregroundStyle(.white), at: label)
            }
        }
    }

    private func drawTargets(_ neck: NeckDetection, in context: inout GraphicsContext, place: (ImagePoint) -> CGPoint) {
        for target in chord.targets {
            // Just behind the wire, where the note sounds cleanest.
            let position = FretboardPosition(string: Double(target.string), fret: Double(target.fret) - 0.35)
            let c = place(neck.geometry.imagePoint(for: position))
            let dot = Path(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18))
            context.fill(dot, with: .color(.blue.opacity(0.75)))
            context.draw(Text("\(target.finger.rawValue)").font(.caption.bold()).foregroundStyle(.white), at: c)
        }
    }
}
