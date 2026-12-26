import Foundation
import simd

/// ปรับภาพให้เข้ากับแว่นและตาของคนใส่ ตรรกะล้วนๆ ทดสอบได้โดยไม่ต้องมีเครื่อง
/// เอียงหัว = ปรับค่า · จีบ แตะปุ่มบนแว่น หรือก้มแล้วเงย = ไปขั้นต่อไป
struct Fit {
    /// ทุกค่าที่ปรับได้ในหน้าตั้งค่าแว่น ค่าเริ่มต้นคือ Homido Grab ตามตารางของผู้ผลิต (homido.com/setup)
    /// ลองกับเครื่องจริงผ่าน web/vr.html แล้ว ใช้ได้โดยไม่ต้องปรับ
    struct Look: Codable, Equatable {
        // เลนส์
        var lens = 60.0, eye = 40.0, bend = 1.0, zoom = 1.0, lift = 0.0, high = 0.0
        // กล้อง
        var wide = true, turn = true, span = 1.0, lag = 0.0, sideX = 52.0, sideY = 16.0, light = 1.0
        // ภาพ
        var deep = true, gap = 63.0, room = 0.4, detail = 3.0, crisp = 0.45, tint = 1.0, big = 1.35, stare = 1.5
        // มือ: ระยะหน้าต่างที่แตะได้ (ซม.) ต้องกดลึกแค่ไหน (ซม.) มือจริงมีมิติ และปรับระยะตามแขนเอง
        var reach = 42.0, press = 0.0, solid = true, follow = true
        /// ความโค้งของเลนส์ที่ผู้ผลิตบอกไว้
        static let curve = SIMD2<Float>(0.34, 0.10)
        static let lenses = 52.0...72.0, bends = 0.0...2.0, lifts = -4.0...4.0

        init() {}
        init(lens: Double, bend: Double = 1, lift: Double = 0) { self.lens = lens; self.bend = bend; self.lift = lift }
        /// อ่านค่าที่เคยเก็บไว้ ค่าที่ยังไม่มีหรือเพี้ยนใช้ค่าเริ่มต้น
        init(from d: Decoder) throws {
            self.init(); let c = try d.container(keyedBy: CodingKeys.self)
            wide = (try? c.decode(Bool.self, forKey: .wide)) ?? wide; turn = (try? c.decode(Bool.self, forKey: .turn)) ?? turn; deep = (try? c.decode(Bool.self, forKey: .deep)) ?? deep; solid = (try? c.decode(Bool.self, forKey: .solid)) ?? solid; follow = (try? c.decode(Bool.self, forKey: .follow)) ?? follow
            let keys: [(CodingKeys, WritableKeyPath<Look, Double>)] = [(.lens, \.lens), (.eye, \.eye), (.bend, \.bend), (.zoom, \.zoom), (.lift, \.lift), (.high, \.high), (.span, \.span), (.lag, \.lag), (.sideX, \.sideX), (.sideY, \.sideY), (.light, \.light), (.gap, \.gap), (.room, \.room), (.detail, \.detail), (.crisp, \.crisp), (.tint, \.tint), (.big, \.big), (.stare, \.stare), (.reach, \.reach), (.press, \.press)]
            for (k, path) in keys { if let v = try? c.decode(Double.self, forKey: k), v.isFinite { self[keyPath: path] = Look.knob(path).map { Fit.keep(v, $0.range) } ?? v } }
        }

