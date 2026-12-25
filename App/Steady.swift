import Foundation
import CoreGraphics
import simd

typealias V3 = SIMD3<Float>
extension simd_float4x4 {
    var position: V3 { V3(columns.3.x, columns.3.y, columns.3.z) }
    init(_ p: V3, _ q: simd_quatf) { self = simd_float4x4(q); columns.3 = SIMD4<Float>(p, 1) }
}
extension V3 { var ok: Bool { x.isFinite && y.isFinite && z.isFinite } }
extension simd_float4x4 { var ok: Bool { let c = columns; return position.ok && V3(c.0.x, c.0.y, c.0.z).ok && V3(c.1.x, c.1.y, c.1.z).ok && V3(c.2.x, c.2.y, c.2.z).ok && simd_length(position) < 500 } }
/// หันด้านหน้า (+Z) เข้าหาตาคนดู โดยไม่เอียงข้าง (อยู่ตรงหัวหรือใต้เท้าพอดีก็ไม่พัง)
func facing(_ p: V3, eye: V3, tilt: Float = 0.7) -> simd_quatf {
    let v = eye - p, l = simd_length(v); guard l > 1e-4, l.isFinite else { return simd_quatf(angle: 0, axis: V3(0, 1, 0)) }
    let d = v / l, flat = (d.x * d.x + d.z * d.z).squareRoot()
    let yaw = simd_quatf(angle: flat > 1e-3 ? atan2(d.x, d.z) : 0, axis: V3(0, 1, 0))
    return yaw * simd_quatf(angle: -asin(max(-1, min(1, d.y))) * tilt, axis: V3(1, 0, 0))
}
/// ทิศที่หันหน้าไป (ซ้ายขวา) และแกนขวา/บนของสายตา ใช้ได้แม้ก้มหรือเงยจนสุด
struct Gaze {
    var heading: Float, right: V3, up: V3
    init(_ fwd: V3, last: Float) {
        let flat = (fwd.x * fwd.x + fwd.z * fwd.z).squareRoot()
        heading = flat > 0.12 ? atan2(fwd.x, -fwd.z) : last // มองพื้นตรงๆ ทิศจะแกว่ง ใช้ทิศก่อนก้ม
        let r = V3(cos(heading), 0, sin(heading)), u = simd_cross(r, fwd), l = simd_length(u)
        up = l > 1e-4 ? u / l : V3(0, 1, 0); right = l > 1e-4 ? simd_normalize(simd_cross(fwd, up)) : r
    }
}

/// กรองสั่น: มือนิ่งกรองมาก มือเร็วตามทัน
struct Smooth {
    var v: CGFloat = 0, s: CGFloat = 0, on = false
    mutating func step(_ x: CGFloat, _ dt: CGFloat, _ low: CGFloat, _ beta: CGFloat) {
        guard on else { v = x; s = 0; on = true; return }
        func a(_ c: CGFloat) -> CGFloat { 1 / (1 + 1 / (6.283 * c * dt)) }
        s += ((x - v) / dt - s) * a(2); v += (x - v) * a(low + beta * abs(s))
    }
}

/// ท่าของกล้อง ณ เฟรมที่เห็นมือ ใช้แปลงจุดบนภาพเป็นทิศในห้อง
/// ผลจากการหามือมาช้ากว่าภาพเล็กน้อย ถ้าใช้ท่ากล้องปัจจุบัน จุดชี้จะไหลตามหัวทุกครั้งที่ขยับ
struct Pose {
    static let k: CGFloat = 800 // 1 เรเดียน = 800 หน่วย (ใกล้เคียงพอยต์บนจอ)
    var eye = V3(0, 0, 0), right = V3(1, 0, 0), up = V3(0, 1, 0), fwd = V3(0, 0, -1), fx: CGFloat = 800, mid = CGPoint.zero
    func dir(_ p: CGPoint) -> V3 {
        let x = Float((p.x - mid.x) / fx), y = Float((p.y - mid.y) / fx)
        return simd_normalize(fwd + right * x - up * y)
    }
    /// มุมในห้องจริง หันหัวแล้วค่าไม่เปลี่ยนถ้ามืออยู่ที่เดิม
    func steady(_ p: CGPoint) -> CGPoint {
        let d = dir(p), yaw = CGFloat(atan2(d.x, -d.z)), pitch = CGFloat(asin(max(-1, min(1, d.y))))
        return CGPoint(x: yaw * Pose.k, y: -pitch * Pose.k)
    }
    static func ray(_ s: CGPoint) -> V3 {
        let a = Float(s.x / Pose.k), b = Float(-s.y / Pose.k)
        return V3(sin(a) * cos(b), sin(b), -cos(a) * cos(b))
    }
    static func wrap(_ x: CGFloat, near o: CGFloat) -> CGFloat { let c = 2 * CGFloat.pi * k; return x - ((x - o) / c).rounded() * c }
}

