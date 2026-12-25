import Foundation

/// Decides which rung of the ladder is the nut.
///
/// Equal-temperament spacing looks the same from any starting fret, so the
/// spacing cannot tell fret 3 from fret 4. Two independent cues can: the ladder
/// ends at the nut, and most necks carry inlays at frets 3, 5, 7 and 9.
extension NeckDetector {
    struct Numbering {
        /// Rung index that is fret 0.
        var nut: Int
        var isCertain: Bool
    }

    private static let inlayFrets: Set<Int> = [3, 5, 7, 9, 15, 17, 19, 21]
    /// Frets whose inlays differ between guitars.
    private static let ambiguousFrets: Set<Int> = [1, 2, 10, 12, 24]

    static func numberFrets(in patch: Patch, comb: Comb, ladder: Ladder) -> Numbering {
        let inlays = inlayContrast(in: patch, comb: comb, ladder: ladder)
        let ending = endEvidence(in: patch, comb: comb, ladder: ladder)

        func score(_ nut: Int) -> Double {
            // A first fret space is about 5 string gaps wide, less at an angle.
            let u = ladder.position(Double(nut))
            let width = (ladder.position(Double(nut + 1)) - u) / (comb.g0 + comb.g1 * u)
            guard width.isFinite, width > 1.9, width < 7.5 else { return -1 }
            return 2 * inlayMatch(inlays, nut: nut) + (ending[nut] ?? -0.3)
        }
        let candidates = Array((ladder.first - 12)...(ladder.first + 3))
        let ranked = candidates.map { ($0, score($0)) }.sorted { $0.1 > $1.1 }
        guard let best = ranked.first, best.1 > 0 else {
            return Numbering(nut: ladder.first, isCertain: false)
        }
        // Without inlays, the end of the ladder must be clean to count.
        let hasInlays = inlayMatch(inlays, nut: best.0) > 0.5
        let isClean = best.0 <= ladder.first && ladder.strayLinesBeyond <= (best.0 < ladder.first ? 1 : 0)
            && [1, 2].allSatisfy {
                (nutLikeLine(in: patch, comb: comb, ladder: ladder, rung: best.0 - $0) ?? 0) < 0.35
            }
        return Numbering(nut: best.0,
                         isCertain: best.1 > 0.45 && best.1 - ranked[1].1 > 0.3 && (hasInlays || isClean))
    }

    /// Evidence from where the ladder ends, per candidate nut rung.
    private static func endEvidence(in patch: Patch, comb: Comb, ladder: Ladder) -> [Int: Double] {
        var evidence: [Int: Double] = [:]
        // A nut is thicker than a fret wire and sits a little off the ladder.
        let beyond = nutLikeLine(in: patch, comb: comb, ladder: ladder, rung: ladder.first - 1)
        if let beyond {
            evidence[ladder.first - 1] = beyond - 0.1
            evidence[ladder.first] = 0.8 - beyond
        } else {
            evidence[ladder.first] = 0
        }
        // Frets beyond the nut do not exist, but headstock hardware can
        // occasionally pass for one.
        for k in 1...3 { evidence[ladder.first + k] = -0.15 - 0.15 * Double(k) }
        return evidence
    }

    /// Strength (0...1) of a thick line or a change of surface near `rung`,
    /// relative to the frets. `nil` when that spot is hidden or out of frame.
    private static func nutLikeLine(in patch: Patch, comb: Comb, ladder: Ladder, rung: Int) -> Double? {
        let u = ladder.position(Double(rung))
        let spacing = ladder.position(Double(rung + 1)) - u
        guard u.isFinite, spacing > 4 else { return nil }
        let lanes = (0..<5).flatMap { [Double($0) + 0.35, Double($0) + 0.65] }

        func means(_ centre: Double, reach: Double) -> Double? {
            var values: [Double] = []
            for lane in lanes {
                let x = centre + ladder.slant * (lane - 2.5) * (comb.g0 + comb.g1 * centre)
                guard let a = patch.sample(x - reach, comb.line(lane, x - reach)),
                      let c = patch.sample(x, comb.line(lane, x)),
                      let b = patch.sample(x + reach, comb.line(lane, x + reach)) else { continue }
                values.append(Double(ridge(a, c, b)))
            }
            guard values.count >= 4 else { return nil }
            let mean = values.reduce(0, +) / Double(values.count)
            let spread = values.reduce(0) { $0 + abs($1 - mean) } / Double(values.count)
            return abs(mean) * min(1, abs(mean) / (spread + 2))
        }
        func strongest(_ centre: Double, within: Double, reaches: [Double]) -> Double? {
            stride(from: centre - within, through: centre + within, by: 1).flatMap { x in
                reaches.compactMap { means(x, reach: $0) }
            }.max()
        }
        let frets = (ladder.first...min(ladder.last, ladder.first + 4)).compactMap {
            strongest(ladder.position(Double($0)), within: 2, reaches: [3])
        }.sorted()
        guard !frets.isEmpty, means(u, reach: 3) != nil,
              let line = strongest(u, within: 0.18 * spacing, reaches: [3, 6, 9]) else { return nil }
        return min(1, line / max(4, 0.8 * frets[frets.count / 2]))
    }

    /// How much the middle of each fret space stands out from the wood at its
    /// ends. Keyed by the rung on the nut side; hidden spaces are left out.
    private static func inlayContrast(in patch: Patch, comb: Comb, ladder: Ladder) -> [Int: Double] {
        var contrast: [Int: Double] = [:]
        for m in ladder.first..<ladder.last {
            let start = ladder.position(Double(m)), length = ladder.position(Double(m + 1)) - start
            guard length > 8 else { continue }
            func brightness(_ fractions: [Double]) -> Double? {
                var values: [Double] = []
                for fraction in fractions {
                    for lane in [2.3, 2.5, 2.7] {
                        let centre = start + fraction * length
                        let u = centre + ladder.slant * (lane - 2.5) * (comb.g0 + comb.g1 * centre)
                        if let v = patch.sample(u, comb.line(lane, u)) { values.append(Double(v)) }
                    }
                }
                guard values.count * 3 >= fractions.count * 3 * 2 else { return nil }
                return values.reduce(0, +) / Double(values.count)
            }
            guard let middle = brightness([0.42, 0.5, 0.58]),
                  let left = brightness([0.18, 0.24]), let right = brightness([0.76, 0.82]) else { continue }
            let a = middle - left, b = middle - right
            contrast[m] = a * b > 0 ? min(abs(a), abs(b)) : 0
        }
        return contrast
    }

    /// Agreement in -1...1 between measured inlays and the standard pattern,
    /// or 0 when the neck shows no usable inlays.
    private static func inlayMatch(_ contrast: [Int: Double], nut: Int) -> Double {
        let strongest = contrast.values.sorted().suffix(3)
        guard contrast.count >= 4, strongest.count == 3, let reference = strongest.first, reference > 8 else { return 0 }
        var with: [Double] = [], without: [Double] = []
        for (m, value) in contrast {
            let fret = m - nut + 1
            if ambiguousFrets.contains(fret) { continue }
            let level = min(1, value / reference)
            if inlayFrets.contains(fret) { with.append(level) } else { without.append(level) }
        }
        guard with.count >= 2, without.count >= 2 else { return 0 }
        // One clear inlay where none belongs rules a numbering out.
        return with.reduce(0, +) / Double(with.count) - (without.max() ?? 0)
    }
}
