import Foundation

/// Finds the strings and frets of a guitar neck in a single luminance image.
///
/// Pure and deterministic. The steps are:
/// 1. use the hand to locate the neck and estimate its scale;
/// 2. find the direction in which long straight edges line up;
/// 3. resample a patch of fixed physical size aligned with that direction;
/// 4. fit six evenly spaced, possibly converging string lines;
/// 5. fit a fret ladder with equal-temperament spacing between the strings;
/// 6. take the last rung before the ladder stops as the nut.
///
/// It returns a failure rather than a guessed grid when evidence is weak.
public struct NeckDetector: Sendable {
    public struct Configuration: Sendable {
        /// Minimum comb evidence for the six strings.
        public var minStringScore = 0.18
        /// Minimum number of fret rungs actually seen.
        public var minFrets = 4
        /// Minimum image resolution on the hand, in pixels per millimetre.
        public var minPixelsPerMillimetre = 0.7
        public init() {}
    }

    // Patch size in patch pixels; one patch pixel covers `mmPerPixel`.
    static let halfLength = 450
    static let halfWidth = 88
    private static let mmPerPixel = 0.8
    private static let segmentLength = 75

    public let configuration: Configuration

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public func detect(in image: GrayImage, hand: HandGuide) -> Result<NeckDetection, NeckDetectionFailure> {
        let scale = hand.pixelsPerMillimetre
        guard scale.isFinite, scale > 0, hand.fingertips.count >= 2 else { return .failure(.handNotUsable) }
        guard scale >= configuration.minPixelsPerMillimetre else { return .failure(.tooFarAway) }

        // Reduce until the patch samples the image without skipping pixels.
        var image = image, hand = hand, reduction = 1.0
        while hand.pixelsPerMillimetre * Self.mmPerPixel > 1.5 {
            image = image.halved()
            hand = hand.scaled(by: 0.5)
            reduction *= 2
        }

        var candidates: [(patch: Patch, comb: Comb)] = []
        for direction in Self.candidateDirections(in: image, hand: hand) {
            let patch = Patch(image: image, hand: hand, axis: direction,
                              step: hand.pixelsPerMillimetre * Self.mmPerPixel)
            candidates += Self.fitStrings(in: patch).map { (patch, $0) }
        }
        candidates = candidates.filter { $0.comb.score >= configuration.minStringScore }
            .sorted { $0.comb.score > $1.comb.score }
        guard !candidates.isEmpty else { return .failure(.stringsNotFound) }

        // String evidence alone can slip one string sideways onto the edge of
        // the fretboard, and strings can be too faint to see at all. Fret wires
        // end at that edge, so they correct and confirm the string positions.
        var best: (patch: Patch, comb: Comb, ladder: Ladder)?
        var bestScore = 0.0
        for (patch, start) in candidates.prefix(6) {
            let slants = Array(stride(from: -0.6, through: 0.6, by: 0.12))
            guard var ladder = Self.fitFrets(in: patch, comb: start, slants: slants) else { continue }
            var comb = start
            for _ in 0..<3 {
                let ends = Self.alignToFretEnds(comb, ladder: ladder, in: patch)
                let agreement = ends?.agreement ?? 0.5
                let score = (0.2 + comb.score) * ladder.score * agreement
                if ladder.supported >= configuration.minFrets, agreement >= 0.4, score > bestScore {
                    bestScore = score
                    best = (patch, comb, ladder)
                }
                // Try the corrected position as a competing explanation.
                guard let ends, agreement < 0.9,
                      let refit = Self.fitFrets(in: patch, comb: ends.comb, slants: [ladder.slant]) else { break }
                comb = ends.comb
                ladder = refit
            }
        }
        guard let found = best else { return .failure(.fretsNotFound) }
        let patch = found.patch
        var comb = found.comb, ladder = found.ladder
        // Being one string off is the most harmful mistake, so test it
        // explicitly: if the same grid moved over by one string explains the
        // strings better, take that.
        if let better = Self.betterNeighbour(of: comb, in: patch),
           let refit = Self.fitFrets(in: patch, comb: better, slants: [ladder.slant]),
           refit.supported >= configuration.minFrets, refit.score > 0.8 * ladder.score {
            comb = better
            ladder = refit
        }

        let numbering = Self.numberFrets(in: patch, comb: comb, ladder: ladder)

        // The palm sits under the high E edge, so the knuckles tell which
        // outer line is the first string.
        let palm = (hand.wrist + hand.indexKnuckle + hand.littleKnuckle) * (1.0 / 3)
        let palmV = (palm - patch.origin).dot(patch.normal) / patch.step
        let palmU = (palm - patch.origin).dot(patch.axis) / patch.step
        let geometry = FretboardGeometry(
            origin: patch.origin, axis: patch.axis,
            a0: comb.line(0, 0) * patch.step, a1: comb.c1 - 2.5 * comb.g1,
            b0: comb.g0 * patch.step, b1: comb.g1,
            p: ladder.p * patch.step, q: ladder.q * patch.step, r: ladder.r,
            slant: ladder.slant,
            firstLineIsHighE: palmV < comb.line(2.5, palmU)
        ).renumbered(nutAt: numbering.nut).scaled(by: reduction)

        let visibleFrets = max(0, ladder.first - numbering.nut)...max(0, ladder.last - numbering.nut)
        // Numbers only matter for a hand that is fretting this neck, not for a
        // strumming hand or a second guitar.
        let isFretting = hand.fingertips.filter {
            guard let position = geometry.position(at: $0 * reduction) else { return false }
            return position.string > 0 && position.string < 7.5
                && position.fret > -1 && position.fret < Double(visibleFrets.upperBound)
        }.count >= 2

        return .success(NeckDetection(
            geometry: geometry,
            stringConfidence: min(1, comb.score / 0.6),
            fretConfidence: min(1, ladder.meanResponse * min(1, Double(ladder.supported) / 5)),
            fretNumbersKnown: numbering.isCertain && comb.score >= 0.36
                && ladder.meanResponse > 0.75 && isFretting,
            visibleFrets: visibleFrets
        ))
    }
}

