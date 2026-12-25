import Foundation
@testable import CoachingEngine

/// Draws a guitar neck in perspective with a hand on it, so tests know the
/// exact location of every string and fret. No camera footage is involved.
struct SyntheticNeck {
    var width = 720
    var height = 1280
    /// Image position of the nut centre.
    var nut = ImagePoint(x: 610, y: 560)
    /// Direction from nut to bridge, degrees, y pointing down.
    var angle = 172.0
    /// Pixels per millimetre at the nut.
    var scale = 1.7
    /// Perspective: how fast the neck shrinks toward the bridge, per mm.
    var recession = 0.0004
    /// Flips the image left-right, as a front camera does.
    var mirrored = false
    var fretboard = 60.0
    var stringTone = 185.0
    var fretTone = 205.0
    var inlays = true
    /// How far the headstock extends past the nut, in millimetres.
    var headstock = 150.0
    var gain = 1.0
    var noise = 5.0
    var drawsGuitar = true
    var drawsHand = true
    /// (string, fret space) pressed by index, middle, ring, little finger.
    var fingers: [(string: Double, fret: Double)] = [(2, 0.6), (4, 1.6), (5, 2.6), (3, 3.5)]
    var seed: UInt64 = 7

    static let scaleLength = 648.0

    /// Plane coordinates in mm (along from nut, across from centre; positive
    /// across is the high E side) to image pixels.
    func project(_ along: Double, _ across: Double) -> ImagePoint {
        let a = angle * .pi / 180
        let axis = ImagePoint(x: cos(a), y: sin(a))
        // The high E side faces down in the picture for a right-handed player.
        let down = axis.x < 0 ? ImagePoint(x: axis.y, y: -axis.x) : ImagePoint(x: -axis.y, y: axis.x)
        let w = 1 + recession * along
        let p = nut + axis * (along * scale / w) + down * (across * scale / w)
        return mirrored ? ImagePoint(x: Double(width) - 1 - p.x, y: p.y) : p
    }

    static func along(fret: Double) -> Double { scaleLength * (1 - pow(2, -fret / 12)) }

    /// Exact image position of a string/fret coordinate.
    func imagePoint(string: Double, fret: Double) -> ImagePoint {
        let along = Self.along(fret: fret)
        let gap = 7.2 + (10.4 - 7.2) * along / Self.scaleLength
        return project(along, (3.5 - string) * gap)
    }

    var tips: [ImagePoint] { fingers.map { imagePoint(string: $0.string, fret: $0.fret) } }

    private var knuckles: [ImagePoint] {
        let middle = Self.along(fret: 2)
        return (0..<4).map { project(middle - 33 + Double($0) * 21, 58 + Double($0) * 3) }
    }

    var hand: HandGuide {
        let k = knuckles, t = tips
        let wrist = project(Self.along(fret: 2) + 8, 150)
        var bones: [(ImagePoint, ImagePoint)] = []
        for i in 0..<4 {
            bones.append((wrist, k[i]))
            bones.append((k[i], t[i]))
        }
        return HandGuide(wrist: wrist, indexKnuckle: k[0], middleKnuckle: k[1], littleKnuckle: k[3],
                         fingertips: t, bones: bones)
    }

    func render() -> GrayImage {
        var canvas = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // Uneven room background with a few soft vertical shapes.
                canvas[y * width + x] = 95 + 25 * sin(Double(x) / 90) + 20 * Double(y) / Double(height)
            }
        }
        func disc(_ c: ImagePoint, _ radius: Double, _ tone: Double) {
            let r = max(radius, 0.5)
            for y in max(0, Int(c.y - r - 1))...max(0, min(height - 1, Int(c.y + r + 1))) where y < height {
                for x in max(0, Int(c.x - r - 1))...max(0, min(width - 1, Int(c.x + r + 1))) where x < width {
                    let d = (ImagePoint(x: Double(x), y: Double(y)) - c).length
                    let cover = max(0, min(1, r + 0.5 - d))
                    let i = y * width + x
                    canvas[i] = canvas[i] * (1 - cover) + tone * cover
                }
            }
        }
        func line(_ a: ImagePoint, _ b: ImagePoint, _ thickness: Double, _ tone: Double) {
            let length = (b - a).length
            let ab = b - a, half = thickness / 2
            let x0 = Int(min(a.x, b.x) - half - 1), x1 = Int(max(a.x, b.x) + half + 1)
            let y0 = Int(min(a.y, b.y) - half - 1), y1 = Int(max(a.y, b.y) + half + 1)
            guard length > 0, x1 >= 0, y1 >= 0, x0 < width, y0 < height else { return }
            for y in max(0, y0)...min(height - 1, y1) {
                for x in max(0, x0)...min(width - 1, x1) {
                    let p = ImagePoint(x: Double(x), y: Double(y)) - a
                    let k = max(0, min(1, p.dot(ab) / (length * length)))
                    let d = (p - ab * k).length
                    // Lines thinner than a pixel blend with what is behind.
                    let cover = max(0, min(1, half + 0.5 - d)) * min(1, thickness)
                    let i = y * width + x
                    canvas[i] = canvas[i] * (1 - cover) + tone * cover
                }
            }
        }

        if drawsGuitar {
            for step in stride(from: -headstock, through: Self.along(fret: 20), by: 0.5) {
                let isHead = step < 0
                let half = isHead ? 36.0 : 21.5 + 7 * step / Self.scaleLength
                line(project(step, -half), project(step, half), 1.6, isHead ? 120 : fretboard)
            }
            if inlays {
                for fret in [3, 5, 7, 9, 15, 17, 19] {
                    disc(imagePoint(string: 3.5, fret: Double(fret) - 0.5), 3 * scale, 215)
                }
            }
            for fret in 1...20 {
                let along = Self.along(fret: Double(fret))
                let half = 21 + 7 * along / Self.scaleLength
                line(project(along, -half), project(along, half), 2.2 * scale / (1 + recession * along), fretTone)
            }
            line(project(-2, -21.5), project(-2, 21.5), 4.5 * scale, 225)
            for string in 1...6 {
                let thickness = (0.35 + 0.17 * Double(string)) * scale
                line(imagePoint(string: Double(string), fret: 0), imagePoint(string: Double(string), fret: 24),
                     thickness, stringTone)
                line(imagePoint(string: Double(string), fret: 0), project(-headstock * 0.8, (3.5 - Double(string)) * 9),
                     thickness, stringTone)
            }
        }
        if drawsHand {
            for (a, b) in hand.bones { line(a, b, 15 * scale, 165) }
            disc((hand.wrist + hand.middleKnuckle) * 0.5, 34 * scale, 160)
        }

        var state = seed
        func random() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 40) / Double(1 << 24) * 2 - 1
        }
        let pixels = canvas.map { value -> UInt8 in
            let jitter = (random() + random()) * noise
            return UInt8(max(0, min(255, value * gain + jitter)))
        }
        return GrayImage(width: width, height: height, pixels: pixels)!
    }
}
