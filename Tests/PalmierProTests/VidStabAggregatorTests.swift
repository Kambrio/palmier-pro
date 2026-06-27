import Testing
import Foundation
@testable import PalmierPro

struct VidStabAggregatorTests {
    let W = 640.0, H = 360.0

    /// Pure pan: all motions have the same velocity (vx=10, vy=0), scattered field positions.
    /// Expected: tx ≈ 10/W, ty ≈ 0, rot ≈ 0.
    @Test func purePanTranslation() {
        let motions = [
            TrfParser.LocalMotion(vx: 10, vy: 0, fx: 50,  fy: 100, contrast: 0.8, match: 0.9),
            TrfParser.LocalMotion(vx: 10, vy: 0, fx: 200, fy: 80,  contrast: 0.7, match: 0.85),
            TrfParser.LocalMotion(vx: 10, vy: 0, fx: 400, fy: 200, contrast: 0.9, match: 0.95),
            TrfParser.LocalMotion(vx: 10, vy: 0, fx: 100, fy: 300, contrast: 0.75, match: 0.8),
            TrfParser.LocalMotion(vx: 10, vy: 0, fx: 580, fy: 50,  contrast: 0.6, match: 0.7),
        ]
        let (tx, ty, rot) = VidStabAggregator.transform(motions, frameW: W, frameH: H)
        let expectedTx = 10.0 / W
        #expect(abs(tx - expectedTx) < 0.01, "tx=\(tx) expected≈\(expectedTx)")
        #expect(abs(ty) < 0.01, "ty=\(ty) expected≈0")
        #expect(abs(rot) < 0.01, "rot=\(rot) expected≈0")
    }

    /// Pure vertical pan: vx=0, vy=8, field points symmetric about frame center.
    /// With symmetric field points the off-center correction cancels → pure translation.
    @Test func pureVerticalPan() {
        let cx = Int(W / 2), cy = Int(H / 2)
        let motions = [
            TrfParser.LocalMotion(vx: 0, vy: 8, fx: cx - 100, fy: cy - 80, contrast: 0.8, match: 0.9),
            TrfParser.LocalMotion(vx: 0, vy: 8, fx: cx + 100, fy: cy - 80, contrast: 0.7, match: 0.85),
            TrfParser.LocalMotion(vx: 0, vy: 8, fx: cx - 100, fy: cy + 80, contrast: 0.9, match: 0.95),
            TrfParser.LocalMotion(vx: 0, vy: 8, fx: cx + 100, fy: cy + 80, contrast: 0.8, match: 0.9),
        ]
        let (tx, ty, rot) = VidStabAggregator.transform(motions, frameW: W, frameH: H)
        let expectedTy = 8.0 / H
        #expect(abs(tx) < 0.01, "tx=\(tx) expected≈0")
        #expect(abs(ty - expectedTy) < 0.01, "ty=\(ty) expected≈\(expectedTy)")
        #expect(abs(rot) < 0.01, "rot=\(rot) expected≈0")
    }

    /// Empty motions → identity (0, 0, 0).
    @Test func emptyMotionsProducesIdentity() {
        let (tx, ty, rot) = VidStabAggregator.transform([], frameW: W, frameH: H)
        #expect(tx == 0); #expect(ty == 0); #expect(rot == 0)
    }

    /// Single motion at frame center with (vx,vy) = (5,0) → tx≈5/W, ty≈0, rot≈0.
    @Test func singleMotionAtCenter() {
        let cx = W / 2, cy = H / 2
        let m = TrfParser.LocalMotion(vx: 5, vy: 0, fx: Int(cx), fy: Int(cy), contrast: 0.9, match: 0.9)
        let (tx, ty, rot) = VidStabAggregator.transform([m], frameW: W, frameH: H)
        // Off-center correction vanishes when field point == frame center → pure translation.
        #expect(abs(tx - 5.0 / W) < 0.005, "tx=\(tx)")
        #expect(abs(ty) < 0.005, "ty=\(ty)")
        #expect(abs(rot) < 0.01, "rot=\(rot)")
    }

    /// Cleanmean of a uniform distribution [1,2,3,4,5] ≈ 3 (trims 20% each side, averages middle).
    @Test func cleanmean() {
        let v = VidStabAggregator.cleanmean([1, 2, 3, 4, 5])
        #expect(abs(v - 3.0) < 0.5, "cleanmean=\(v)")
    }

    /// Cleanmean with one extreme outlier; result stays near the median.
    @Test func cleanmeanRobustToOutlier() {
        let v = VidStabAggregator.cleanmean([1, 2, 3, 4, 100])
        // Middle 3 are [2,3,4] → mean = 3; with outlier trim the result should be < 20.
        #expect(v < 20, "cleanmean=\(v) should be robust to outlier")
    }

    /// Motions arranged tangentially around frame center → nonzero rotation, near-zero translation.
    @Test func rotationalPattern() {
        // 4 points at cardinal positions around (cx,cy) with velocities tangent to the circle.
        let cx = W / 2, cy = H / 2
        let r = 100.0
        // Right: tangent is up (0, -r) → vx=0, vy=-r (CW rotation in image coords)
        // Left: tangent is down (0, r)
        // Top: tangent is left (-r, 0) — wait, for CW in image (y↓) we need: tangent at (cx+r,cy) is (0,1)*r → vy=+r...
        // Let's use CCW (camera tilts CCW → alpha > 0):
        // CCW tangent at angle θ from center: (-sin θ, cos θ)*speed
        let speed = 5
        let motions = [
            // Right (θ=0): tangent = (0, 1)*speed → vx=0, vy=+speed
            TrfParser.LocalMotion(vx: 0, vy: speed, fx: Int(cx + r), fy: Int(cy), contrast: 0.9, match: 0.9),
            // Top (θ=π/2 in math, fy=cy-r in image): tangent = (-1,0)*speed
            TrfParser.LocalMotion(vx: -speed, vy: 0, fx: Int(cx), fy: Int(cy - r), contrast: 0.9, match: 0.9),
            // Left (θ=π): tangent = (0,-1)*speed
            TrfParser.LocalMotion(vx: 0, vy: -speed, fx: Int(cx - r), fy: Int(cy), contrast: 0.9, match: 0.9),
            // Bottom (θ=-π/2, fy=cy+r): tangent = (+1,0)*speed
            TrfParser.LocalMotion(vx: speed, vy: 0, fx: Int(cx), fy: Int(cy + r), contrast: 0.9, match: 0.9),
        ]
        let (tx, ty, rot) = VidStabAggregator.transform(motions, frameW: W, frameH: H)
        // Should see nonzero rotation; translation should be small relative to frame size.
        #expect(abs(rot) > 0.01, "expected nonzero rotation, got rot=\(rot)")
        #expect(abs(tx) < 0.1, "translation should be small for pure rotation: tx=\(tx)")
        #expect(abs(ty) < 0.1, "translation should be small for pure rotation: ty=\(ty)")
    }
}