// MARK: - Direction

extension NeckDetector {
    /// Directions along which strong edges form long lines close to the
    /// fingertips, best first, each pointing from the nut toward the bridge.
    static func candidateDirections(in image: GrayImage, hand: HandGuide) -> [ImagePoint] {
        let mm = hand.pixelsPerMillimetre
        let centre = hand.fingertipCentre
        let radius = 240 * mm
        let hidden = HiddenRegion(hand: hand)
        let bins = 120
        let maxRho = 70 * mm
        let rhoStep = 1.5
        let rhoBins = Int(2 * maxRho / rhoStep) + 1
        var votes = [Float](repeating: 0, count: bins * rhoBins)
        let table = (0..<bins).map { b -> (Double, Double) in
            let a = Double(b) * .pi / Double(bins)
            return (cos(a), sin(a))
        }

        let x0 = max(1, Int(centre.x - radius)), x1 = min(image.width - 2, Int(centre.x + radius))
        let y0 = max(1, Int(centre.y - radius)), y1 = min(image.height - 2, Int(centre.y + radius))
        guard x0 < x1, y0 < y1 else { return [] }
        let w = image.width
        image.pixels.withUnsafeBufferPointer { px in
            for y in y0...y1 {
                for x in x0...x1 {
                    let i = y * w + x
                    let gx = Double(Int(px[i + 1]) - Int(px[i - 1]))
                    let gy = Double(Int(px[i + w]) - Int(px[i - w]))
                    let magnitude = (gx * gx + gy * gy).squareRoot()
                    guard magnitude > 10 else { continue }
                    let dx = Double(x) - centre.x, dy = Double(y) - centre.y
                    guard dx * dx + dy * dy < radius * radius else { continue }
                    // The normal of an edge is its gradient direction.
                    var angle = atan2(gy, gx)
                    if angle < 0 { angle += .pi }
                    let base = Int((angle / .pi * Double(bins)).rounded())
                    guard abs(dx * cos(angle) + dy * sin(angle)) < maxRho * 1.3 else { continue }
                    if hidden.contains(ImagePoint(x: Double(x), y: Double(y))) { continue }
                    let weight = Float(min(magnitude, 50))
                    for o in -2...2 {
                        let b = (base + o + bins) % bins
                        let rho = dx * table[b].0 + dy * table[b].1
                        let k = Int((rho + maxRho) / rhoStep)
                        if k >= 0, k < rhoBins { votes[b * rhoBins + k] += weight }
                    }
                }
            }
        }

        // Squaring favours few long lines over many short edges.
        let energy = (0..<bins).map { b in
            (0..<rhoBins).reduce(Float(0)) { $0 + votes[b * rhoBins + $1] * votes[b * rhoBins + $1] }
        }
        let knuckles = hand.littleKnuckle - hand.indexKnuckle
        var picked: [Int] = []
        for b in (0..<bins).sorted(by: { energy[$0] > energy[$1] }) {
            if picked.count == 4 { break }
            let direction = ImagePoint(x: -table[b].1, y: table[b].0)
            // A fretting hand never lines up its knuckles across the neck.
            guard knuckles.length > 0, abs(direction.dot(knuckles)) / knuckles.length > 0.35 else { continue }
            let isNew = picked.allSatisfy { p in
                let d = abs(p - b)
                return min(d, bins - d) >= 3
            }
            if isNew { picked.append(b) }
        }
        return picked.map { b in
            let d = ImagePoint(x: -table[b].1, y: table[b].0)
            return d.dot(knuckles) >= 0 ? d : d * -1
        }
    }
}

