import Foundation
import CoreGraphics

/// น้ำหนักของโครงข่ายหนึ่งตัว อ่านจากข้อความในไฟล์ที่สคริปต์ฝึกเขียนไว้
struct NetWeights {
    private var mean: [Float] = [], dev: [Float] = [], layers: [(w: [Float], b: [Float], n: Int, m: Int)] = []
    init?(_ text: String, from a: Int, to z: Int) {
        guard let d = Data(base64Encoded: text), d.count > 16 else { return nil }
        var i = 0, fine = true
        func short() -> Int { guard i + 1 < d.count else { fine = false; return 0 }; let v = Int(Int16(bitPattern: UInt16(d[i]) | UInt16(d[i + 1]) << 8)); i += 2; return v }
        func real() -> Float { guard i + 3 < d.count else { fine = false; return 0 }; var v: UInt32 = 0; for k in 0..<4 { v |= UInt32(d[i + k]) << UInt32(8 * k) }; i += 4; return Float(bitPattern: v) }
        func list(_ n: Int) -> [Float] { let s = real(); var a = [Float](); a.reserveCapacity(n); for _ in 0..<n { a.append(Float(short()) * s) }; return a }
        let count = short(); guard count > 1, count < 8 else { return nil }
        let sizes = (0..<count).map { _ in short() }
        guard fine, sizes[0] == a, sizes[count - 1] == z, sizes.allSatisfy({ $0 > 0 && $0 < 512 }) else { return nil }
        mean = list(a); dev = list(a)
        for k in 1..<count { let w = list(sizes[k - 1] * sizes[k]), b = list(sizes[k]); layers.append((w, b, sizes[k - 1], sizes[k])) }
        guard fine, i == d.count, dev.allSatisfy({ $0 > 0 }) else { return nil }
    }
    func run(_ x: [Float]) -> [Float]? {
        var v = x; for i in v.indices { v[i] = (v[i] - mean[i]) / dev[i] }
        for (k, l) in layers.enumerated() {
            var o = l.b
            v.withUnsafeBufferPointer { x in l.w.withUnsafeBufferPointer { w in o.withUnsafeMutableBufferPointer { y in
                for i in 0..<l.n { let a = x[i], r = i * l.m; if a != 0 { for j in 0..<l.m { y[j] += a * w[r + j] } } }
            } } }
            if k < layers.count - 1 { for j in o.indices where o[j] < 0 { o[j] *= 0.1 } }
            v = o
        }
        return v.allSatisfy({ $0.isFinite }) ? v : nil
    }
}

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
    private let net = NetWeights(HandNet.data, from: 42 + HandNet.pairs.count + 1, to: 8)
    var ready: Bool { net != nil }
    private static let pairs = [(4, 8), (4, 7), (4, 6), (4, 5), (3, 8), (3, 7), (2, 8), (8, 5), (8, 0), (4, 0), (12, 0), (16, 0), (20, 0), (4, 12), (8, 12), (4, 17), (12, 9), (16, 13)]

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
        guard let v = net?.run(HandNet.features(p)) else { return HandNet.rule(p) }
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

/// ระยะจริงจากกล้องถึงปลายนิ้วชี้กับฝ่ามือ อ่านจากจุดบนภาพอย่างเดียว ไม่ต้องมีเครื่องวัดระยะ
/// แยกจาก HandNet เพราะการแตะต้องการแค่สองค่านี้แต่ต้องแม่นที่สุด ฝึกกับมือจริงและความคลาดของตัวจับมือจริงบนวิดีโอจากแว่น
final class HandReach {
    static let shared = HandReach()
    private let net = NetWeights(HandReach.data, from: 65, to: 4)
    var ready: Bool { net != nil }
    struct Out { var tip: Float, palm: Float, rough: Float }
    /// หมุนกล้องสมมติให้แกนชี้กลางฝ่ามือ รูปมือจะไม่ยืดแบบที่ขอบภาพมุมกว้าง คืนจุดที่หมุนแล้ว (คูณพัน) กับทิศของฝ่ามือ
    static func center(_ p: [CGPoint], mid: CGPoint, fx: CGFloat) -> (at: [CGPoint], dir: SIMD2<Float>) {
        let cx = ((p[0].x + p[5].x + p[17].x) / 3 - mid.x) / fx, cy = ((p[0].y + p[5].y + p[17].y) / 3 - mid.y) / fx, z = 1 / (1 + cx * cx + cy * cy).squareRoot(), x = cx * z, y = cy * z, k = 1 / (1 + z)
        let a1 = 1 - k * x * x, b = k * x * y, a2 = 1 - k * y * y
        let at = p.map { q -> CGPoint in
            let u = (q.x - mid.x) / fx, v = (q.y - mid.y) / fx, w = max(0.15, u * x + v * y + z)
            return CGPoint(x: (u * a1 - v * b - x) / w * 1000, y: (v * a2 - u * b - y) / w * 1000)
        }
        return (at, SIMD2(Float(x), Float(y)))
    }
    /// p = จุดบนจอ mid กับ fx = แกนกับระยะโฟกัสของกล้องในหน่วยเดียวกัน คืนระยะตามแนวสายตา (เมตร) ของมือขนาดคนทั่วไป และค่านี้หยาบแค่ไหน
    func read(_ p: [CGPoint], mid: CGPoint, fx: CGFloat) -> Out? {
        guard p.count == 21, fx > 1 else { return nil }
        let (q, dir) = HandReach.center(p, mid: mid, fx: fx), s = HandRaw.size(q), far = Float(1000 / s) * HandLogic.length
        func fall() -> Out { let o = HandNet.shared.read(q), z = far * exp(o.scale); return Out(tip: z + max(-0.03, min(0.11, o.lift * HandLogic.length)), palm: z, rough: 0) }
        var f = HandNet.features(q); let c = CGPoint(x: (q[0].x + q[5].x + q[17].x) / 3, y: (q[0].y + q[5].y + q[17].y) / 3)
        // ทิศที่นิ้วชี้ขึ้นในภาพ และมืออยู่ตรงไหนของภาพ ช่วยเดาว่ามือเอียงเข้าหรือออก
        let ux = Float(((q[5].x + q[9].x + q[13].x + q[17].x) / 4 - q[0].x) / s), uy = Float(((q[5].y + q[9].y + q[13].y + q[17].y) / 4 - q[0].y) / s), l = max(0.15, (ux * ux + uy * uy).squareRoot())
        func across(_ i: Int) -> Float { (Float((q[i].y - c.y) / s) * ux - Float((q[i].x - c.x) / s) * uy) / l }
        let k: Float = across(5) > across(17) ? -1 : 1
        f += [ux / l * k, uy / l, dir.x * k, dir.y]
        guard let v = net?.run(f) else { return fall() }
        let tip = far * exp(max(-0.9, min(0.9, v[0]))); return Out(tip: tip, palm: far * exp(max(-0.9, min(0.7, v[1]))), rough: tip * exp(max(-5.5, min(0, v[2]))))
    }
}
