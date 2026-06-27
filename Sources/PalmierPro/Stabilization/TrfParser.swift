import Foundation

/// Parsed vid.stab local motions per frame (from `vidstabdetect`'s .trf).
enum TrfParser {
    struct LocalMotion: Sendable { let vx, vy, fx, fy: Int; let contrast, match: Double }
    struct Frame: Sendable { let frameNum: Int; let motions: [LocalMotion] }

    /// Little-endian. Layout: "TRF"+verChar, int32 accuracy/shakiness/stepSize,
    /// double contrastThreshold, then per frame: int32 frameNum, int32 count,
    /// count × { int16 vx,vy,fx,fy,fsize; double contrast,match } (26 bytes each).
    static func parse(_ data: Data) -> [Frame]? {
        guard data.count >= 24,
              data[0] == 0x54, data[1] == 0x52, data[2] == 0x46 else { return nil }  // "TRF"
        let bytes = [UInt8](data)
        var off = 4 + 12 + 8  // skip ver char + 3×int32 + 1×double config

        func i32() -> Int? {
            guard off + 4 <= bytes.count else { return nil }
            let v = Int32(littleEndian: bytes[off..<off+4].withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
            off += 4
            return Int(v)
        }
        func i16() -> Int {
            let v = Int16(littleEndian: bytes[off..<off+2].withUnsafeBytes { $0.loadUnaligned(as: Int16.self) })
            off += 2
            return Int(v)
        }
        func f64() -> Double {
            let v = bytes[off..<off+8].withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
            off += 8
            return v
        }

        var frames: [Frame] = []
        while off + 8 <= bytes.count {
            guard let frameNum = i32(), let count = i32() else { break }
            guard count >= 0, off + count * 26 <= bytes.count else { break }
            var ms: [LocalMotion] = []
            ms.reserveCapacity(count)
            for _ in 0..<count {
                let vx = i16(), vy = i16(), fx = i16(), fy = i16()
                _ = i16()  // fsize
                let contrast = f64(), match = f64()
                ms.append(LocalMotion(vx: vx, vy: vy, fx: fx, fy: fy, contrast: contrast, match: match))
            }
            frames.append(Frame(frameNum: frameNum, motions: ms))
        }
        return frames
    }
}