/// Pixels covered by the hand, which carry no information about the neck.
struct HiddenRegion {
    private let bones: [(ImagePoint, ImagePoint)]
    private let radius: Double
    private let minX, maxX, minY, maxY: Double

    init(hand: HandGuide) {
        bones = hand.bones
        radius = 11 * hand.pixelsPerMillimetre
        let points = hand.bones.flatMap { [$0.0, $0.1] }
        minX = (points.map(\.x).min() ?? 0) - radius
        maxX = (points.map(\.x).max() ?? -1) + radius
        minY = (points.map(\.y).min() ?? 0) - radius
        maxY = (points.map(\.y).max() ?? -1) + radius
    }

    func contains(_ p: ImagePoint) -> Bool {
        guard p.x > minX, p.x < maxX, p.y > minY, p.y < maxY else { return false }
        for (a, b) in bones {
            let ab = b - a, ap = p - a
            let k = max(0, min(1, ap.dot(ab) / max(ab.dot(ab), 1e-9)))
            let d = ap - ab * k
            if d.dot(d) < radius * radius { return true }
        }
        return false
    }
}

// MARK: - Patch

extension NeckDetector {
    /// The image resampled around the fingertips with the neck horizontal.
    struct Patch {
        let origin: ImagePoint
        let axis: ImagePoint
        let normal: ImagePoint
        /// Image pixels per patch pixel.
        let step: Double
        let width = 2 * NeckDetector.halfLength + 1
        let height = 2 * NeckDetector.halfWidth + 1
        var values: [Float]
        /// False outside the image and under the hand.
        var visible: [Bool]

        init(image: GrayImage, hand: HandGuide, axis: ImagePoint, step: Double) {
            origin = hand.fingertipCentre
            self.axis = axis
            normal = ImagePoint(x: -axis.y, y: axis.x)
            self.step = step
            values = [Float](repeating: 0, count: width * height)
            visible = [Bool](repeating: false, count: width * height)
            let hidden = HiddenRegion(hand: hand)
            let w = image.width, h = image.height
            image.pixels.withUnsafeBufferPointer { px in
                for row in 0..<height {
                    let start = origin + normal * (Double(row - NeckDetector.halfWidth) * step)
                    for column in 0..<width {
                        let point = start + axis * (Double(column - NeckDetector.halfLength) * step)
                        guard point.x >= 0, point.y >= 0,
                              point.x < Double(w - 1), point.y < Double(h - 1) else { continue }
                        let x = Int(point.x), y = Int(point.y)
                        let fx = Float(point.x - Double(x)), fy = Float(point.y - Double(y))
                        let i = y * w + x
                        let top = Float(px[i]) * (1 - fx) + Float(px[i + 1]) * fx
                        let bottom = Float(px[i + w]) * (1 - fx) + Float(px[i + w + 1]) * fx
                        let k = row * width + column
                        values[k] = top * (1 - fy) + bottom * fy
                        visible[k] = !hidden.contains(point)
                    }
                }
            }
        }

        /// Interpolated value at centred patch coordinates, `nil` if hidden.
        func sample(_ u: Double, _ v: Double) -> Float? {
            let x = u + Double(NeckDetector.halfLength), y = v + Double(NeckDetector.halfWidth)
            guard x >= 0, y >= 0, x < Double(width - 1), y < Double(height - 1) else { return nil }
            let xi = Int(x), yi = Int(y), k = yi * width + xi
            guard visible[k], visible[k + width + 1] else { return nil }
            let fx = Float(x - Double(xi)), fy = Float(y - Double(yi))
            return (values[k] * (1 - fx) + values[k + 1] * fx) * (1 - fy)
                + (values[k + width] * (1 - fx) + values[k + width + 1] * fx) * fy
        }
    }

