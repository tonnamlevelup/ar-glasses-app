import Foundation
import CoreGraphics

/// ปลายนิ้วอยู่ห่างแผ่นเท่าไร (เมตร) และพุ่งเร็วแค่ไหน (เมตร/วิ ติดลบ = กำลังเข้าหา)
/// ระยะที่อ่านจากภาพกล้องตัวเดียวแกว่งได้เป็นเซนติเมตร จึงรวมหลายภาพเข้ากับความเร็ว ค่าที่กระโดดผิดธรรมชาติมีผลน้อย
struct Approach {
    private(set) var x: Float = 0, v: Float = 0, on = false
    /// ค่าที่อ่านแกว่งแค่ไหน วัดเองจากของจริง กล้องชัดจะตามไว กล้องไม่ชัดจะกรองมากขึ้น
    private(set) var noise: Float = 0.006
    private var a: Float = 0, b: Float = 0, c: Float = 0, at = 0.0

    /// rough = ภาพนี้อ่านระยะได้หยาบแค่ไหน (เมตร จากโครงข่ายเอง 0 = ไม่รู้) ภาพที่มือบังนิ้วหรือเห็นไม่ชัดจึงมีน้ำหนักน้อย
    mutating func add(_ z: Float, _ t: Double, rough: Float = 0) {
        guard z.isFinite else { return }
        guard on, t - at < 0.25, t > at else { if t <= at, on { return }; x = z; v = 0; a = noise * noise; b = 0; c = 0.06; at = t; on = true; return }
        let j = Touch.tune.jerk, dt = Float(t - at), q = dt * dt * j * j, noise = max(noise, Touch.tune.floor, rough * Touch.tune.trust)
        at = t; x += v * dt
        let a1 = a + 2 * dt * b + dt * dt * c + q * dt * dt / 4, b1 = b + dt * c + q * dt / 2, c1 = c + q
        let s = a1 + noise * noise, e = z - x, lim = 2.6 * s.squareRoot(), w = abs(e) > lim ? lim / abs(e) : 1, k = a1 / s, l = b1 / s
        x += k * e * w; v += l * e * w; a = a1 - k * a1; b = b1 - k * b1; c = c1 - l * b1
        self.noise += (min(0.012, max(0.003, abs(e) * w * 0.8)) - self.noise) * min(1, dt * 1.5)
    }
    /// แผ่นถูกเลื่อนไป ไม่ใช่นิ้วขยับ
    mutating func nudge(_ d: Float) { if on { x += d } }
    /// ระยะในอีก s วินาทีข้างหน้า
    func ahead(_ s: Float) -> Float { x + v * s }
}

/// นิ้วหนึ่งนิ้วกับหน้าต่างหนึ่งบาน: จ่อ แตะ ลาก ยก เหมือนแตะจอจริง
/// ตัวเลขมาจากการยื่นนิ้วจริง 1,557 ครั้งของคนใส่แว่น 53 คน (UmeTrack) และค่าที่ Meta ใช้กับ Quest
struct Touch {
    enum Event { case down, drag, tap, lift, cancel }
    struct Tune {
        /// เริ่มเห็นวงแหวนเมื่อนิ้วใกล้เท่านี้ และเลิกเมื่อห่างเท่านี้ (เมตร)
        var enter: Float = 0.15, leave: Float = 0.19
        /// เผื่อเวลาที่ภาพมือช้ากว่าความจริง (วินาที) และแตะติดก่อนถึงแผ่นได้นิดหนึ่ง เผื่อระยะที่อ่านจากภาพคลาด (เมตร)
        var lead: Float = 0.022, early: Float = 0.007
        /// ตัวกรองระยะ: มือคนเร่งได้เท่านี้ (เมตร/วิ²) ความหยาบต่ำสุด และเชื่อความไม่แน่ใจที่โครงข่ายบอกแค่ไหน
        var jerk: Float = 4, floor: Float = 0.003, trust: Float = 1
        /// ดึงนิ้วกลับจากจุดที่ลึกสุดเท่านี้ = ยก, พ้นหน้าแผ่นเท่านี้ = ยกแน่นอน, ถอยเท่านี้ก่อนถึงจะแตะซ้ำได้ (เมตร)
        var recoil: Float = 0.014, free: Float = 0.022, again: Float = 0.016
        /// กำลังลากอยู่ต้องดึงออกมากกว่าเดิมเท่านี้เท่าถึงจะหลุด
        var hold: Float = 1.6
        /// ลากไปบนแผ่น นิ้วเข้าออกเองได้ช้าๆ (เมตร/วิ) ยิ่งลากเร็วยิ่งยอมมาก
        var follow: Float = 0.05, sway: Float = 0.30
        /// นิ้วเลื่อนข้างเกินเท่านี้ = ลาก ช่วงแรกยอมมากกว่า เพราะคนจิ้มจริงนิ้วมักไถลไปราวหนึ่งเซนติเมตร (เมตร)
        var slip: Float = 0.022, still: Float = 0.010
        /// นิ้วที่กวาดข้ามหน้าแผ่นเร็วกว่านี้คือกำลังยกมือ ไม่ใช่กำลังแตะ (เมตร/วิ)
        var dash: Float = 0.8
    }
    static var tune = Tune()

