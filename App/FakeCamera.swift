#if targetEnvironment(simulator)
import AVFoundation
import CoreVideo
import UIKit
import simd

/// ฉากทดสอบขอให้เก็บภาพเฟรมถัดไปในชื่อนี้ (ใช้ตอนรันบน Mac ดู tools/mac)
enum Shot { nonisolated(unsafe) static var want: String? }

enum HandShapes {
    typealias Shape = [(CGFloat, CGFloat)]
    static let open: Shape = [(0.18, 1), (-0.2, 0.8), (-0.42, 0.55), (-0.55, 0.3), (-0.68, 0.1), (-0.24, 0.06), (-0.38, -0.2), (-0.45, -0.38), (-0.5, -0.52), (0, 0), (-0.03, -0.36), (-0.05, -0.56), (-0.06, -0.72), (0.2, 0.04), (0.2, -0.28), (0.2, -0.46), (0.2, -0.6), (0.38, 0.14), (0.42, -0.08), (0.44, -0.22), (0.46, -0.34)]
    static func with(_ base: Shape, _ c: [(Int, CGFloat, CGFloat)]) -> Shape { var o = base; for x in c { o[x.0] = (x.1, x.2) }; return o }
    static let pinch = with(open, [(2, -0.42, 0.45), (3, -0.56, 0.12), (4, -0.6, -0.12), (6, -0.42, -0.2), (7, -0.58, -0.24), (8, -0.63, -0.16)])
    /// ท่ารอจีบ นิ้วใกล้กันแต่ยังไม่แตะ
    static let ready = with(open, [(2, -0.42, 0.48), (3, -0.56, 0.2), (4, -0.63, -0.02), (6, -0.41, -0.2), (7, -0.55, -0.3), (8, -0.63, -0.33)])
    static let point = with(open, [(3, -0.36, 0.34), (4, -0.2, 0.24), (10, -0.05, -0.16), (11, -0.02, 0.1), (12, 0.0, 0.26), (14, 0.18, -0.1), (15, 0.18, 0.14), (16, 0.18, 0.28), (18, 0.38, 0.02), (19, 0.34, 0.2), (20, 0.32, 0.32)])
    static let fist = with(open, [(2, -0.3, 0.4), (3, -0.2, 0.2), (4, -0.02, 0.16), (6, -0.3, -0.12), (7, -0.2, 0.1), (8, -0.12, 0.24), (10, -0.03, -0.14), (11, 0, 0.12), (12, 0.02, 0.26), (14, 0.2, -0.1), (15, 0.2, 0.14), (16, 0.2, 0.28), (18, 0.4, 0.04), (19, 0.36, 0.22), (20, 0.34, 0.34)])
    static func mix(_ a: Shape, _ b: Shape, _ k: CGFloat) -> Shape { zip(a, b).map { ($0.0 + ($1.0 - $0.0) * k, $0.1 + ($1.1 - $0.1) * k) } }
}

