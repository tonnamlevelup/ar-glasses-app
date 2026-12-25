import Foundation
import CoreGraphics

/// โครงข่ายประสาทขนาดเล็กที่อ่านท่ามือจากจุด 21 จุดที่ Vision ให้มา ใช้เวลาไม่ถึงเศษเสี้ยวมิลลิวินาทีต่อภาพ
/// ฝึกจากการเคลื่อนไหวมือจริงของคนใส่แว่น VR 53 คน (ชุดข้อมูล UmeTrack ของ Meta, CC BY-NC 4.0) ไม่ได้เก็บภาพใครไว้ในแอป
final class HandNet {
    struct Out {
        /// บวก = จีบอยู่ ลบ = ไม่จีบ ยิ่งห่างศูนย์ยิ่งมั่นใจ
        var pinch: Float = -6
        /// ระยะปลายนิ้วโป้งถึงปลายนิ้วชี้ในสามมิติ เทียบกับความยาวฝ่ามือ
        var gap: Float = 1
        /// นิ้วชี้ กลาง นาง ก้อย: บวก = เหยียด
        var ext = SIMD4<Float>()
        /// ปลายนิ้วชี้อยู่ไกลกว่าฝ่ามือกี่เท่าของความยาวฝ่ามือ และมือที่เห็นหดลงแค่ไหนเพราะเอียง (ln)
        var lift: Float = 0, scale: Float = 0
    }
    static let shared = HandNet()
    private var mean: [Float] = [], dev: [Float] = [], layers: [(w: [Float], b: [Float], n: Int, m: Int)] = []
    private(set) var ready = false
    private static let pairs = [(4, 8), (4, 7), (4, 6), (4, 5), (3, 8), (3, 7), (2, 8), (8, 5), (8, 0), (4, 0), (12, 0), (16, 0), (20, 0), (4, 12), (8, 12), (4, 17), (12, 9), (16, 13)]

    private init() {
        guard let d = Data(base64Encoded: HandNet.data), d.count > 16 else { return }
        var i = 0, fine = true
        func short() -> Int { guard i + 1 < d.count else { fine = false; return 0 }; let v = Int(Int16(bitPattern: UInt16(d[i]) | UInt16(d[i + 1]) << 8)); i += 2; return v }
        func real() -> Float { guard i + 3 < d.count else { fine = false; return 0 }; var v: UInt32 = 0; for k in 0..<4 { v |= UInt32(d[i + k]) << UInt32(8 * k) }; i += 4; return Float(bitPattern: v) }
        func list(_ n: Int) -> [Float] { let s = real(); var a = [Float](); a.reserveCapacity(n); for _ in 0..<n { a.append(Float(short()) * s) }; return a }
        let count = short(); guard count > 1, count < 8 else { return }
        let sizes = (0..<count).map { _ in short() }
        guard fine, sizes[0] == 42 + HandNet.pairs.count + 1, sizes[count - 1] == 8, sizes.allSatisfy({ $0 > 0 && $0 < 512 }) else { return }
        mean = list(sizes[0]); dev = list(sizes[0])
        for k in 1..<count { let w = list(sizes[k - 1] * sizes[k]), b = list(sizes[k]); layers.append((w, b, sizes[k - 1], sizes[k])) }
        ready = fine && i == d.count && dev.allSatisfy { $0 > 0 }
    }
    /// ย้ายจุดกลางฝ่ามือไปศูนย์ หารด้วยขนาดมือ หมุนให้นิ้วชี้ขึ้น และพลิกให้นิ้วชี้อยู่ซ้ายเสมอ มือซ้ายกับขวาจึงใช้โครงข่ายเดียวกัน
    static func features(_ p: [CGPoint]) -> [Float] {
        let s = Float(HandRaw.size(p)), cx = Float(p[0].x + p[5].x + p[17].x) / 3, cy = Float(p[0].y + p[5].y + p[17].y) / 3
        var x = [Float](repeating: 0, count: 21), y = x
        for i in 0..<21 { x[i] = (Float(p[i].x) - cx) / s; y[i] = (Float(p[i].y) - cy) / s }
        var f = [Float](); f.reserveCapacity(64)
        let ux0 = (x[5] + x[9] + x[13] + x[17]) / 4 - x[0], uy0 = (y[5] + y[9] + y[13] + y[17]) / 4 - y[0], l = max(0.15, (ux0 * ux0 + uy0 * uy0).squareRoot()), ux = ux0 / l, uy = uy0 / l
        var a = [Float](repeating: 0, count: 21), b = a
        for i in 0..<21 { a[i] = y[i] * ux - x[i] * uy; b[i] = -(x[i] * ux + y[i] * uy) }
        let k: Float = a[5] > a[17] ? -1 : 1
        for i in 0..<21 { f.append(a[i] * k) }; f += b
        for (i, j) in pairs { let dx = x[i] - x[j], dy = y[i] - y[j]; f.append((dx * dx + dy * dy).squareRoot()) }
        f.append(l); return f
    }
    func read(_ p: [CGPoint]) -> Out {
        guard p.count == 21 else { return Out() }
        guard ready else { return HandNet.rule(p) }
        var v = HandNet.features(p); for i in v.indices { v[i] = (v[i] - mean[i]) / dev[i] }
        for (k, l) in layers.enumerated() {
            var o = l.b
            v.withUnsafeBufferPointer { x in l.w.withUnsafeBufferPointer { w in o.withUnsafeMutableBufferPointer { y in
                for i in 0..<l.n { let a = x[i], r = i * l.m; if a != 0 { for j in 0..<l.m { y[j] += a * w[r + j] } } }
            } } }
            if k < layers.count - 1 { for j in o.indices where o[j] < 0 { o[j] *= 0.1 } }
            v = o
        }
        guard v.allSatisfy({ $0.isFinite }) else { return HandNet.rule(p) }
        return Out(pinch: v[0], gap: max(0, v[1]), ext: SIMD4(v[2], v[3], v[4], v[5]), lift: v[6], scale: max(-0.7, min(0.35, v[7])))
    }
    /// เกณฑ์ง่ายๆ แบบเดิม ใช้เมื่ออ่านค่าของโครงข่ายไม่ได้
    static func rule(_ p: [CGPoint]) -> Out {
        let s = HandRaw.size(p); func D(_ a: Int, _ b: Int) -> CGFloat { hypot(p[a].x - p[b].x, p[a].y - p[b].y) / s }
        let g = D(4, 8), mx = (p[4].x + p[8].x) / 2 - (p[0].x + p[5].x + p[17].x) / 3, my = (p[4].y + p[8].y) / 2 - (p[0].y + p[5].y + p[17].y) / 3, shape = hypot(mx, my) / s > 0.62 && D(8, 5) > 0.28
        func e(_ t: Int, _ k: CGFloat) -> Float { Float((D(t, 0) - k) * 6) }
        return Out(pinch: shape ? Float((0.27 - g) * 30) : -4, gap: Float(g), ext: SIMD4(e(8, 1.4), e(12, 1.4), e(16, 1.35), e(20, 1.2)), lift: 0.4, scale: 0)
    }
}