    private(set) var gap = Approach(), down = false, dragging = false
    /// จุดที่นิ้วอยู่ และจุดที่แตะลง (พอยต์บนหน้าต่าง)
    private(set) var at = CGPoint.zero, start = CGPoint.zero
    private(set) var downAt = 0.0, upAt = -9.0
    private var last = 0.0, deep: Float = 0, low: Float = 9, front = 0.0, armed = false, side: Float = 0, hovering = false

    /// นิ้วใกล้แผ่นแค่ไหน 0 = ยังไกล 1 = แตะแล้ว
    var near: Float { down ? 1 : hovering ? max(0, min(1, 1 - gap.x / Touch.tune.enter)) : 0 }
    /// เลยแผ่นไปแล้วโดยไม่ได้แตะ (มือโผล่มาข้างหลัง)
    var behind: Bool { !down && !armed && gap.on && gap.x < -0.012 }

    /// เรียกหนึ่งครั้งต่อภาพมือ z = ระยะจากปลายนิ้วถึงแผ่นตามแนวสายตา (เมตร) unit = หนึ่งพอยต์ยาวกี่เมตร ready = นิ้วชี้เหยียดและไม่ได้จีบ
    mutating func feed(_ t: Double, _ p: CGPoint, gap z: Float, unit: Float, rough: Float = 0, ready: Bool = true) -> Event? {
        let k = Touch.tune, dt = last > 0 ? Float(min(0.1, max(0.004, t - last))) : 1 / 60
        if last > 0, t <= last { return nil }
        let move = last > 0 ? Float(hypot(p.x - at.x, p.y - at.y)) * unit / dt : 0
        side += (min(3, move) - side) * min(1, dt * 18); last = t; at = p; gap.add(z, t, rough: rough)
        let g = gap.x, v = gap.v
        hovering = down || g < (hovering ? k.leave : k.enter) && g > -0.10
        if down {
            // แผ่นยุบตามนิ้วช้าๆ ระหว่างลาก จึงไม่หลุดเพราะนิ้ววาดเป็นวงโค้ง ต้องดึงกลับจริงถึงจะนับว่ายก
            deep = min(g, deep + (k.follow + side * k.sway) * dt)
            let h = dragging ? k.hold : 1
            if g > k.free * h || g - deep > k.recoil * h && v > 0.04 {
                let tap = !dragging; down = false; dragging = false; upAt = t; armed = false; front = 0; low = min(g, deep); return tap ? .tap : .lift
            }
            guard !dragging else { return .drag }
            let far = Float(hypot(p.x - start.x, p.y - start.y)) * unit, age = Float(t - downAt)
            if far > max(k.still, k.slip - max(0, age - 0.25) * 0.05) { dragging = true; return .drag }
            return nil
        }
        // ต้องเห็นนิ้วอยู่หน้าแผ่นก่อน หรือดึงกลับมาพอสมควรแล้ว ถึงจะแตะได้ มือที่โผล่มาหลังแผ่นอยู่แล้วไม่นับ
        low = min(low, g)
        if g > 0.010 || g > low + k.again && g > -0.03 { front += Double(dt); if front > 0.028 { armed = true } } else if !armed { front = 0 }
        if g < -0.035 { armed = false; front = 0 }
        guard armed, ready, side < k.dash, t - upAt > 0.05, gap.ahead(k.lead) <= k.early, v < -0.03 || g < -0.008 else { return nil }
        down = true; dragging = false; armed = false; front = 0; downAt = t; start = p; deep = min(0, g); low = deep; return .down
    }
    /// แผ่นถูกเลื่อนไปไกลขึ้น d เมตร
    mutating func nudge(_ d: Float) { gap.nudge(d); low += d }
    /// ภาพนี้ไม่เห็นมือ (ขยับเร็วจนเบลอ หรือนิ้วชี้ตรงออกไปจนกล้องมองไม่ออก) รอสักครู่ก่อน
    mutating func lose(_ t: Double) -> Event? {
        guard last > 0, t - last > (down ? 0.45 : 0.3) else { return nil }
        let was = down; self = Touch(); return was ? .cancel : nil
    }
}