/// กล้องปลอมสำหรับตัวจำลอง: วาดมือสีผิวที่ขยับและจีบได้ แล้วส่งภาพเข้าโมเดลจริง จึงทดสอบได้ครบทั้งสายโดยไม่ต้องมีเครื่องจริง
enum FakeCamera {
    struct Hand { var shape: HandShapes.Shape, at: CGPoint, size: CGFloat, left = false, turn: CGFloat = 0
        /// จุดจริงของมือในภาพ ใช้เป็นเฉลย
        var points: [CGPoint] { shape.map { q in let x = q.0 * (left ? -1 : 1), y = q.1, c = cos(turn), s = sin(turn); return CGPoint(x: at.x + (x * c - y * s) * size, y: at.y + (x * s + y * c) * size) } }
    }
    static let W = 960, H = 720
    // ท่ามือมุมมองจากกล้องที่หัว: กาง จีบ และหงายฝ่ามือ
    static let sideOpen: HandShapes.Shape = [(0.365, 0.931), (-0.123, 0.828), (-0.484, 0.599), (-0.770, 0.451), (-1.010, 0.360), (-0.186, -0.002), (-0.517, -0.206), (-0.748, -0.186), (-0.890, -0.093), (0.000, 0.000), (-0.309, -0.255), (-0.542, -0.229), (-0.705, -0.151), (0.105, 0.075), (-0.128, -0.140), (-0.342, -0.168), (-0.495, -0.104), (0.164, 0.153), (-0.036, -0.022), (-0.193, -0.072), (-0.318, -0.054)]
    static let sidePinch: HandShapes.Shape = [(-0.014, 1.000), (-0.474, 0.792), (-0.650, 0.465), (-0.766, 0.217), (-0.827, 0.060), (-0.162, -0.032), (-0.510, -0.185), (-0.746, -0.088), (-0.843, 0.045), (0.000, 0.000), (-0.343, -0.215), (-0.587, -0.136), (-0.740, -0.023), (0.047, 0.073), (-0.226, -0.146), (-0.461, -0.103), (-0.600, -0.004), (0.062, 0.131), (-0.158, -0.043), (-0.332, -0.048), (-0.463, -0.001)]
    static let palmUp: HandShapes.Shape = [(-0.248, 0.857), (-0.529, 0.528), (-0.672, 0.148), (-0.735, -0.142), (-0.825, -0.343), (-0.216, -0.088), (-0.087, -0.465), (0.009, -0.681), (0.092, -0.856), (0.000, 0.000), (0.159, -0.393), (0.263, -0.624), (0.351, -0.800), (0.169, 0.140), (0.316, -0.209), (0.403, -0.417), (0.473, -0.578), (0.314, 0.317), (0.464, 0.046), (0.550, -0.128), (0.623, -0.286)]
    private struct Rod { var a: SIMD2<Float>, b: SIMD2<Float>, ra: Float, rb: Float
        @inline(__always) func far(_ p: SIMD2<Float>) -> Float { let pa = p - a, ba = b - a, h = max(0, min(1, simd_dot(pa, ba) / (simd_dot(ba, ba) + 1e-6))); return simd_length(pa - ba * h) - (ra + (rb - ra) * h) }
    }
    @inline(__always) private static func blend(_ a: Float, _ b: Float, _ k: Float) -> Float { let h = max(0, min(1, 0.5 + 0.5 * (b - a) / k)); return b + (a - b) * h - k * h * (1 - h) }
    private static let room: [SIMD3<Float>] = {
        var out = [SIMD3<Float>](repeating: SIMD3(0, 0, 0), count: W * H); var seed: UInt32 = 7
        for y in 0..<H { for x in 0..<W {
            seed = seed &* 1664525 &+ 1013904223; let n = Float(seed >> 24) / 255 * 8 - 4, g = 150 + 55 * Float(y) / Float(H)
            var c = SIMD3<Float>(g * 0.95, g * 0.97, g); if y > 520 { c = SIMD3(120, 92, 70) }; if x > 90, x < 300, y > 120, y < 330 { c = SIMD3(70, 95, 125) }
            out[y * W + x] = c + SIMD3(repeating: n)
        } }
        return out
    }()
    /// ภาพสีหนึ่งเฟรม
    static func picture(_ hands: [Hand], over base: [SIMD3<Float>]? = nil) -> [SIMD3<Float>] {
        var img = base ?? room; let skin = SIMD3<Float>(224, 172, 138)
        for h in hands {
            let p = h.points.map { SIMD2<Float>(Float($0.x), Float($0.y)) }, z = Float(h.size)
            let arm = Rod(a: p[0], b: p[0] + (p[0] - p[9]) * 1.6, ra: z * 0.27, rb: z * 0.33)
            let palm = [(0, 5, 0.2), (0, 9, 0.2), (0, 13, 0.2), (0, 17, 0.19), (5, 17, 0.15), (1, 5, 0.17)].map { q in Rod(a: p[q.0], b: p[q.1], ra: z * Float(q.2), rb: z * Float(q.2) * 0.85) }
            let wide: [Float] = [0.13, 0.105, 0.105, 0.1, 0.085]
            let fingers = [4, 3, 2, 1, 0].map { n -> (rods: [Rod], base: SIMD2<Float>, w: Float) in let f = 1 + n * 4, w = wide[n] * z; return ((0..<3).map { k in Rod(a: p[f + k], b: p[f + k + 1], ra: w * (1 - 0.07 * Float(k)), rb: w * (1 - 0.07 * Float(k + 1))) }, p[f], w) }
            let all = p + [arm.b], x0 = max(0, Int((all.map { $0.x }.min() ?? 0) - z * 0.4)), x1 = min(W, Int((all.map { $0.x }.max() ?? 0) + z * 0.4)), y0 = max(0, Int((all.map { $0.y }.min() ?? 0) - z * 0.4)), y1 = min(H, Int((all.map { $0.y }.max() ?? 0) + z * 0.4))
            guard x1 > x0, y1 > y0 else { continue }
            img.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let b = buf
                DispatchQueue.concurrentPerform(iterations: y1 - y0) { r in
                    let y = y0 + r
                    for x in x0..<x1 {
                        let q = SIMD2<Float>(Float(x), Float(y)); var d: Float = 1e9
                        for k in palm { d = blend(d, k.far(q), z * 0.1) }
                        d = blend(arm.far(q), d, z * 0.15); let body = d; var c = b[y * W + x]
                        if d < 1 { let a = max(0, min(1, 0.5 - d)), l = 0.62 + 0.38 * max(0, min(1, -d / (z * 0.12))).squareRoot(); c = c * (1 - a) + skin * l * a }
                        for f in fingers {
                            var e: Float = 1e9; for k in f.rods { e = min(e, k.far(q)) }
                            guard e < 1 else { continue }
                            var a = max(0, min(1, 0.5 - e)); let l = 0.60 + 0.42 * max(0, min(1, -e / f.w)).squareRoot()
                            if body < 0 { a *= max(0, min(1, simd_distance(q, f.base) / (z * 0.22))) }
                            c = c * (1 - a) + skin * l * a
                        }
                        b[y * W + x] = c
                    }
                }
            }
        }
        return img
    }
    /// ห้องเดิมที่มองจากหัวที่หันไปแล้ว q = ท่าหัว f = ระยะโฟกัสเป็นพิกเซล
    static func turned(_ q: simd_quatf, _ f: Float) -> [SIMD3<Float>] {
        let w = W, h = H, src = room; var out = [SIMD3<Float>](repeating: .zero, count: w * h)
        src.withUnsafeBufferPointer { a in out.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let from = a.baseAddress!, to = b.baseAddress!
            DispatchQueue.concurrentPerform(iterations: h) { y in for x in 0..<w { to[y * w + x] = look(from, x, y, q, f) } }
        } }
        return out
    }
    @inline(never) private static func look(_ src: UnsafePointer<SIMD3<Float>>, _ x: Int, _ y: Int, _ q: simd_quatf, _ f: Float) -> SIMD3<Float> {
        let midX = Float(W) / 2, midY = Float(H) / 2, px = Float(x) + 0.5, py = Float(y) + 0.5
        let d = q.act(SIMD3<Float>((px - midX) / f, (midY - py) / f, -1)), z = max(Float(0.05), -d.z)
        let u = max(Float(0), min(Float(W) - 1.01, d.x / z * f + midX - 0.5)), v = max(Float(0), min(Float(H) - 1.01, midY - 0.5 - d.y / z * f)), i = Int(u), j = Int(v)
        let one = j * W + i, two = one + W, a = SIMD3<Float>(repeating: u - Float(i)), c = SIMD3<Float>(repeating: v - Float(j))
        return simd_mix(simd_mix(src[one], src[one + 1], a), simd_mix(src[two], src[two + 1], a), c)
    }
    /// แปลงเป็นรูปแบบเดียวกับกล้องของ ARKit (แผ่นความสว่าง + แผ่นสี)
    static func buffer(_ img: [SIMD3<Float>]) -> CVPixelBuffer? {
        var out: CVPixelBuffer?; CVPixelBufferCreate(kCFAllocatorDefault, W, H, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferMetalCompatibilityKey: true] as [CFString: Any] as CFDictionary, &out)
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(out, []); defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(out, 0)?.assumingMemoryBound(to: UInt8.self), let c = CVPixelBufferGetBaseAddressOfPlane(out, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let yr = CVPixelBufferGetBytesPerRowOfPlane(out, 0), cr = CVPixelBufferGetBytesPerRowOfPlane(out, 1)
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v))) }
        for j in 0..<H { for i in 0..<W { let p = img[j * W + i]; y[j * yr + i] = byte(0.299 * p.x + 0.587 * p.y + 0.114 * p.z) } }
        for j in 0..<H / 2 { for i in 0..<W / 2 {
            let p = img[j * 2 * W + i * 2]; c[j * cr + i * 2] = byte(128 - 0.168736 * p.x - 0.331264 * p.y + 0.5 * p.z); c[j * cr + i * 2 + 1] = byte(128 + 0.5 * p.x - 0.418688 * p.y - 0.081312 * p.z)
        } }
        return out
    }
    static func image(_ img: [SIMD3<Float>]) -> CGImage? {
        var px = [UInt8](repeating: 255, count: W * H * 4)
        for i in 0..<W * H { let p = img[i]; px[i * 4] = UInt8(max(0, min(255, p.x))); px[i * 4 + 1] = UInt8(max(0, min(255, p.y))); px[i * 4 + 2] = UInt8(max(0, min(255, p.z))) }
        return CGDataProvider(data: Data(px) as CFData).flatMap { CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }
    static func frame(_ img: [SIMD3<Float>], time: Double, view: CGSize, pose: Pose) -> HandBrain.Frame? {
        guard let b = buffer(img) else { return nil }
        let k = Float(pose.fx) * Float(W) / Float(view.width)
        return HandBrain.Frame(pixel: b, depth: nil, time: time, lens: Lens(fx: k, fy: k, cx: Float(W) / 2, cy: Float(H) / 2), flipped: false, display: .identity, view: view, pose: pose)
    }

    /// โมเดลจริงกับภาพนิ่ง: ต้องเจอมือ บอกข้างถูก และจุดทั้ง 21 ตรงกับที่วาด
    static func check(_ brain: HandBrain) -> [String] {
        let view = CGSize(width: W, height: H), pose = Pose(fx: 760, mid: CGPoint(x: W / 2, y: H / 2)); var log: [String] = [], time = 50.0
        func run(_ name: String, _ hands: [Hand], want: Int, frames: Int = 10) {
            var got: [HandRaw] = [], ms = 0.0; let img = picture(hands); time += 5
            for _ in 0..<frames { time += 1 / 60; guard let f = frame(img, time: time, view: view, pose: pose) else { continue }; var r = HandBrain.Report(); let t = CACurrentMediaTime(); got = brain.look(f, &r); ms = (CACurrentMediaTime() - t) * 1000 }
            var worst: CGFloat = 0
            for g in got {
                let near = hands.min { hypot($0.at.x - g.points[9].x, $0.at.y - g.points[9].y) < hypot($1.at.x - g.points[9].x, $1.at.y - g.points[9].y) }; guard let h = near else { worst = 9; continue }
                worst = max(worst, zip(h.points, g.points).map { hypot($0.x - $1.x, $0.y - $1.y) }.reduce(0, +) / 21 / h.size)
            }
            let ok = got.count == want && worst < 0.2 && Set(got.compactMap { $0.id }).count == want
            log.append("\(ok ? "ผ่าน" : "ไม่ผ่าน") \(name) เจอ \(got.count)/\(want) จุดคลาด \(Int((worst * 100).rounded()))% ของมือ \(String(format: "%.1f", ms)) ms")
        }
        let O = HandShapes.open, P = HandShapes.pinch, a = CGPoint(x: 480, y: 380)
        run("AI มือกาง", [Hand(shape: O, at: a, size: 190)], want: 1); run("AI มือซ้าย", [Hand(shape: O, at: a, size: 150, left: true, turn: 0.3)], want: 1); run("AI จีบ", [Hand(shape: sidePinch, at: a, size: 180)], want: 1)
        run("AI สองมือ", [Hand(shape: O, at: CGPoint(x: 290, y: 400), size: 150, left: true), Hand(shape: P, at: CGPoint(x: 690, y: 400), size: 150)], want: 2, frames: 24)
        run("AI ไม่มีมือ", [], want: 0); run("AI มือไกลของคนอื่น", [Hand(shape: O, at: a, size: 62)], want: 0, frames: 20)
        return log
    }
}
#endif