        /// ปุ่มลบบวกหนึ่งคู่
        struct Knob { let id: String, name: String, path: WritableKeyPath<Look, Double>, range: ClosedRange<Double>, step: Double, show: (Double) -> String }
        static let tabs = ["เลนส์", "กล้อง", "ภาพ", "มือ"]
        static let knobs: [[Knob]] = [[
            Knob(id: "lens", name: "ระยะห่างเลนส์", path: \.lens, range: lenses, step: 0.5, show: Fit.mm),
            Knob(id: "eye", name: "จอถึงเลนส์", path: \.eye, range: 30...60, step: 0.5, show: Fit.mm),
            Knob(id: "bend", name: "ความโค้ง", path: \.bend, range: bends, step: 0.05, show: Fit.times),
            Knob(id: "zoom", name: "ขนาดภาพ", path: \.zoom, range: 0.7...1.8, step: 0.05, show: { abs($0 - 1) < 0.01 ? "เท่าของจริง" : Fit.times($0) }),
            Knob(id: "lift", name: "ตาขวาสูงกว่าซ้าย", path: \.lift, range: lifts, step: 0.2, show: Fit.mm),
            Knob(id: "high", name: "เลื่อนภาพขึ้นลง", path: \.high, range: -12...12, step: 0.5, show: Fit.mm)
        ], [
            Knob(id: "span", name: "มุมกล้อง", path: \.span, range: 0.8...1.25, step: 0.01, show: { abs($0 - 1) < 0.005 ? "ตามกล้อง" : Fit.times($0) }),
            Knob(id: "lag", name: "ชดเชยความหน่วง", path: \.lag, range: -40...80, step: 2, show: { abs($0) < 0.5 ? "อัตโนมัติ" : ($0 > 0 ? "+" : "") + "\(Int($0.rounded())) ms" }),
            Knob(id: "sideX", name: "กล้องเยื้องข้าง", path: \.sideX, range: 0...80, step: 2, show: Fit.mm),
            Knob(id: "sideY", name: "กล้องเยื้องบน", path: \.sideY, range: -20...40, step: 2, show: Fit.mm),
            Knob(id: "light", name: "ความสว่างห้อง", path: \.light, range: 0.3...1.2, step: 0.05, show: { "\(Int(($0 * 100).rounded()))%" }),
            Knob(id: "room", name: "ระยะห้องในภาพ", path: \.room, range: 0.4...4, step: 0.2, show: { $0 < 0.5 ? "ตามหน้าต่าง" : "\(($0 * 10).rounded() / 10) ม." })
        ], [
            Knob(id: "detail", name: "ความละเอียด", path: \.detail, range: 1.6...3, step: 0.2, show: { "\(($0 * 10).rounded() / 10) เท่า" }),
            Knob(id: "crisp", name: "ความคม", path: \.crisp, range: 0...1.2, step: 0.05, show: { "\(Int(($0 * 100).rounded()))%" }),
            Knob(id: "tint", name: "แก้ขอบรุ้ง", path: \.tint, range: 0...2, step: 0.1, show: Fit.times),
            Knob(id: "gap", name: "ระยะห่างตา", path: \.gap, range: 54...74, step: 0.5, show: Fit.mm),
            Knob(id: "big", name: "ขนาดหน้าต่าง", path: \.big, range: 0.8...2, step: 0.05, show: Fit.times),
            Knob(id: "stare", name: "จ้องนานเท่าไรถึงกด", path: \.stare, range: 0.6...3, step: 0.1, show: { "\(($0 * 10).rounded() / 10) วิ" })
        ], [
            Knob(id: "reach", name: "ระยะหน้าต่างที่แตะ", path: \.reach, range: 30...60, step: 2, show: { "\(Int($0.rounded())) ซม." }),
            Knob(id: "press", name: "ต้องกดลึกแค่ไหน", path: \.press, range: -4...4, step: 0.5, show: { abs($0) < 0.1 ? "พอดีแผ่น" : ($0 > 0 ? "ลึกขึ้น " : "ตื้นลง ") + "\((abs($0) * 10).rounded() / 10) ซม." })
        ]]
        static func knob(_ p: WritableKeyPath<Look, Double>) -> Knob? { knobs.joined().first { $0.path == p } }
        /// กดปุ่ม id แบบ "lens+" หรือ "lens-" คืน false ถ้าไม่ใช่ปุ่มของหน้านี้
        mutating func press(_ id: String) -> Bool {
            guard let sign = id.last, sign == "+" || sign == "-", let k = Look.knobs.joined().first(where: { $0.id == id.dropLast() }) else { return false }
            let n = (self[keyPath: k.path] / k.step).rounded() + (sign == "+" ? 1 : -1); self[keyPath: k.path] = Fit.keep((n * k.step * 1000).rounded() / 1000, k.range); return true
        }
        /// แต้มสีที่ต้องเลื่อนสวนเลนส์ เลนส์ยิ่งโค้งยิ่งมาก
        var fringe: Float { Float((0.25 + 0.43 * bend) * tint) }
    }
    enum Step: Int, CaseIterable { case lens = 1, lift, bend }
    enum Event { case idle, changed, next, done }
    private(set) var step = Step.lens
    var look: Look
    /// ระดับหัวปกติของคนนี้ (คนที่ใส่แว่นเอียงนิดๆ) เรียนรู้ไว้ก่อนเริ่ม ค่าจะได้ไม่ไหลเอง
    private let level: Double
    private var since: Double, low = 0.0, calm = 0.0, armed = false
    init(_ l: Look, now: Double, level: Double = 0) { look = l; since = now; self.level = Fit.keep(level, -0.15...0.15) }

