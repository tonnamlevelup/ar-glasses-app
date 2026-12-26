import Foundation
import simd

/// วัดเองว่าเวลาที่กล้องแจ้งมาคลาดจากเวลาที่ถ่ายจริงเท่าไร โดยดูว่าภาพเลื่อนไปตรงกับการหันหัวเมื่อไร
/// ถ้าค่านี้ผิด ห้องจะไหลตามหัวแล้วมึน จึงแบ่งภาพเป็น 9 ช่อง ดูการเลื่อนแยกกัน และเชื่อเฉพาะช่องที่ขยับแบบห้องจริง
/// ช่องที่มีมือ คนเดินผ่าน หรือผนังโล่ง จะไม่เข้ากับการหันหัวแล้วถูกตัดทิ้งเอง
final class Beat: @unchecked Sendable {
    private static let nx = 48, ny = 40, wide = 0.2, tall = 0.25, dx = 0.22, dy = 0.27, far = 12
    /// จังหวะที่ลองทั้งหมด (วินาที)
    private static let step = 0.008, tries = (0...12).map { Double($0) * 0.008 - 0.032 }
    private struct Strip { let t: Double, cols: [[Float]], rows: [[Float]] }
    /// ภาพสองใบ: x y = แต่ละช่องเลื่อนไปเท่าไร (สัดส่วนของความกว้างภาพ, nan = ดูไม่ออก) want = ที่ควรเลื่อนถ้ากล้องช้าไปแต่ละจังหวะ
    private struct Pair { let a: Double, b: Double, x: [Float], y: [Float]; var wantX: [[Float]] = [], wantY: [[Float]] = [] }
    private var strips: [Strip] = [], pairs: [Pair] = [], fresh: [Pair] = [], last = 0.0
    /// lock = ผลที่วัดได้, gate = ข้อมูลดิบที่เธรดของกล้องกำลังใช้ (เธรดหลักสั่งเริ่มใหม่ได้ตลอด ต้องไม่ชนกัน)
    private let lock = NSLock(), gate = NSLock()
    private var _lag = 0.0, _tan: Float = 0, _r: Float = 0, _sure = 0, base = 0.0, loose = 0.02
    /// ภาพเก่ากว่าเวลาที่แจ้งกี่วินาที, tan ครึ่งมุมกล้องที่วัดได้, ช่องที่ใช้ได้กี่ส่วน, จำนวนครั้งที่วัดสำเร็จ
    var now: (lag: Double, tan: Float, fit: Float, sure: Int) { lock.lock(); defer { lock.unlock() }; return (_lag, _tan, _r, _sure) }
    /// เริ่มจากค่าที่เคยวัดไว้
    func start(lag: Double?) {
        gate.lock(); strips = []; pairs = []; fresh = []; last = 0; gate.unlock()
        lock.lock(); _r = 0; _tan = 0; _lag = lag ?? 0; base = _lag; loose = lag == nil ? 0.02 : 0.008; _sure = lag == nil ? 0 : 1; lock.unlock()
    }
    /// วัดจนนิ่งแล้วพัก ตรวจซ้ำ 4 วินาทีทุก 20 วินาที
    func wants(_ t: Double) -> Bool { now.sure < 14 || t.truncatingRemainder(dividingBy: 20) < 4 }