func median(_ a: [CGFloat]) -> CGFloat { let s = a.sorted(); return s.isEmpty ? 0 : s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2 }

/// จับจังหวะนิ้วจิ้ม: ต้องยกนิ้วพ้นก่อนถึงจะกดใหม่ได้ และเลือกปุ่มจากจุดที่เล็งก่อนนิ้วลงถึง
struct Poke {
    struct Sample { let t: Double, p: CGPoint, gap: Float, near: CGFloat }
    private(set) var trail: [Sample] = []
    private var deep: Float = 9, armed = false, low = 0, lowAt = 0.0, high = false, highAt = 0.0, last = -9.0
    /// นิ้วยังจมอยู่หลังกด ใช้กับการกดลบค้าง
    var down: Bool { !armed && last > 0 }

    /// gap = ระยะจากปลายนิ้วถึงแผ่น (เมตร) ติดลบคือทะลุไปแล้ว คืนจุดที่กดเมื่อเกิดการจิ้ม
    mutating func feed(_ t: Double, _ p: CGPoint, gap: Float, near: CGFloat = 0, allow: Bool = true) -> CGPoint? {
        if let l = trail.last, t - l.t > 0.3 { self = Poke() }
        trail.append(Sample(t: t, p: p, gap: gap, near: near)); trail.removeAll { t - $0.t > 1.1 }
        deep = min(deep, gap)
        // นับเป็นเวลา ไม่ใช่จำนวนภาพ จึงได้ผลเท่ากันทั้ง 30 และ 60 ภาพ/วิ
        if gap > min(0.034, deep + 0.028) { if !high { high = true; highAt = t } } else { high = false }
        if !armed, high, t - highAt > 0.06, t - last > 0.2 { armed = true; low = 0 }
        if gap < 0.015 { if low == 0 { lowAt = t }; low += 1 } else { low = 0 }
        guard armed, allow, (low >= 2 && t - lowAt > 0.02) || gap < -0.012 else { return nil }
        if let a = trail.last(where: { t - $0.t > 0.09 }), hypot(p.x - a.p.x, p.y - a.p.y) / CGFloat(t - a.t) > 900 { return nil } // นิ้วกำลังกวาดผ่าน ไม่ใช่จิ้ม
        armed = false; deep = gap; high = false; last = t
        return settle(t - 0.24, t - 0.03) ?? p
    }
    /// จุดที่เล็งไว้ก่อนนิ้วเริ่มหุบ เพราะตอนจีบปลายนิ้วจะเลื่อนไปโดนปุ่มอื่น
    func beforePinch() -> CGPoint? {
        guard !trail.isEmpty else { return nil }
        let i = Poke.onset(trail.map { $0.near }); return settle(trail[i].t - 0.16, trail[i].t)
    }
    /// ภาพสุดท้ายก่อนนิ้วเริ่มหุบ เทียบกับตอนที่นิ้วห่างที่สุดของคนนั้น (บางคนพักมือแบบนิ้วเกือบชิดกันอยู่แล้ว)
    static func onset(_ near: [CGFloat]) -> Int { let calm = near.min() ?? 0; return near.lastIndex { $0 < max(0.3, calm + 0.15) } ?? 0 }
    private func settle(_ a: Double, _ b: Double) -> CGPoint? { Poke.middle(trail.filter { $0.t >= a && $0.t <= b }.map { $0.p }) }
    static func middle(_ w: [CGPoint]) -> CGPoint? { w.isEmpty ? nil : CGPoint(x: median(w.map { $0.x }), y: median(w.map { $0.y })) }
}

