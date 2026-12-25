import Foundation

/// A position on the fretboard in musical units.
public struct FretboardPosition: Equatable, Sendable {
    /// 1 = high E ... 6 = low E, fractional between strings.
    public let string: Double
    /// 0 = nut, 1 = first fret wire. A finger pressing fret 2 sits in 1...2.
    public let fret: Double

    public init(string: Double, fret: Double) {
        self.string = string
        self.fret = fret
    }
}

/// The fitted fretboard: six converging string lines crossed by a ladder of
/// frets that follows equal-temperament spacing seen in perspective.
///
/// Works in a local frame: `u` runs along the neck, `v` across it. String `i`
/// (0...5) lies at `v = a0 + a1*u + i*(b0 + b1*u)`. Fret rung `m` crosses the
/// middle of the neck at `u = (p + q*t) / (1 + r*t)`, `t = 2^(-m/12)`.
public struct FretboardGeometry: Equatable, Sendable {
    var origin: ImagePoint
    /// Unit vector along the neck, pointing from the nut toward the bridge.
    var axis: ImagePoint
    var a0, a1, b0, b1: Double
    var p, q, r: Double
    /// Slant of the fret wires: shift in `u` per string gap.
    var slant: Double
    /// Whether line `i = 0` is the high E string.
    var firstLineIsHighE: Bool

    private var normal: ImagePoint { ImagePoint(x: -axis.y, y: axis.x) }

    /// `u` where fret `n` crosses the middle of the neck.
    func ladder(_ n: Double) -> Double {
        let t = pow(2, -n / 12)
        return (p + q * t) / (1 + r * t)
    }

    /// Image location of a fretboard position. This is what overlays draw.
    public func imagePoint(for position: FretboardPosition) -> ImagePoint {
        let i = firstLineIsHighE ? position.string - 1 : 6 - position.string
        let centre = ladder(position.fret)
        let u = centre + slant * (i - 2.5) * (b0 + b1 * centre)
        let v = a0 + a1 * u + i * (b0 + b1 * u)
        return origin + axis * u + normal * v
    }

    /// Fretboard position under an image point, or `nil` when the point falls
    /// outside the range where the model is meaningful.
    public func position(at point: ImagePoint) -> FretboardPosition? {
        let d = point - origin
        let u = d.dot(axis), v = d.dot(normal)
        let gap = b0 + b1 * u
        guard gap > 0.5 else { return nil }
        let i = (v - a0 - a1 * u) / gap
        let shift = slant * (i - 2.5)
        let centre = (u - shift * b0) / (1 + shift * b1)
        let denominator = q - centre * r
        guard abs(denominator) > 1e-9 else { return nil }
        let t = (centre - p) / denominator
        guard t > 0.05, t < 4 else { return nil }
        return FretboardPosition(string: firstLineIsHighE ? i + 1 : 6 - i, fret: -12 * log2(t))
    }

    /// Angle in degrees (0...90) between an image direction and the neck.
    public func angleToNeck(from a: ImagePoint, to b: ImagePoint) -> Double {
        let d = b - a
        guard d.length > 0 else { return 0 }
        return acos(min(1, abs(d.dot(axis)) / d.length)) * 180 / .pi
    }

    /// The same fretboard for an image resized by `k`.
    func scaled(by k: Double) -> FretboardGeometry {
        var g = self
        g.origin = origin * k
        g.a0 *= k
        g.b0 *= k
        g.p *= k
        g.q *= k
        return g
    }

    /// Renumbers rungs so that the current rung `m` becomes fret 0.
    func renumbered(nutAt m: Int) -> FretboardGeometry {
        let k = pow(2, -Double(m) / 12)
        var g = self
        g.q *= k
        g.r *= k
        return g
    }
}

/// Why no trustworthy fretboard was found. The UI turns this into a setup cue.
public enum NeckDetectionFailure: Error, Equatable, Sendable {
    case handNotUsable
    case tooFarAway
    case stringsNotFound
    case fretsNotFound
}

public struct NeckDetection: Equatable, Sendable {
    public let geometry: FretboardGeometry
    /// Evidence for the six string lines, 0...1.
    public let stringConfidence: Double
    /// Evidence for the fret ladder, 0...1.
    public let fretConfidence: Double
    /// Whether the nut or the inlays pin down which fret is which. When false
    /// the grid is still right but may be off by whole frets, so it must not be
    /// used for corrections.
    public let fretNumbersKnown: Bool
    /// Fret range backed by the image.
    public let visibleFrets: ClosedRange<Int>

    public var confidence: Double { min(stringConfidence, fretConfidence) }
}