    /// ไปขั้นต่อไป กดซ้ำเร็วเกินไปไม่นับ
    mutating func next(_ now: Double) -> Event {
        guard now - since > 0.7 else { return .idle }
        since = now; low = 0; calm = 0; armed = false
        guard let s = Step(rawValue: step.rawValue + 1) else { return .done }
        step = s; return .next
    }
    /// roll = เอียงหัวไปทางขวาเป็นบวก, pitch = เงยเป็นบวก (เรเดียน)
    mutating func feed(roll: Double, pitch: Double, now: Double, dt: Double) -> Event {
        // ก้มมองพื้นครึ่งวินาทีแล้วเงยกลับ = ไปต่อ ใช้ได้แม้มือไม่ว่าง
        if pitch < -0.6 { low += dt } else if pitch > -0.3 { if low > 0.5 { return next(now) }; low = 0 }
        guard abs(pitch) < 0.45 else { return .idle }
        let r = roll - level
        // ขึ้นขั้นใหม่ให้กลับมาหัวตรงก่อน ค่าจะได้ไม่วิ่งต่อจากที่เอียงค้างไว้ แต่ถ้าเอียงค้างเกินวินาทีเศษแปลว่าตั้งใจปรับแล้ว
        guard armed else { calm = abs(r) < 0.12 ? calm + dt : 0; armed = calm > 0.12 || now - since > 1.3; return .idle }
        let k = min(1, max(0, (abs(r) - 0.14) / 0.31)) * (r < 0 ? -1 : 1) * min(0.1, max(0, dt))
        guard k != 0 else { return .idle }
        let old = look
        switch step {
        case .lens: look.lens = Fit.keep(look.lens + k * 5, Look.lenses)
        case .lift: look.lift = Fit.keep(look.lift + k * 1.6, Look.lifts)
        case .bend: look.bend = Fit.keep(look.bend + k * 0.5, Look.bends)
        }
        return look == old ? .idle : .changed
    }
    static func keep(_ v: Double, _ r: ClosedRange<Double>) -> Double { min(r.upperBound, max(r.lowerBound, v)) }

