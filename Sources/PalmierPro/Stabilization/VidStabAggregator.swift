import Foundation

enum VidStabAggregator {
    /// Trimmed mean: sort, drop ~20% each end, average the middle (robust to outliers).
    static func cleanmean(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let cut = s.count / 5
        let lo = cut, hi = max(lo + 1, s.count - cut)
        let slice = s[lo..<min(hi, s.count)]
        return slice.isEmpty ? (s.reduce(0, +) / Double(s.count)) : slice.reduce(0, +) / Double(slice.count)
    }

    /// One frame's local motions → inter-frame (tx, ty, rotation). frameW/H = analysis frame dims.
    /// tx/ty are normalized to [0,1] by dividing by frameW/frameH; rot is in radians.
    static func transform(
        _ motions: [TrfParser.LocalMotion],
        frameW: Double, frameH: Double
    ) -> (tx: Double, ty: Double, rot: Double) {
        guard !motions.isEmpty else { return (0, 0, 0) }
        let n = Double(motions.count)
        let cx = motions.reduce(0.0) { $0 + Double($1.fx) } / n
        let cy = motions.reduce(0.0) { $0 + Double($1.fy) } / n

        var angles: [Double] = []
        angles.reserveCapacity(motions.count)
        for m in motions {
            let a1 = atan2(Double(m.fy) - cy, Double(m.fx) - cx)
            let a2 = atan2(Double(m.fy) - cy + Double(m.vy), Double(m.fx) - cx + Double(m.vx))
            angles.append(a2 - a1)
        }
        // Content-motion convention, matching the (un-negated) translation cleanmean below — so the
        // off-center term and the downstream correction treat rotation and translation consistently.
        // (Negating alpha here, as vid.stab does internally, mixed conventions → rotation anti-stabilized.)
        let alpha = cleanmean(angles)

        let mx = cleanmean(motions.map { Double($0.vx) })
        let my = cleanmean(motions.map { Double($0.vy) })

        // Off-center correction: rotation is estimated about the field centroid; express about frame center.
        let px = cx - frameW / 2, py = cy - frameH / 2
        let tx = mx + (cos(alpha) - 1) * px - sin(alpha) * py
        let ty = my + sin(alpha) * px + (cos(alpha) - 1) * py

        return (tx / max(1, frameW), ty / max(1, frameH), alpha)
    }
}