    /// Positive for a bright thin line, negative for a dark one, 0 for a step.
    @inline(__always)
    static func ridge(_ before: Float, _ centre: Float, _ after: Float) -> Float {
        let a = centre - before, b = centre - after
        if a > 0, b > 0 { return min(a, b) }
        if a < 0, b < 0 { return max(a, b) }
        return 0
    }
}

// MARK: - Strings

extension NeckDetector {
    /// Six lines at `v = c0 + c1*u + (i - 2.5)*(g0 + g1*u)`, in patch pixels.
    struct Comb {
        var c0, c1, g0, g1: Double
        var score: Double

        func line(_ i: Double, _ u: Double) -> Double {
            c0 + c1 * u + (i - 2.5) * (g0 + g1 * u)
        }
    }

    /// Line evidence across the neck for one stretch along the neck.
    private struct Segment {
        let u: Double
        let profile: [Float]
    }

    /// Distinct string fits, best first.
    static func fitStrings(in patch: Patch) -> [Comb] {
        let segments = stringSegments(in: patch)
        guard segments.count >= 3 else { return [] }

        // Best fit per position and spacing, so alternatives survive.
        var cells: [Int: Comb] = [:]
        for (row, g0) in stride(from: 4.8, through: 16, by: 0.4).enumerated() {
            for g1 in stride(from: -0.016, through: 0.016, by: 0.008) {
                for c1 in stride(from: -0.045, through: 0.045, by: 0.015) {
                    for c0 in stride(from: -50.0, through: 50, by: 1.5) {
                        var comb = Comb(c0: c0, c1: c1, g0: g0, g1: g1, score: 0)
                        comb.score = score(comb, segments)
                        guard comb.score > 0.15 else { continue }
                        let cell = row * 1000 + Int(c0 + 50)
                        if comb.score > (cells[cell]?.score ?? 0) { cells[cell] = comb }
                    }
                }
            }
        }
        var picked: [Comb] = []
        for comb in cells.values.sorted(by: { ($0.score, $0.c0, $0.g0) > ($1.score, $1.c0, $1.g0) }) {
            if picked.count == 4 { break }
            let isNew = picked.allSatisfy {
                abs($0.c0 - comb.c0) > 0.5 * $0.g0 || abs($0.g0 - comb.g0) > 0.15 * $0.g0
            }
            if isNew { picked.append(comb) }
        }
        return picked.map { polish($0, segments) }
    }

    static func betterNeighbour(of comb: Comb, in patch: Patch) -> Comb? {
        let segments = stringSegments(in: patch)
        guard segments.count >= 3 else { return nil }
        var best = polish(comb, segments)
        let own = best.score
        for side in [-1.0, 1.0] {
            var moved = comb
            moved.c0 += side * comb.g0
            moved.c1 += side * comb.g1
            moved.score = score(moved, segments)
            moved = polish(moved, segments)
            if moved.score > best.score { best = moved }
        }
        return best.score > 1.03 * own ? best : nil
    }

    /// Refines a fit by shrinking coordinate steps.
    private static func polish(_ start: Comb, _ segments: [Segment]) -> Comb {
        var best = start
        var steps = [0.5, 0.0075, 0.2, 0.002]
        for _ in 0..<5 {
            var improved = true
            while improved {
                improved = false
                for k in 0..<4 {
                    for sign in [-1.0, 1.0] {
                        var trial = best
                        switch k {
                        case 0: trial.c0 += sign * steps[0]
                        case 1: trial.c1 += sign * steps[1]
                        case 2: trial.g0 += sign * steps[2]
                        default: trial.g1 += sign * steps[3]
                        }
                        trial.score = score(trial, segments)
                        if trial.score > best.score + 1e-6 {
                            best = trial
                            improved = true
                        }
                    }
                }
            }
            steps = steps.map { $0 / 2 }
        }
        return best
    }