    var title: String { switch step { case .lens: return "1/3 ระยะห่างเลนส์"; case .lift: return "2/3 สูงต่ำ"; case .bend: return "3/3 ความโค้ง" } }
    var how: String { switch step { case .lens: return "เอียงหัวจนเส้นบนกับเส้นล่างต่อกันพอดี"; case .lift: return "เอียงหัวจนเส้นซ้ายกับเส้นขวาอยู่ระดับเดียวกัน"; case .bend: return "เอียงหัวจนเส้นตารางตรงทุกเส้น" } }
    var value: String { switch step { case .lens: return Fit.mm(look.lens); case .lift: return Fit.mm(look.lift); case .bend: return Fit.times(look.bend) } }
    static func mm(_ v: Double) -> String { "\((v * 10).rounded() / 10) มม." }
    static func times(_ v: Double) -> String { "\((v * 100).rounded() / 100) เท่า" }
}

/// ทิศของหัวจากเซนเซอร์ในเครื่องอย่างเดียว ใช้คู่กับกล้องอัลตร้าไวด์ ซึ่ง ARKit เปิดไม่ได้
/// รู้ว่าหัวหันและเอียงไปทางไหน แต่ไม่รู้ว่าเดิน จึงใช้แบบจำลองคอแทนการขยับของตา
final class Neck: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(t: Double, q: simd_quatf)] = [], twist = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), want: Float?, vote: Float = 0
    /// ตาอยู่เหนือและหน้าจุดหมุนของคอ (เมตร)
    static let reach = SIMD3<Float>(0, 0.06, -0.09)
    /// เริ่มใหม่ โดยให้ทิศที่หันอยู่ตอนนี้ตรงกับทิศนี้ของห้อง
    func face(_ heading: Float) { lock.lock(); log = []; want = heading; lock.unlock() }
    static func heading(_ q: simd_quatf) -> Float { let f = q.act(SIMD3(0, 0, -1)); return atan2(f.x, -f.z) }
    /// q = ท่าของเครื่องจาก CoreMotion (แกน z ของห้องชี้ขึ้น), down = ทิศแรงโน้มถ่วงในแกนของเครื่อง, left = ถือกลับด้าน
    func add(_ t: Double, _ q: simd_quatf, down: SIMD3<Float>, left: Bool) {
        // ตัวเลขนี้ตีความได้สองทาง (เครื่องไปห้อง หรือห้องไปเครื่อง) ทางที่ถูก แรงโน้มถ่วงต้องชี้ลงตรงๆ เสมอ จึงสะสมคะแนนแล้วเลือกทางเดียว
        let a = q.act(down).z, b = q.inverse.act(down).z; guard min(a, b) < -0.98 else { return }
        lock.lock(); vote = max(-4, min(4, vote + b - a)); let body = vote >= 0 ? q : q.inverse, sure = abs(vote) > 0.001; lock.unlock(); guard sure else { return }
        let stand = simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0)), hold = simd_quatf(angle: left ? .pi / 2 : -.pi / 2, axis: SIMD3(0, 0, 1))
        var v = stand * body * hold
        lock.lock(); defer { lock.unlock() }
        if let h = want { want = nil; twist = simd_quatf(angle: Neck.heading(v) - h, axis: SIMD3(0, 1, 0)) }
        v = twist * v; if let l = log.last { if t <= l.t { return }; if simd_dot(l.q.vector, v.vector) < 0 { v = simd_quatf(vector: -v.vector) } }
        log.append((t, v)); if log.count > 400 { log.removeFirst(log.count - 400) }
    }
    /// ท่าหัวตอนเวลา t: แกน ขวา บน เข้าหาผู้ดู ในพิกัดห้อง เลยค่าล่าสุดไปนิดหน่อยเดาจากความเร็วหัว
    func at(_ t: Double) -> simd_quatf? {
        lock.lock(); defer { lock.unlock() }
        guard let z = log.last, let f = log.first, log.count > 4 else { return nil }
        if t >= z.t {
            let a = log[log.count - 5], w = Spin.vector(a.q.inverse * z.q) / Float(max(0.01, z.t - a.t)), r = w * Float(min(0.06, t - z.t)), n = simd_length(r)
            return n < 1e-6 ? z.q : z.q * simd_quatf(angle: n, axis: r / n)
        }
        if t <= f.t { return f.q }
        var i = log.count - 2; while i > 0, log[i].t > t { i -= 1 }
        let a = log[i], b = log[i + 1], k = Float((t - a.t) / max(1e-6, b.t - a.t)), v = a.q.vector * (1 - k) + b.q.vector * k
        return simd_quatf(vector: v / (v * v).sum().squareRoot())
    }
    /// หมุนไปเท่าไรระหว่างสองเวลา (แกนของภาพ)
    func turn(from a: Double, to b: Double) -> SIMD3<Float>? { guard let p = at(a), let q = at(b) else { return nil }; return Spin.vector(p.inverse * q) }
}