    /// ภาพสว่างมืดหนึ่งภาพ อ่านเว้นช่วงเฉพาะเก้าช่อง จึงแทบไม่กินแรงเครื่อง tan = ครึ่งมุมกล้องแนวนอนจากสเปกของเลนส์
    func feed(_ p: UnsafePointer<UInt8>, width: Int, height: Int, row: Int, time: Double, tan: Float, flipped: Bool, turn: (Double, Double) -> SIMD3<Float>?) {
        gate.lock(); defer { gate.unlock() }
        var cols: [[Float]] = [], rows: [[Float]] = []; let sx = max(1, Int(Double(width) * Beat.wide) / (Beat.nx * 2)), sy = max(1, Int(Double(height) * Beat.tall) / (Beat.ny * 2))
        for n in 0..<9 {
            let cx = 0.5 + Double(n % 3 - 1) * Beat.dx, cy = 0.5 + Double(n / 3 - 1) * Beat.dy
            let x0 = Int(cx * Double(width)) - Beat.nx * sx, y0 = Int(cy * Double(height)) - Beat.ny * sy
            guard x0 >= 0, y0 >= 0, x0 + Beat.nx * 2 * sx <= width, y0 + Beat.ny * 2 * sy <= height else { return }
            var c = [Float](repeating: 0, count: Beat.nx), r = [Float](repeating: 0, count: Beat.ny)
            for j in 0..<Beat.ny * 2 { let line = p + (y0 + j * sy) * row + x0; var sum: Float = 0; for i in 0..<Beat.nx * 2 { let v = Float(line[i * sx]); c[i / 2] += v; sum += v }; r[j / 2] += sum }
            cols.append(Beat.even(c, Float(Beat.ny * 4))); rows.append(Beat.even(r, Float(Beat.nx * 4)))
        }
        let s = Strip(t: time, cols: cols, rows: rows), ratio = Float(height) / Float(width), sign: Float = flipped ? -1 : 1
        if let l = strips.last, time <= l.t { return }; strips.append(s); strips.removeAll { time - $0.t > 0.14 }
        // เทียบกับภาพก่อนหน้าราว 65 ms ห่างพอให้เห็นการเลื่อน แต่ไม่ไกลจนหลุดช่อง
        if let f = strips.last(where: { time - $0.t > 0.058 }) {
            let kx = Float(Double(2 * sx) / Double(width)) * sign, ky = Float(Double(2 * sy) / Double(height)) * ratio * sign
            let x = (0..<9).map { Beat.slide(f.cols[$0], s.cols[$0], Beat.far).map { $0 * kx } ?? .nan }, y = (0..<9).map { Beat.slide(f.rows[$0], s.rows[$0], Beat.far).map { $0 * ky } ?? .nan }
            if x.contains(where: { $0.isFinite }) || y.contains(where: { $0.isFinite }) { fresh.append(Pair(a: f.t, b: s.t, x: x, y: y)) }
        }
        // รอให้เซนเซอร์มีข้อมูลเลยเวลานั้นไปก่อน แล้วคิดเก็บไว้เลย ไม่ต้องย้อนกลับไปถามทีหลัง
        while let f = fresh.first, f.b < time - 0.04 { fresh.removeFirst(); if let q = Beat.expect(f, tan, ratio, sign, turn) { pairs.append(q) } }
        if pairs.count > 260 { pairs.removeFirst(pairs.count - 260) }
        if time - last > 0.8, pairs.count > 24 { last = time; solve(tan) }
    }
    /// จุดกลางของแต่ละช่องควรเลื่อนไปไหน ถ้าหัวหันตามเซนเซอร์และกล้องช้าไปแต่ละจังหวะ (nil = หัวแทบไม่ขยับ ไม่มีประโยชน์)
    private static func expect(_ p: Pair, _ tan: Float, _ ratio: Float, _ sign: Float, _ turn: (Double, Double) -> SIMD3<Float>?) -> Pair? {
        var q = p, most: Float = 0
        for lag in tries {
            guard let w = turn(p.a - lag, p.b - lag) else { return nil }; most = max(most, simd_length(SIMD2(w.x, w.y)))
            var ex = [Float](repeating: 0, count: 9), ey = ex; let edgeX = pow(Float(wide) * tan, 2) / 3, edgeY = pow(Float(tall) * tan * ratio, 2) / 3
            for n in 0..<9 {
                let X = Float(n % 3 - 1) * Float(dx) * 2 * tan * sign, Y = -Float(n / 3 - 1) * Float(dy) * 2 * tan * ratio * sign, d = SIMD3<Float>(X, Y, -1)
                let c = simd_cross(w, d), e = d - c + simd_cross(w, c) * 0.5, z = max(0.2, -e.z)
                ex[n] = (e.x / z - X + w.y * edgeX) / (2 * tan); ey[n] = -(e.y / z - Y - w.x * edgeY) / (2 * tan)
            }
            q.wantX.append(ex); q.wantY.append(ey)
        }
        return most > 0.0035 ? q : nil
    }
    private func solve(_ tan: Float) {
        let count = Beat.tries.count; var total = [Float](repeating: 0, count: count), good = 0, sizes: [Float] = [], bests: [(at: Int, power: Float)] = []
        for n in 0..<18 {
            func got(_ p: Pair) -> Float { n < 9 ? p.x[n] : p.y[n - 9] }
            func want(_ p: Pair, _ j: Int) -> Float { n < 9 ? p.wantX[j][n] : p.wantY[j][n - 9] }
            var cost = [Float](repeating: 0, count: count), bestShare: Float = 0, bestSize: Float = 0, low = Float.greatestFiniteMagnitude, at = 0, moving = 0
            for j in 0..<count {
                // ขนาดของการเลื่อนเทียบกับที่ควรเป็น: ห้องจริงใกล้ 1 มือที่ติดมากับหัวใกล้ 0
                var size: Float = 1
                for _ in 0..<2 { var a: Float = 0, b: Float = 0; for p in pairs { let m = got(p), e = want(p, j); if m.isFinite, abs(m - size * e) < 0.0012 + 0.35 * abs(e) { a += m * e; b += e * e } }; size = b > 1e-7 ? a / b : 0 }
                var c: Float = 0, seen = 0, kept = 0
                for p in pairs { let m = got(p), e = want(p, j); guard m.isFinite else { continue }; let r = (m - size * e) / (0.0004 + 0.05 * abs(e)), q = min(r * r, 9); c += q; if abs(e) > 0.0014 { seen += 1; if q < 9 { kept += 1 } } }
                cost[j] = c; if c < low { low = c; at = j; bestSize = size; bestShare = seen > 0 ? Float(kept) / Float(seen) : 0; moving = seen }
            }
            guard moving >= 16, bestShare > 0.62, bestSize > 0.72, bestSize < 1.32 else { continue }
            good += 1; sizes.append(bestSize); for j in 0..<count { total[j] += cost[j] }; bests.append((at, (cost.max() ?? 0) - low))
        }
        lock.lock(); _r = Float(good) / 18; lock.unlock()
        guard good >= 2, let i = total.indices.min(by: { total[$0] < total[$1] }), i > 0, i < count - 1 else { return }
        let l = total[i - 1], r = total[i + 1], bow = (l - 2 * total[i] + r) / 2; guard bow > 0 else { return }
        let found = Beat.tries[i] + Double(max(-1, min(1, (l - r) / (4 * bow)))) * Beat.step, blur = Beat.step * Double((4 / bow).squareRoot())
        // ช่องส่วนใหญ่ต้องชี้ไปทางเดียวกัน ไม่ใช่ช่องเดียวลากไป
        let near = bests.reduce(Float(0)) { $0 + (abs($1.at - i) <= 1 ? $1.power : 0) }, sum = bests.reduce(Float(0)) { $0 + $1.power }
        guard blur < 0.005, near > sum * 0.55 else { return }
        lock.lock(); defer { lock.unlock() }
        // ยิ่งข้อมูลชัดยิ่งเชื่อที่วัดได้ ไม่ชัดให้เอนไปทางค่าเริ่มต้น แล้วค่อยๆ ขยับ ภาพจะได้ไม่กระตุก
        let own = blur * blur * 2 + 4e-6, prior = loose * loose, aim = (base * own + found * prior) / (own + prior)
        _lag += (aim - _lag) * (_sure < 2 ? 0.7 : 0.3); let k = sizes.sorted()[sizes.count / 2]; _tan = tan / k; _sure += 1
    }
    /// ปรับให้เทียบกันได้แม้แสงเปลี่ยน ว่าง = ผิวเรียบเกินไป ดูไม่ออกว่าเลื่อน n = จำนวนจุดที่บวกในแต่ละช่องย่อย
    private static func even(_ a: [Float], _ n: Float) -> [Float] {
        let m = a.reduce(0, +) / Float(a.count), s = (a.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Float(a.count)).squareRoot(); return s / n < 0.9 ? [] : a.map { ($0 - m) / s }
    }
    /// b เลื่อนจาก a ไปกี่ช่อง (nil = ดูไม่ออก)
    static func slide(_ a: [Float], _ b: [Float], _ far: Int) -> Float? {
        let n = a.count; guard n > 8, b.count == n else { return nil }
        func cost(_ s: Float) -> Float {
            let i = Int(s.rounded(.down)), k = s - Float(i), lo = max(1, i + 1), hi = min(n, n + i); guard hi - lo > n / 2 else { return .greatestFiniteMagnitude }
            var c: Float = 0; for x in lo..<hi { let d = b[x] - (a[x - i] * (1 - k) + a[x - i - 1] * k); c += d * d }; return c / Float(hi - lo)
        }
        var at: Float = 0, best = Float.greatestFiniteMagnitude
        for s in -far...far { let c = cost(Float(s)); if c < best { best = c; at = Float(s) } }
        guard abs(at) < Float(far), best < 0.35 else { return nil }
        var h: Float = 0.5; while h > 0.01 { let l = cost(at - h), r = cost(at + h); if l < best, l <= r { best = l; at -= h } else if r < best { best = r; at += h }; h /= 2 }
        return at
    }
}