    private static func stringSegments(in patch: Patch) -> [Segment] {
        let w = patch.width, h = patch.height, d = 2
        var segments: [Segment] = []
        for start in stride(from: 0, to: w - segmentLength + 1, by: segmentLength) {
            var sums = [Float](repeating: 0, count: h)
            var level: Float = 0, levelCount: Float = 0
            var covered = 0
            for row in d..<(h - d) {
                var sum: Float = 0, count: Float = 0
                for column in start..<(start + segmentLength) {
                    let k = row * w + column
                    guard patch.visible[k], patch.visible[k - d * w], patch.visible[k + d * w] else { continue }
                    let r = ridge(patch.values[k - d * w], patch.values[k], patch.values[k + d * w])
                    sum += r
                    level += abs(r)
                    count += 1
                }
                levelCount += count
                guard count >= Float(segmentLength) / 3 else { continue }
                covered += 1
                sums[row] = abs(sum / count)
            }
            guard covered > h / 3, levelCount > 0 else { continue }
            // Relative to local texture, so lighting does not matter.
            let reference = 2.5 * (level / levelCount) + 2
            segments.append(Segment(
                u: Double(start + segmentLength / 2 - halfLength),
                profile: sums.map { min($0 / reference, 1) }
            ))
        }
        return segments
    }

    /// Evidence on the six lines minus evidence halfway between them.
    private static func score(_ comb: Comb, _ segments: [Segment]) -> Double {
        var total: Float = 0
        for segment in segments {
            let gap = comb.g0 + comb.g1 * segment.u
            guard gap > 3.5 else { return 0 }
            let first = comb.line(0, segment.u) + Double(halfWidth)
            let onLines = segment.profile.withUnsafeBufferPointer { p -> Float in
                var on: Float = 0, off: Float = 0
                for i in 0..<11 {
                    let y = first + Double(i) * gap / 2
                    guard y >= 0, y < Double(p.count - 1) else { continue }
                    let k = Int(y), f = Float(y - Double(k))
                    let value = p[k] * (1 - f) + p[k + 1] * f
                    if i % 2 == 0 { on += value } else { off += value }
                }
                return on / 6 - off / 5
            }
            total += max(0, onLines)
        }
        // The neck rarely spans the whole patch.
        return Double(total) / max(3, 0.6 * Double(segments.count))
    }
}

// MARK: - Frets

extension NeckDetector {
    struct Ladder {
        var p = 0.0, q = 0.0, r = 0.0
        var slant = 0.0
        /// Rung indices of the run backed by the image.
        var first = 0, last = 0
        var supported = 0
        var meanResponse = 0.0
        var score = 0.0
        /// Clear lines in the two fret spaces beyond the first rung. After a
        /// real nut there should be none.
        var strayLinesBeyond = 0

        /// Where rung `m` crosses the middle of the neck, in patch pixels.
        func position(_ m: Double) -> Double {
            let t = pow(2, -m / 12)
            return (p + q * t) / (1 + r * t)
        }
    }

    /// Fret evidence along the neck. `nil` where the hand or the image border
    /// hides the fretboard.
    private struct Profile {
        var inside: [Double?]
        /// Evidence that a line continues past the outer strings, which a fret
        /// wire never does.
        var outside: [Double]
    }

    static func fitFrets(in patch: Patch, comb: Comb, slants: [Double]) -> Ladder? {
        var best: Ladder?
        func consider(_ slant: Double) {
            let profile = fretProfile(in: patch, comb: comb, slant: slant)
            guard var ladder = fitLadder(to: profile, comb: comb) else { return }
            ladder.slant = slant
            if ladder.score > (best?.score ?? 0) { best = ladder }
        }
        for slant in slants { consider(slant) }
        for step in slants.count > 1 ? [0.06, 0.03] : [] {
            guard let slant = best?.slant else { return nil }
            consider(slant - step)
            consider(slant + step)
        }
        return best
    }

