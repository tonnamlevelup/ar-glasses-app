import Foundation
import simd

/// วัดเองว่าเวลาที่กล้องแจ้งมาคลาดจากเวลาที่ถ่ายจริงเท่าไร โดยดูว่าภาพเลื่อนไปตรงกับการหันหัวเมื่อไร
/// วิธีเดียวกับ web/vr.html ซึ่งลองบน iPhone จริงแล้ววัดมุมกล้องได้ 107 องศาตรงกับสเปก
final class Beat: @unchecked Sendable {
    private struct Strip { let t: Double, cols: [Float], rows: [Float] }
    private var strips: [Strip] = [], pairs: [(a: Double, b: Double, x: Float, y: Float)] = [], last = 0.0
    /// lock = ผลที่วัดได้, gate = ข้อมูลดิบที่เธรดของกล้องกำลังใช้ (เธรดหลักสั่งเริ่มใหม่ได้ตลอด ต้องไม่ชนกัน)
    private let lock = NSLock(), gate = NSLock()
    private var _lag = 0.0, _tan: Float = 0, _r: Float = 0, _sure = 0
    /// ภาพเก่ากว่าเวลาที่แจ้งกี่วินาที, tan ครึ่งมุมกล้องที่วัดได้, ความเข้ากัน 0–1, จำนวนครั้งที่วัดสำเร็จ
    var now: (lag: Double, tan: Float, fit: Float, sure: Int) { lock.lock(); defer { lock.unlock() }; return (_lag, _tan, _r, _sure) }
    /// เริ่มจากค่าที่เคยวัดไว้
    func start(lag: Double?) {
        gate.lock(); strips = []; pairs = []; last = 0; gate.unlock()
        lock.lock(); _r = 0; _tan = 0; _lag = lag ?? 0; _sure = lag == nil ? 0 : 1; lock.unlock()
    }
    /// วัดจนนิ่งแล้วพัก ตรวจซ้ำ 3 วินาทีทุก 20 วินาที
    func wants(_ t: Double) -> Bool { let s = now.sure; return s < 8 || t.truncatingRemainder(dividingBy: 20) < 3 }

    /// ภาพสว่างมืดหนึ่งภาพ อ่านเฉพาะครึ่งกลาง และอ่านเว้นช่วง จึงแทบไม่กินแรงเครื่อง
    func feed(_ p: UnsafePointer<UInt8>, width: Int, height: Int, row: Int, time: Double, flipped: Bool, turn: (Double, Double) -> SIMD3<Float>?) {
        let nx = 80, ny = 60, sx = width / 2 / (nx * 2), sy = height / 2 / (ny * 2); guard sx > 0, sy > 0 else { return }
        var cols = [Float](repeating: 0, count: nx), rows = [Float](repeating: 0, count: ny)
        for j in 0..<ny * 2 {
            let line = p + (height / 4 + j * sy) * row + width / 4; var sum: Float = 0
            for i in 0..<nx * 2 { let v = Float(line[i * sx]); cols[i / 2] += v; sum += v }
            rows[j / 2] += sum
        }
        feed(cols, rows, ratio: Float(height) / Float(width), time: time, flipped: flipped, turn: turn)
    }
    func feed(_ cols: [Float], _ rows: [Float], ratio: Float, time: Double, flipped: Bool, turn: (Double, Double) -> SIMD3<Float>?) {
        gate.lock(); defer { gate.unlock() }
        let s = Strip(t: time, cols: Beat.even(cols), rows: Beat.even(rows)); strips.append(s); if strips.count > 4 { strips.removeFirst() }
        guard strips.count == 4, let f = strips.first, time - f.t < 0.25, let x = Beat.slide(f.cols, s.cols, 14), let y = Beat.slide(f.rows, s.rows, 14) else { return }
        // หน่วยเป็นสัดส่วนของความกว้างภาพ (ครึ่งกลางของภาพ = 80 ช่อง)
        let k: Float = flipped ? -0.5 : 0.5; pairs.append((f.t, s.t, x / Float(cols.count) * k, y / Float(rows.count) * k * ratio)); if pairs.count > 150 { pairs.removeFirst() }
        if time - last > 0.9, pairs.count > 50 { last = time; solve(turn) }
    }
    private func solve(_ turn: (Double, Double) -> SIMD3<Float>?) {
        func score(_ lag: Double) -> (r: Float, f: Float, sum: Float) {
            var sg: Float = 0, gg: Float = 0, ss: Float = 0, sum: Float = 0
            for p in pairs { guard let w = turn(p.a - lag, p.b - lag) else { continue }; sg += p.x * w.y + p.y * w.x; gg += w.y * w.y + w.x * w.x; ss += p.x * p.x + p.y * p.y; sum += simd_length(SIMD2(w.x, w.y)) }
            return gg > 0 && ss > 0 ? (sg / (gg * ss).squareRoot(), sg / gg, sum) : (0, 0, 0)
        }
        let step = 0.008, tries = (0...15).map { Double($0) * step - 0.04 }, all = tries.map(score)
        guard let i = all.indices.max(by: { all[$0].r < all[$1].r }) else { return }
        var lag = tries[i], best = all[i]
        if i > 0, i < all.count - 1 { let a = all[i - 1].r, b = all[i + 1].r, k = a - 2 * best.r + b; if k < 0 { lag += Double(max(-1, min(1, (a - b) / (2 * k)))) * step; best = score(lag) } }
        lock.lock(); defer { lock.unlock() }
        _r = best.r; guard best.r > 0.88, best.f > 0, best.sum > 1.3 else { return }
        var t = 0.5 / best.f; for _ in 0..<5 { t = 0.5 / (best.f / (1 + (t * 0.5) * (t * 0.5) / 3 * 0.5)) } // ขอบภาพเลื่อนเร็วกว่ากลางภาพ จึงหักออก
        let k = (_sure < 3 ? 0.6 : 0.12) * (best.r > 0.96 ? 1 : 0.5); _lag += (lag - _lag) * k; _tan = _tan == 0 ? t : _tan + (t - _tan) * Float(k); _sure += 1
    }
    private static func even(_ a: [Float]) -> [Float] {
        let m = a.reduce(0, +) / Float(a.count), s = max(1e-6, (a.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Float(a.count)).squareRoot()); return a.map { ($0 - m) / s }
    }
    /// b เลื่อนจาก a ไปกี่ช่อง (nil = ดูไม่ออก)
    static func slide(_ a: [Float], _ b: [Float], _ far: Int) -> Float? {
        let n = a.count
        func cost(_ s: Float) -> Float {
            let i = Int(s.rounded(.down)), k = s - Float(i), lo = max(1, i + 1), hi = min(n, n + i); guard hi - lo > n / 2 else { return .greatestFiniteMagnitude }
            var c: Float = 0; for x in lo..<hi { let d = b[x] - (a[x - i] * (1 - k) + a[x - i - 1] * k); c += d * d }; return c / Float(hi - lo)
        }
        var at: Float = 0, best = Float.greatestFiniteMagnitude
        for s in -far...far { let c = cost(Float(s)); if c < best { best = c; at = Float(s) } }
        guard abs(at) < Float(far), best < 0.5 else { return nil }
        var h: Float = 0.5; while h > 0.01 { let l = cost(at - h), r = cost(at + h); if l < best, l <= r { best = l; at -= h } else if r < best { best = r; at += h }; h /= 2 }
        return at
    }
}