/// จำว่าเล็งปุ่มไหนอยู่ก่อนนิ้วเริ่มหุบ ตอนจีบจุดเล็งมักไถลไปโดนปุ่มข้างๆ
struct AimTrail {
    private struct Look { let t: Double, id: String, p: CGPoint, near: CGFloat }
    private var list: [Look] = []
    mutating func clear() { list = [] }
    /// id ว่าง = ไม่ได้เล็งปุ่มไหน
    mutating func add(_ t: Double, _ id: String, _ p: CGPoint, near: CGFloat) { list.append(Look(t: t, id: id, p: p, near: near)); list.removeAll { t - $0.t > 1.1 } }
    /// ปุ่มที่ตั้งใจกด และจุดที่เล็งบนปุ่มนั้น
    func pick(_ now: Double) -> (id: String, p: CGPoint)? {
        guard let end = list.last, now - end.t < 0.5 else { return nil }
        // เริ่มหุบนิ้วเมื่อไร: ภาพสุดท้ายที่นิ้วยังห่างพอๆ กับตอนปกติ (หุบช้าแค่ไหนก็ย้อนไปถึง)
        let open = Poke.onset(list.map { $0.near }), start = list[open].t
        var score: [String: Double] = [:]
        for (i, l) in list.enumerated() where start - l.t < 0.36 {
            let step = i > 0 ? min(0.1, l.t - list[i - 1].t) : 0.016
            score[l.id, default: 0] += step * (i <= open ? 0.6 + 0.4 * max(0, 1 - (start - l.t) / 0.36) : 0.4)
        }
        guard let best = score.filter({ !$0.key.isEmpty }).max(by: { $0.value < $1.value }), best.value > 0.05 else { return nil }
        // ปุ่มที่อยู่ใต้จุดเล็งตอนนี้ได้เปรียบ เว้นแต่ปุ่มก่อนหุบนิ้วถูกเล็งนิ่งนานกว่าชัดเจน
        let steady = list.filter { $0.t <= start && start - $0.t < 0.13 }.allSatisfy { $0.id == list[open].id }
        let here = end.id.isEmpty ? 0 : score[end.id] ?? 0, id = steady && !list[open].id.isEmpty ? list[open].id : best.value > here * 1.7 ? best.key : end.id
        let before = list.enumerated().filter { $0.offset <= open && $0.element.id == id && start - $0.element.t < 0.2 }.map { $0.element.p }, all = list.filter { $0.id == id }.map { $0.p }
        guard let p = Poke.middle(before) ?? Poke.middle(all) else { return nil }
        return (id, p)
    }
}

/// การเลื่อน: ตามมืออย่างนุ่ม แล้วไหลต่อเมื่อปล่อย
struct Glide {
    private(set) var pos: CGFloat = 0, speed: CGFloat = 0
    private var goal: CGFloat = 0, held = false, track: [(t: Double, y: CGFloat)] = []
    var moving: Bool { held || speed != 0 || pos != goal }
    var flinging: Bool { !held && abs(speed) > 60 }

    mutating func sync(_ y: CGFloat) { self = Glide(); pos = y; goal = y }
    mutating func grab() { speed = 0; goal = pos; held = true; track = [] }
    mutating func stop() { speed = 0; goal = pos; held = false; track = [] }
    mutating func drag(_ d: CGFloat, _ t: Double) { goal += d; track.append((t, goal)); track.removeAll { t - $0.t > 0.3 } }
    /// ความเร็วตอนปล่อยคิดจากช่วงก่อนหน้า ไม่นับช่วงท้ายที่นิ้วกำลังคลาย
    mutating func letGo(_ t: Double) {
        guard held else { return }
        held = false; speed = 0
        let w = track.filter { t - $0.t > 0.05 && t - $0.t < 0.22 }; track = []
        guard w.count >= 3 else { return }
        let n = CGFloat(w.count), t0 = w[0].t
        var mt: CGFloat = 0, my: CGFloat = 0, a: CGFloat = 0, b: CGFloat = 0
        for q in w { mt += CGFloat(q.t - t0) / n; my += q.y / n }
        for q in w { let x = CGFloat(q.t - t0) - mt; a += x * (q.y - my); b += x * x }
        guard b > 1e-6 else { return }
        let v = max(-3200, min(3200, a / b)); if abs(v) > 90 { speed = v }
    }
    mutating func step(_ dt: CGFloat, _ lo: CGFloat, _ hi: CGFloat) {
        if !held, speed != 0 { goal += speed * dt; speed *= exp(-dt * 2.6); if abs(speed) < 14 { speed = 0 } }
        let g = min(max(lo, hi), max(lo, goal))
        if g != goal { goal = g; if !held { speed = 0 } }
        pos += (goal - pos) * (1 - exp(-dt * 24))
        if abs(goal - pos) < 0.2 { pos = goal }
    }
}