    private static func fretProfile(in patch: Patch, comb: Comb, slant: Double) -> Profile {
        let inner = (0..<5).flatMap { k in [0.3, 0.5, 0.7].map { Double(k) + $0 } }
        // The fretboard ends about half a string gap past the outer strings.
        let outer = [[-1.1, -0.95], [5.95, 6.1]]
        func traces(_ lanes: [Double]) -> [[Float?]] {
            lanes.map { lane in
                (0..<patch.width).map { column in
                    let u = Double(column - halfLength)
                    let shifted = u + slant * (lane - 2.5) * (comb.g0 + comb.g1 * u)
                    return patch.sample(shifted, comb.line(lane, shifted))
                }
            }
        }
        let d = 3
        func ridges(_ traces: [[Float?]], _ column: Int) -> [Double] {
            traces.compactMap { trace in
                guard let a = trace[column - d], let c = trace[column], let b = trace[column + d] else { return nil }
                return Double(ridge(a, c, b))
            }
        }
        let innerTraces = traces(inner), outerTraces = outer.map(traces)
        let n = patch.width
        var means = [Double?](repeating: nil, count: n)
        var agreement = [Double](repeating: 0, count: n)
        var outside = [Double](repeating: 0, count: n)
        for column in d..<(n - d) {
            let values = ridges(innerTraces, column)
            guard values.count >= 4 else { continue }
            // A wire crosses every lane with the same sign; glare, inlays and
            // wood grain do not.
            let mean = values.reduce(0, +) / Double(values.count)
            let spread = values.reduce(0) { $0 + abs($1 - mean) } / Double(values.count)
            means[column] = mean
            agreement[column] = min(1, abs(mean) / (spread + 2))
            for side in outerTraces {
                let beyond = ridges(side, column)
                guard beyond.count == side.count else { continue }
                let value = beyond.reduce(0, +) / Double(beyond.count) * (mean < 0 ? -1 : 1)
                outside[column] = max(outside[column], value)
            }
        }
        // Judge each column against the strongest line nearby. The window is
        // wide enough to always contain a real fret.
        var inside = [Double?](repeating: nil, count: n)
        for column in 0..<n {
            guard let mean = means[column] else { continue }
            let reach = Int(6 * max(4, comb.g0 + comb.g1 * Double(column - halfLength)))
            var strongest = 4.0
            for i in max(0, column - reach)...min(n - 1, column + reach) {
                if let m = means[i] { strongest = max(strongest, abs(m) * agreement[i]) }
            }
            inside[column] = min(1, abs(mean) / (0.6 * strongest)) * agreement[column]
            outside[column] = min(1, max(0, outside[column]) / (0.6 * strongest))
        }
        return Profile(inside: inside, outside: outside)
    }