/// จำความเร็วการหันหัวจากไจโร แล้วตอบว่าหัวหมุนไปเท่าไรระหว่างสองเวลา
/// ภาพกล้องช้ากว่าความจริงหลายสิบมิลลิวินาที จึงหมุนภาพตามให้ก่อนขึ้นจอ ห้องจะนิ่ง ไม่ไหลตามหัว
final class Spin: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(t: Double, w: SIMD3<Float>)] = []
    // เทียบไจโรกับ ARKit อยู่ตลอด ถ้าไม่ตรงกันจะไม่หมุนภาพให้ เพราะหมุนผิดทิศแย่กว่าไม่หมุน
    private var same: Float = 0, gyro: Float = 0, real: Float = 0, last: (t: Double, q: simd_quatf)?
    private(set) var trust: Float = 0
    private var seen: [(t: Double, q: simd_quatf)] = [], miss: [Float] = [0, 0, 0], behind = 0

    /// w = ความเร็วเชิงมุมรอบแกน ขวา บน เข้าหาผู้ดู (เรเดียน/วิ)
    func add(_ t: Double, _ w: SIMD3<Float>) {
        guard w.x.isFinite, w.y.isFinite, w.z.isFinite else { return }
        lock.lock(); defer { lock.unlock() }
        if let l = log.last, t <= l.t { return }
        log.append((t, w)); if log.count > 80 { log.removeFirst(log.count - 80) }
    }
    func reset() { lock.lock(); log = []; seen = []; miss = [0, 0, 0]; behind = 0; last = nil; same = 0; gyro = 0; real = 0; trust = 0; lock.unlock() }

    /// หมุนไปเท่าไรจาก a ถึง b เลยค่าล่าสุดไปได้ไม่เกิน 60 มิลลิวินาที (เดาจากความเร็วล่าสุด)
    func turn(from a: Double, to b: Double) -> SIMD3<Float>? { lock.lock(); defer { lock.unlock() }; return sum(a, b) }
    /// มุมที่ต้องหมุนภาพ ลดลงเป็นศูนย์เมื่อยังไม่มั่นใจในไจโร
    func offset(from a: Double, to b: Double) -> SIMD3<Float>? { lock.lock(); defer { lock.unlock() }; return trust > 0 ? sum(a, b).map { $0 * trust } : nil }
    private func sum(_ a: Double, _ b: Double) -> SIMD3<Float>? {
        guard let f = log.first, let z = log.last, log.count > 3, a >= f.t, b > a, b - z.t < 0.06 else { return nil }
        var s = SIMD3<Float>(repeating: 0)
        for i in 1..<log.count {
            let p = log[i - 1], n = log[i], x = max(a, p.t), y = min(b, n.t); guard y > x else { continue }
            let mid = Float(((x + y) / 2 - p.t) / (n.t - p.t)); s += (p.w + (n.w - p.w) * mid) * Float(y - x)
        }
        if b > z.t { s += (z.w + log[log.count - 2].w) / 2 * Float(b - max(a, z.t)) }
        return s
    }
    /// ภาพใหม่จากกล้อง: เวลาที่ถ่าย และทิศที่ ARKit บอก (แกน ขวา บน เข้าหาผู้ดู)
    func frame(_ t: Double, _ q: simd_quatf) {
        lock.lock(); defer { lock.unlock() }
        seen.append((t, q)); if seen.count > 6 { seen.removeFirst() }
        guard let l = last else { last = (t, q); return }
        guard t - l.t > 0.045 else { return } // เทียบทีละสามภาพ มุมจะใหญ่พอให้วัดได้
        last = (t, q); guard t - l.t < 0.2, let g = sum(l.t, t) else { return }
        let a = Spin.vector(l.q.inverse * q)
        same = same * 0.985 + simd_dot(a, g); gyro = gyro * 0.985 + simd_dot(g, g); real = real * 0.985 + simd_dot(a, a)
        let r = same / max(1e-9, (gyro * real).squareRoot()), k = same / max(1e-9, gyro)
        guard real > 0.004 else { return } // ยังหันไม่พอจะตัดสิน
        trust = r > 0.9 && k > 0.75 && k < 1.3 ? min(1, trust + 0.12) : max(0, trust - 0.3)
    }
    /// ภาพที่กำลังวาดถ่ายเมื่อไร ดูจากทิศกล้องที่ใช้วาดว่าตรงกับภาพไหน
    /// ปกติจอใช้ภาพช้ากว่าภาพล่าสุดเท่าเดิมเสมอ จึงสะสมหลักฐานแล้วยึดค่าเดียว เว้นแต่เฟรมนี้ต่างชัดเจน ภาพจะได้ไม่สั่น
    func stamp(_ q: simd_quatf) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let newest = seen.last else { return nil }
        let n = min(3, seen.count); guard n > 1 else { return newest.t }
        let far = (0..<n).map { simd_length(Spin.vector(seen[seen.count - 1 - $0].q.inverse * q)) }
        for k in 0..<n { miss[k] = miss[k] * 0.97 + far[k] }
        let best = (0..<n).min { miss[$0] < miss[$1] } ?? 0; if miss[best] < miss[min(behind, n - 1)] * 0.8 { behind = best }
        let k = min(behind, n - 1), now = (0..<n).min { far[$0] < far[$1] } ?? k
        return seen[seen.count - 1 - (far[now] + 0.01 < far[k] ? now : k)].t
    }
    /// แกนของเครื่อง (x ขวา y บน z ออกจากจอ ตอนถือแนวตั้ง) -> แกนของภาพแนวนอน ขวา บน เข้าหาผู้ดู
    static func view(_ w: SIMD3<Float>, left: Bool) -> SIMD3<Float> { left ? SIMD3(w.y, -w.x, w.z) : SIMD3(-w.y, w.x, w.z) }
    static func vector(_ q: simd_quatf) -> SIMD3<Float> {
        let v = q.real < 0 ? -q.imag : q.imag, s = simd_length(v); return s < 1e-7 ? v * 2 : v / s * 2 * atan2(s, abs(q.real))
    }
    /// เมทริกซ์สามแถวสำหรับตัววาด: ทิศที่เห็นตอนขึ้นจอ -> ทิศเดียวกันตอนถ่าย (แกน ขวา ล่าง หน้า)
    static func rows(_ f: SIMD3<Float>) -> [SIMD4<Float>] {
        let r = SIMD3<Float>(f.x, -f.y, -f.z), a = simd_length(r)
        guard a > 1e-6, a < 0.35 else { return [SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0)] }
        let u = r / a, c = cos(a), s = sin(a), k = 1 - c
        return [SIMD4(c + u.x * u.x * k, u.x * u.y * k - u.z * s, u.x * u.z * k + u.y * s, 0),
                SIMD4(u.y * u.x * k + u.z * s, c + u.y * u.y * k, u.y * u.z * k - u.x * s, 0),
                SIMD4(u.z * u.x * k - u.y * s, u.z * u.y * k + u.x * s, c + u.z * u.z * k, 0)]
    }
}