    private static func fitLadder(to profile: Profile, comb: Comb) -> Ladder? {
        let n = profile.inside.count
        var peaks: [(u: Double, value: Double)] = []
        for i in 2..<(n - 2) {
            guard let v = profile.inside[i], v > 0.3 else { continue }
            let isPeak = (-2...2).allSatisfy { o in
                let other = profile.inside[i + o] ?? 0
                return o < 0 ? other < v : other <= v
            }
            if isPeak { peaks.append((Double(i), v)) }
        }
        peaks = Array(peaks.sorted { $0.value > $1.value }.prefix(24)).sorted { $0.u < $1.u }
        guard peaks.count >= 3 else { return nil }

        /// Evidence near `u`: `nil` when hidden.
        func response(_ u: Double, reach: Int = 2) -> Double? {
            let c = Int(u.rounded())
            guard c >= reach, c < n - reach else { return nil }
            var best: Double?
            for i in (c - reach)...(c + reach) {
                if let v = profile.inside[i] { best = max(best ?? -1, v - 0.7 * profile.outside[i]) }
            }
            return best
        }

        let needed = 0.4
        var bestScore = 0.0
        var bestRun: (positions: [Double], range: ClosedRange<Int>)?
        for a in 0..<peaks.count {
            for b in (a + 1)..<max(a + 1, peaks.count) {
                for gapCount in 1...3 {
                    for ratio in stride(from: 0.88, through: 1.0, by: 0.03) {
                        let gapSum = (0..<gapCount).reduce(0.0) { $0 + pow(ratio, Double($1)) }
                        let spacing = (peaks[b].u - peaks[a].u) / gapSum
                        let gap = comb.g0 + comb.g1 * (peaks[a].u - Double(halfLength))
                        // Fret spacing relative to string spacing is bounded
                        // by how guitars are built, with room for perspective.
                        guard spacing > 1.3 * gap, spacing < 8 * gap else { continue }

                        var backward: [Double] = []
                        var u = peaks[a].u, s = spacing / ratio
                        while u - s > 0, backward.count < 24 {
                            u -= s
                            s /= ratio
                            backward.append(u)
                        }
                        var positions = Array(backward.reversed())
                        u = peaks[a].u
                        s = spacing
                        while u < Double(n), positions.count < 48, s > 4 {
                            positions.append(u)
                            u += s
                            s *= ratio
                        }

                        // Best contiguous run of rungs: starts at the nut and
                        // stops where the fretboard ends.
                        var sum = 0.0, start = 0
                        for (m, position) in positions.enumerated() {
                            let gain = response(position, reach: spacing > 24 ? 2 : 1).map { $0 - needed } ?? 0
                            if sum <= 0 {
                                sum = 0
                                start = m
                            }
                            sum += gain
                            if sum > bestScore, gain > 0 {
                                bestScore = sum
                                bestRun = (positions, start...m)
                            }
                        }
                    }
                }
            }
        }
        guard let run = bestRun else { return nil }

        // Snap rungs to their peaks, then fit u = (p + q*t) / (1 + r*t).
        var rungs: [(m: Int, u: Double, value: Double)] = []
        for m in run.range {
            let near = peaks.filter { abs($0.u - run.positions[m]) <= 3 }.max { $0.value < $1.value }
            if let near, near.value >= needed {
                rungs.append((m - run.range.lowerBound, near.u - Double(halfLength), near.value))
            }
        }
        guard rungs.count >= 3 else { return nil }

        // Follow the ladder outward on both sides, across the hand if needed,
        // refitting after every rung so that small errors do not add up.
        typealias Fit = (p: Double, q: Double, r: Double)
        func fitted() -> Fit? { fitProjective(rungs.map { (pow(2, -Double($0.m) / 12), $0.u) }) }
        func place(_ fit: Fit, _ m: Int) -> Double {
            let t = pow(2, -Double(m) / 12)
            return (fit.p + fit.q * t) / (1 + fit.r * t)
        }
        guard var fit = fitted() else { return nil }
        for direction in [-1, 1] {
            guard let end = direction < 0 ? rungs.first?.m : rungs.last?.m else { continue }
            var m = end + direction
            var misses = 0
            while misses < 2, abs(m - end) < 24 {
                let u = place(fit, m), spacing = abs(place(fit, m + 1) - u)
                guard u.isFinite, spacing > 4, abs(u) < Double(halfLength) else { break }
                let reach = max(2, min(5, 0.12 * spacing))
                let near = peaks.filter { abs($0.u - Double(halfLength) - u) <= reach }
                    .max { $0.value < $1.value }
                if let near, let seen = response(near.u, reach: 1), seen >= needed {
                    let rung = (m, near.u - Double(halfLength), near.value)
                    if direction < 0 { rungs.insert(rung, at: 0) } else { rungs.append(rung) }
                    guard let refit = fitted() else { return nil }
                    fit = refit
                    misses = 0
                } else if response(u + Double(halfLength)) != nil {
                    misses += 1
                }
                m += direction
            }
        }
        guard let first = rungs.first?.m, let last = rungs.last?.m else { return nil }

        var ladder = Ladder(p: fit.p, q: fit.q, r: fit.r)
        ladder.first = first
        ladder.last = last
        ladder.supported = rungs.count
        ladder.meanResponse = rungs.map(\.value).reduce(0, +) / Double(rungs.count)
        for m in first...last {
            guard let seen = response(place(fit, m) + Double(halfLength)) else { continue }
            ladder.score += seen - needed
        }

        let start = place(fit, first) + Double(halfLength)
        let spacing = place(fit, first + 1) + Double(halfLength) - start
        ladder.strayLinesBeyond = peaks.filter {
            $0.u < start - 0.4 * spacing && $0.u > start - 2.4 * spacing
                && (response($0.u, reach: 0) ?? 0) > 0.6
        }.count
        return ladder
    }

    /// Moves the outer strings to where the fret wires end. A fretboard is about
    /// 0.45 string gaps wider than the strings on each side. `agreement` tells
    /// how well the incoming fit already matched.
    static func alignToFretEnds(_ comb: Comb, ladder: Ladder, in patch: Patch) -> (comb: Comb, agreement: Double)? {
        let margin = 0.45
        let rungs = (ladder.first...ladder.last).map { ladder.position(Double($0)) }

        /// Outermost string indices reached by the wires at `rungs`.
        func ends(_ rungs: [Double]) -> (low: Double, high: Double)? {
            let step = 0.1, start = -7.0
            let levels: [Double?] = (0..<190).map { k in
                let i = start + Double(k) * step
                var values: [Double] = []
                for u in rungs {
                    let x = u + ladder.slant * (i - 2.5) * (comb.g0 + comb.g1 * u)
                    guard let c = patch.sample(x, comb.line(i, x)),
                          let a = patch.sample(x - 3, comb.line(i, x - 3)),
                          let b = patch.sample(x + 3, comb.line(i, x + 3)) else { continue }
                    values.append(Double(ridge(a, c, b)))
                }
                guard values.count >= 2 else { return nil }
                return values.sorted()[values.count / 2]
            }
            let middle = levels[70...120].compactMap { $0 }.sorted()
            guard middle.count > 15 else { return nil }
            let level = middle[middle.count / 2]
            guard abs(level) > 2 else { return nil }
            // Walk outward until the wires have been gone for a while. Short
            // dips happen where strings cross.
            func walk(_ direction: Int) -> Double? {
                var k = 95, last = 95, gone = 0
                while gone < 8 {
                    k += direction
                    guard k >= 0, k < levels.count, let value = levels[k] else { return nil }
                    if value / level > 0.3 {
                        last = k
                        gone = 0
                    } else {
                        gone += 1
                    }
                }
                return start + Double(last) * step
            }
            guard let low = walk(-1), let high = walk(1), high - low > 2.5 else { return nil }
            return (low, high)
        }

        // Use both halves of the ladder when possible, to follow perspective.
        let half = rungs.count / 2
        let groups = rungs.count >= 8 ? [Array(rungs[..<half]), Array(rungs[half...])] : [rungs]
        var edges: [(u: Double, first: Double, last: Double)] = []
        var error = 0.0
        for group in groups {
            guard let found = ends(group) else { continue }
            let u = group.reduce(0, +) / Double(group.count)
            // Wires that run past the strings are a contradiction. Wires that
            // seem to stop short usually just caught less light.
            for excess in [-margin - found.low, found.high - 5 - margin] {
                error = max(error, excess > 0 ? excess : -0.35 * excess)
            }
            let width = found.high - found.low
            let inset = width * margin / (5 + 2 * margin)
            edges.append((u, comb.line(found.low + inset, u), comb.line(found.high - inset, u)))
        }
        guard let a = edges.first else { return nil }
        var fixed = comb
        let centreA = (a.first + a.last) / 2, gapA = (a.last - a.first) / 5
        if let b = edges.last, edges.count == 2 {
            let centreB = (b.first + b.last) / 2, gapB = (b.last - b.first) / 5
            fixed.c1 = (centreB - centreA) / (b.u - a.u)
            fixed.g1 = (gapB - gapA) / (b.u - a.u)
        }
        fixed.c0 = centreA - fixed.c1 * a.u
        fixed.g0 = gapA - fixed.g1 * a.u
        guard fixed.g0 > 3.5 else { return nil }
        fixed.score = score(fixed, stringSegments(in: patch))
        return (fixed, max(0, 1 - max(0, error - 0.25) / 1.5))
    }

    /// Least squares for `u*(1 + r*t) = p + q*t`, pulling `r` toward 0 so a
    /// short ladder cannot bend wildly.
    static func fitProjective(_ points: [(t: Double, u: Double)]) -> (p: Double, q: Double, r: Double)? {
        // Normal equations for unknowns (p, q, r) with rows (1, t, -t*u).
        var m = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 3)
        for (t, u) in points {
            let row = [1, t, -t * u]
            for i in 0..<3 {
                for j in 0..<3 { m[i][j] += row[i] * row[j] }
                m[i][3] += row[i] * u
            }
        }
        m[2][2] += 400
        for c in 0..<3 {
            guard let pivot = (c..<3).max(by: { abs(m[$0][c]) < abs(m[$1][c]) }),
                  abs(m[pivot][c]) > 1e-12 else { return nil }
            m.swapAt(c, pivot)
            for r in 0..<3 where r != c {
                let k = m[r][c] / m[c][c]
                for j in c..<4 { m[r][j] -= k * m[c][j] }
            }
        }
        let p = m[0][3] / m[0][0], q = m[1][3] / m[1][1], r = m[2][3] / m[2][2]
        // Fret positions must keep increasing toward the bridge (t falls).
        let ts = points.map(\.t)
        guard let low = ts.min(), let high = ts.max(),
              1 + r * low > 0.05, 1 + r * high * 1.3 > 0.05, q - p * r < 0 else { return nil }
        return (p, q, r)
    }
}
