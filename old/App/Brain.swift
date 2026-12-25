import Foundation
#if canImport(simd)
import simd
#endif

// ตัวจับมือ: ส่วนคำนวณล้วนๆ ไม่ผูกกับกล้องหรือ iOS จึงทดสอบแยกได้
// ลำดับงาน: หาฝ่ามือทั้งภาพ -> ตัดภาพรอบมือ -> โมเดลบอก 21 จุด -> เฟรมต่อไปตัดภาพจากจุดเดิม ไม่ต้องหาใหม่
// วิธีตัดภาพและตัวเลขที่ใช้ตามแบบ MediaPipe Hands (Google, Apache License 2.0)

/// เลนส์ของกล้อง หน่วยพิกเซล
struct Lens { var fx: Float = 1521, fy: Float = 1521, cx: Float = 960, cy: Float = 720 }

/// กรอบสี่เหลี่ยมจัตุรัสที่หมุนได้ในภาพกล้อง (จุดกลาง ขนาด มุมหมุน)
struct Roi {
    var x: Float, y: Float, size: Float, turn: Float
    /// พื้นที่ทับกันเทียบกับพื้นที่รวม
    func over(_ b: Roi) -> Float {
        let w = min(x + size / 2, b.x + b.size / 2) - max(x - size / 2, b.x - b.size / 2)
        let h = min(y + size / 2, b.y + b.size / 2) - max(y - size / 2, b.y - b.size / 2)
        guard w > 0, h > 0 else { return 0 }
        let i = w * h
        return i / (size * size + b.size * b.size - i)
    }
    /// แปลงจุดในกรอบ (0–1) เป็นพิกเซลของภาพ
    func toImage(_ u: Float, _ v: Float) -> SIMD2<Float> {
        let c = cos(turn), s = sin(turn), a = (u - 0.5) * size, b = (v - 0.5) * size
        return SIMD2<Float>(x + a * c - b * s, y + a * s + b * c)
    }
}

/// ฝ่ามือที่เจอในภาพ
struct PalmBox {
    var score: Float, box: SIMD4<Float>, wrist: SIMD2<Float>, middle: SIMD2<Float>
    var roi: Roi {
        let w = box.z - box.x, h = box.w - box.y
        let r = HandGeo.norm(Float.pi / 2 - atan2(-(middle.y - wrist.y), middle.x - wrist.x))
        let x = (box.x + box.z) / 2 + 0.5 * h * sin(r), y = (box.y + box.w) / 2 - 0.5 * h * cos(r)
        return Roi(x: x, y: y, size: max(w, h) * 2.6, turn: r)
    }
}

/// 21 จุดของมือหนึ่งข้างในภาพกล้อง
struct Marks {
    /// พิกเซลของภาพ (z = ความลึกเทียบข้อมือ หน่วยพิกเซล)
    var pts: [V3]
    /// เมตร แกนของกล้อง: x ขวา y ลง z ออกจากกล้อง
    var world: [V3]
    /// ความมั่นใจว่าเป็นมือ และโอกาสเป็นมือขวา
    var sure: Float, right: Float
    func at(_ i: Int) -> SIMD2<Float> { SIMD2<Float>(pts[i].x, pts[i].y) }
    /// จุดห่างกันเฉลี่ยกี่เท่าของขนาดมือ ใช้ดูว่าเป็นมือเดียวกันไหม
    func apart(_ b: Marks) -> Float {
        var d: Float = 0; for i in 0..<21 { d += simd_distance(at(i), b.at(i)) }
        return d / 21 / min(size, b.size)
    }
    /// ขนาดฝ่ามือในภาพ ใช้เป็นหน่วยวัด
    var size: Float { max(1, max(simd_distance(at(0), at(9)), simd_distance(at(5), at(17)) * 1.5)) }
}

enum HandGeo {
    static func norm(_ a: Float) -> Float { a - 2 * Float.pi * ((a + Float.pi) / (2 * Float.pi)).rounded(.down) }

    // MARK: หาฝ่ามือ
    static let grid = 192
    static let anchors: [SIMD2<Float>] = {
        var a: [SIMD2<Float>] = []
        for (step, n) in [(8, 2), (16, 6)] {
            let g = grid / step
            for y in 0..<g { for x in 0..<g { for _ in 0..<n { a.append(SIMD2<Float>((Float(x) + 0.5) / Float(g), (Float(y) + 0.5) / Float(g))) } } }
        }
        return a
    }()
    /// อ่านผลของโมเดลหาฝ่ามือ frame = กรอบที่ใช้ตัดภาพทั้งภาพ
    static func palms(_ least: Float, frame: Roi, score: (Int) -> Float, box: (Int, Int) -> Float) -> [PalmBox] {
        let cut = log(least / (1 - least)), n = Float(grid)
        typealias Raw = (s: Float, b: SIMD4<Float>, w: SIMD2<Float>, m: SIMD2<Float>)
        var all: [Raw] = []
        for i in 0..<anchors.count {
            let v = score(i); guard v > cut else { continue }
            let a = anchors[i], cx = box(i, 0) / n + a.x, cy = box(i, 1) / n + a.y, w = box(i, 2) / n, h = box(i, 3) / n
            let wrist = SIMD2<Float>(box(i, 4) / n + a.x, box(i, 5) / n + a.y), middle = SIMD2<Float>(box(i, 8) / n + a.x, box(i, 9) / n + a.y)
            all.append((1 / (1 + exp(-min(60, v))), SIMD4<Float>(cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2), wrist, middle))
        }
        all.sort { $0.s > $1.s }
        // รวมกรอบที่ทับกันเป็นอันเดียว ถ่วงน้ำหนักตามความมั่นใจ
        var out: [PalmBox] = []
        while let top = all.first {
            var sum: Float = 0, b = SIMD4<Float>(0, 0, 0, 0), w = SIMD2<Float>(0, 0), m = SIMD2<Float>(0, 0), rest: [Raw] = []
            for q in all { if same(top.b, q.b) > 0.3 { sum += q.s; b += q.b * q.s; w += q.w * q.s; m += q.m * q.s } else { rest.append(q) } }
            b /= sum; w /= sum; m /= sum
            let lo = frame.toImage(b.x, b.y), hi = frame.toImage(b.z, b.w)
            out.append(PalmBox(score: top.s, box: SIMD4<Float>(min(lo.x, hi.x), min(lo.y, hi.y), max(lo.x, hi.x), max(lo.y, hi.y)), wrist: frame.toImage(w.x, w.y), middle: frame.toImage(m.x, m.y)))
            all = rest
        }
        return out
    }
    private static func same(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
        let w = max(0, min(a.z, b.z) - max(a.x, b.x)), h = max(0, min(a.w, b.w) - max(a.y, b.y)), i = w * h
        let u = (a.z - a.x) * (a.w - a.y) + (b.z - b.x) * (b.w - b.y) - i
        return u > 0 ? i / u : 0
    }

    // MARK: 21 จุด
    static let input = 224
    /// แปลงผลของโมเดลกลับเป็นพิกัดภาพ
    static func marks(_ v: [Float], _ w: [Float], sure: Float, right: Float, _ r: Roi) -> Marks {
        let c = cos(r.turn), s = sin(r.turn), n = Float(input)
        var p: [V3] = [], q: [V3] = []; p.reserveCapacity(21); q.reserveCapacity(21)
        for i in 0..<21 {
            let a = r.toImage(v[i * 3] / n, v[i * 3 + 1] / n)
            p.append(V3(a.x, a.y, v[i * 3 + 2] / n * r.size))
            let x = w[i * 3], y = w[i * 3 + 1]
            q.append(V3(x * c - y * s, x * s + y * c, w[i * 3 + 2]))
        }
        return Marks(pts: p, world: q, sure: sure, right: right)
    }
    private static let core = [0, 1, 2, 3, 5, 6, 9, 10, 13, 14, 17, 18]
    /// กรอบของเฟรมถัดไป คิดจากจุดของเฟรมนี้ p(i) = จุดที่ i
    static func roi(_ p: (Int) -> SIMD2<Float>) -> Roi {
        let a = p(0), m = ((p(6) + p(14)) / 2 + p(10)) / 2
        let r = norm(Float.pi / 2 - atan2(-(m.y - a.y), m.x - a.x))
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for i in core { let q = p(i); lo = simd_min(lo, q); hi = simd_max(hi, q) }
        let mid = (lo + hi) / 2, c = cos(r), s = sin(r)
        lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude); hi = -lo
        for i in core { let d = p(i) - mid, q = SIMD2<Float>(d.x * c + d.y * s, -d.x * s + d.y * c); lo = simd_min(lo, q); hi = simd_max(hi, q) }
        let o = (lo + hi) / 2, z = hi - lo, oy = o.y - 0.1 * z.y
        return Roi(x: mid.x + o.x * c - oy * s, y: mid.y + o.x * s + oy * c, size: max(z.x, z.y) * 2, turn: r)
    }
    static func roi(_ m: Marks) -> Roi { roi { m.at($0) } }
}

/// ตำแหน่งมือในสามมิติจากกล้องตัวเดียว: เอารูปมือที่โมเดลบอกไปวางให้ตรงกับจุดในภาพ
enum HandSpace {
    private static let bones: [(Int, Int)] = [(0, 5), (0, 17), (5, 17), (5, 9), (9, 13), (13, 17), (0, 9), (0, 13)]
    /// จุดบนฝ่ามือ ไม่ขยับตามนิ้ว
    static let palm = [0, 1, 2, 5, 9, 13, 17]
    /// ความยาวกระดูกฝ่ามือเฉลี่ยของคนทั่วไป (เมตร)
    static let normal: Float = 0.062
    static func bone(_ w: [V3]) -> Float { var s: Float = 0; for b in bones { s += simd_distance(w[b.0], w[b.1]) }; return s / Float(bones.count) }

    /// คืน 21 จุดเป็นเมตรในแกนกล้อง (nil = คิดไม่ได้)
    static func solve(_ m: Marks, _ lens: Lens, bone size: Float = HandSpace.normal) -> [V3]? {
        let b = bone(m.world); guard b > 0.01, m.pts.count == 21 else { return nil }
        let k = size / b
        // โมเดลเห็นมือเหมือนมองตรงๆ ต้องหมุนไปตามแนวสายตาจริงก่อน
        var ray = V3(0, 0, 0), n: Float = 0
        for i in palm { ray.x += (m.pts[i].x - lens.cx) / lens.fx; ray.y += (m.pts[i].y - lens.cy) / lens.fy; n += 1 }
        let d = simd_normalize(V3(ray.x / n, ray.y / n, 1)), a = V3(-d.y, d.x, 0), q = 1 / (1 + d.z)
        var w: [V3] = []; w.reserveCapacity(21)
        for v in m.world { let u = v * k, c1 = simd_cross(a, u), c2 = simd_cross(a, c1); w.append(u + c1 + c2 * q) }
        var A: Float = 0, B: Float = 0, Q: Float = 0, r1: Float = 0, r2: Float = 0, r3: Float = 0
        for i in palm {
            let x = (m.pts[i].x - lens.cx) / lens.fx, y = (m.pts[i].y - lens.cy) / lens.fy, ex = x * w[i].z - w[i].x, ey = y * w[i].z - w[i].y
            A += x; B += y; Q += x * x + y * y; r1 += ex; r2 += ey; r3 -= x * ex + y * ey
        }
        let low = Q - (A * A + B * B) / n; guard low > 1e-7 else { return nil }
        let z = (r3 + (A * r1 + B * r2) / n) / low; guard z > 0.04, z < 6 else { return nil }
        let t = V3((r1 + A * z) / n, (r2 + B * z) / n, z)
        return w.map { $0 + t }
    }
    static func far(_ j: [V3]) -> Float { var s: Float = 0; for i in palm { s += j[i].z }; return s / Float(palm.count) }
}

/// สิ่งที่ตัวติดตามต้องใช้จากเฟรมปัจจุบัน
protocol HandNets: AnyObject {
    func marks(_ r: Roi) -> Marks?
    func palms(_ least: Float) -> [Roi]
    /// มือที่ระบบอื่นเห็น ใช้เสริมเวลาหาไม่เจอ
    func spare() -> [Roi]
    /// ระยะกลางๆ จากเครื่องวัดของ iPhone ตรงจุดเหล่านั้น (nil = วัดได้ไม่ถึง least จุด)
    func far(_ at: [SIMD2<Float>], least: Int) -> Float?
}

/// ติดตามมือของเราสองข้าง และจำไว้ว่ามือไหนเป็นของคนอื่น
/// มือเรา: อยู่ในระยะแขน แขนทอดเข้าหากล้อง / มือคนอื่น: อยู่ไกลกว่า หรือแขนทอดไกลออกไป
final class HandTracker {
    enum Whose { case unsure, mine, other }
    struct Found { let id: Int, marks: Marks, right: Float, joints: [V3], far: Float, seen: Float? }
    struct Track {
        let id: Int
        var roi: Roi, marks: Marks, time: Double, first: Double
        var drift = SIMD2<Float>(0, 0), bad = 0, looks = 0, side: Float = 0, sure: Float = 1
        var whose = Whose.unsure, good = 0, goodAt = 0.0, odd = 0.0, far: Float = 0, seen: Float?, joints: [V3] = []
        /// โอกาสเป็นมือขวา สะสมจากทุกเฟรม ไม่พลิกไปมา
        var right: Float { 1 / (1 + exp(-side)) }
    }
    private(set) var tracks: [Track] = []
    private var ghosts: [Track] = [], next = 0, tick = 0, last = 0.0, searched = -9.0, searches = 0, busyAt = 0.0, before = 0, depthAt = -9.0
    /// ขนาดมือจริงเทียบกับคนทั่วไป ค่อยๆ เรียนรู้จากเครื่องวัดระยะ
    var scale: Float = 1
    /// ผ่อนแรงเมื่อเครื่องร้อน 1 = ปกติ
    var ease = 1.0
    static let near: Float = 0.72, keep: Float = 0.95
    var strangers: Int { tracks.filter { $0.whose == .other }.count }
    private(set) var crops = 0, scans = 0

    func reset() { tracks = []; ghosts = []; searched = -9 }

    /// up = ทิศ "ขึ้น" ของภาพ (กล้องอาจถูกถือกลับหัว)
    func step(_ net: HandNets, time: Double, lens: Lens, up: SIMD2<Float>) -> [Found] {
        tick += 1
        if time - last > 0.6 || time < last { reset() }
        last = time; ghosts.removeAll { time - $0.time > 0.6 }
        var live: [Track] = []
        for old in tracks.sorted(by: { rank($0) < rank($1) }) {
            var t = old
            // มือคนอื่น ดูห่างๆ พอให้รู้ว่ายังอยู่ตรงไหน
            if t.whose == .other, (tick + t.id) % 3 != 0 { live.append(t); continue }
            let gap = Float(max(0.004, time - t.time)); var r = t.roi
            if t.bad == 0 { let lim = r.size * 0.2, v = t.drift * min(gap, 0.05); r.x += max(-lim, min(lim, v.x)); r.y += max(-lim, min(lim, v.y)) }
            else { r.size *= 1 + 0.07 * Float(min(6, t.bad)) }
            crops += 1
            guard let m = net.marks(r), m.sure >= (t.whose == .mine ? 0.3 : 0.5) else {
                t.bad += 1
                if time - t.time < (t.whose == .mine ? 0.16 : 0.09) { live.append(t) } else if t.whose != .unsure { ghosts.append(t) }
                continue
            }
            let q = HandGeo.roi(m)
            // กรอบสองอันวิ่งมาเจอมือเดียวกัน เก็บอันที่มาก่อน
            if live.contains(where: { $0.bad == 0 && $0.marks.apart(m) < 0.35 }) { continue }
            let v = (SIMD2<Float>(q.x, q.y) - SIMD2<Float>(t.roi.x, t.roi.y)) / gap
            t.drift = t.bad == 0 ? t.drift * 0.4 + v * 0.6 : SIMD2<Float>(0, 0)
            see(&t, m, q, time); judge(&t, net, lens, up, time, gap); live.append(t)
        }
        search(net, &live, time, lens, up)
        settle(&live)
        tracks = live
        return live.filter { $0.whose == .mine && $0.time == time }.prefix(2).map { t in
            Found(id: t.id, marks: t.marks, right: t.right, joints: t.joints.map { $0 * scale }, far: t.far, seen: t.seen)
        }
    }
    private func rank(_ t: Track) -> Int { (t.whose == .mine ? 0 : t.whose == .unsure ? 1 : 2) * 100_000 + min(99_999, t.id) }
    private func see(_ t: inout Track, _ m: Marks, _ q: Roi, _ time: Double) {
        t.marks = m; t.roi = q; t.time = time; t.bad = 0; t.looks += 1; t.sure += (m.sure - t.sure) * 0.1
        let p = max(0.03, min(0.97, m.right)); t.side = max(-6, min(6, t.side * 0.97 + log(p / (1 - p)) * 0.25 * m.sure))
    }

    // MARK: มือใหม่
    private func search(_ net: HandNets, _ live: inout [Track], _ time: Double, _ lens: Lens, _ up: SIMD2<Float>) {
        let mine = live.filter { $0.whose == .mine && $0.bad == 0 }.count
        if mine != before { before = mine; busyAt = time }
        guard mine < 2 else { return }
        // เพิ่งมีมือเข้าออก: หาถี่ๆ ราว 30 ครั้ง/วิ บางมุมตัวหาฝ่ามือเห็นแค่แวบเดียว นิ่งไปนานแล้วค่อยหาห่างลง
        let wait = (time - busyAt < 10 ? 0.030 : 0.055) * ease
        guard time - searched >= wait - 0.004 else { return }
        searched = time; searches += 1; scans += 1
        var list = net.palms(0.25)
        // ไม่เจอเลย: ให้อีกระบบช่วยดูเป็นครั้งคราว
        if list.isEmpty, mine == 0, searches % 9 == 4 { list = net.spare() }
        var tries = 0
        for r in list where tries < 2 {
            if live.contains(where: { $0.bad == 0 && $0.roi.over(r) > 0.5 }) { continue }
            tries += 1; crops += 1
            guard var m = net.marks(r), m.sure > 0.3 else { continue }
            // ยังก้ำกึ่ง: ตัดภาพใหม่ให้พอดีมือแล้วดูอีกครั้ง
            if m.sure < 0.6 { crops += 1; guard let again = net.marks(HandGeo.roi(m)), again.sure >= 0.55 else { continue }; m = again }
            let q = HandGeo.roi(m)
            if live.contains(where: { $0.bad == 0 && $0.marks.apart(m) < 0.45 }) { continue }
            // มือเดิมที่หลุดไปแวบหนึ่ง ได้หมายเลขและสถานะเดิมคืน
            if let i = live.firstIndex(where: { $0.bad > 0 && $0.roi.over(q) > 0.15 }) {
                var t = live[i]; let gap = Float(max(0.004, time - t.time)); t.drift = SIMD2<Float>(0, 0); see(&t, m, q, time); judge(&t, net, lens, up, time, gap); live[i] = t; continue
            }
            if let i = ghosts.firstIndex(where: { $0.roi.over(q) > 0.1 && abs($0.roi.size / q.size - 1) < 0.5 }) {
                var t = ghosts.remove(at: i); let gap = Float(max(0.004, time - t.time)); t.drift = SIMD2<Float>(0, 0); see(&t, m, q, time); judge(&t, net, lens, up, time, gap); live.append(t); continue
            }
            guard live.count < 5 else { continue }
            next += 1; var t = Track(id: next, roi: q, marks: m, time: time, first: time)
            see(&t, m, q, time); judge(&t, net, lens, up, time, 0.03); live.append(t)
        }
    }

    // MARK: มือใคร
    private func judge(_ t: inout Track, _ net: HandNets, _ lens: Lens, _ up: SIMD2<Float>, _ time: Double, _ gap: Float) {
        guard let j = HandSpace.solve(t.marks, lens) else { return }
        t.joints = j
        let m = t.marks, z = HandSpace.far(j), size = m.size, dt = Double(min(0.1, gap))
        let seen = net.far([0, 1, 5, 9, 13, 17].map { m.at($0) }, least: 3)
        // ท่อนแขน = ต่อจากข้อมือไปทางตรงข้ามกับนิ้ว
        let a = m.at(0), d = a - m.at(9), arm = net.far([0.6, 0.8, 1.0, 1.2].map { a + d * Float($0) }, least: 2)
        if seen != nil { depthAt = time }
        t.seen = seen
        let far = seen.map { ($0 + z) / 2 } ?? z
        t.far = t.looks <= 1 ? far : t.far + (far - t.far) * 0.4
        // แขนไกลกว่าฝ่ามือ = คนอื่นยื่นมือมาทางเรา ถ้าไกลกว่ามากๆ แปลว่าไปโดนคนที่ยืนอยู่ข้างหลัง ไม่ใช่แขน
        var away = false
        if let s = seen, let r = arm { away = r - s > 0.12 && r - s < 0.65 }
        let above = simd_dot(a - m.at(9), up) / size > 0.45
        // แขนใกล้กล้องกว่าฝ่ามือ = หลักฐานชัดว่าเป็นแขนเรา
        var ours = false
        if let s = seen, let r = arm { ours = s - r > 0.02 }
        switch t.whose {
        case .unsure:
            let sureFar = seen != nil || z < 0.5 || time - depthAt > 1
            if t.far < HandTracker.near, !away, !above, sureFar { if t.good == 0 { t.goodAt = time }; t.good += 1; t.odd = max(0, t.odd - dt) }
            else if away || t.far > 0.85 && m.sure > 0.6 { t.good = 0; t.odd += dt; if t.odd > (away ? 0.12 : 0.25) { t.whose = .other; t.odd = 0 } }
            else { t.good = max(0, t.good - 1) }
        case .mine:
            t.odd = away || t.far > HandTracker.keep ? t.odd + dt : max(0, t.odd - dt * 2)
            if t.odd > 0.25 { t.whose = .other; t.odd = 0; t.good = 0 }
            else if let s = seen, s > 0.2, s < 0.75, z > 0.15 { scale += (max(0.86, min(1.16, s / z)) - scale) * 0.012 }
        case .other:
            // ตัดสินผิดไป: อยู่ใกล้และเห็นชัดว่าแขนเป็นของเรานานพอ มือที่ยื่นเข้ามาจากไกลๆ ยังเป็นของคนอื่นเสมอ
            // ถ้าเครื่องวัดระยะไม่ทำงาน ดูได้แค่ว่าอยู่ใกล้
            let blind = time - depthAt > 1, near = ours && t.far < 0.6 || t.far < 0.4 || blind && t.far < 0.62
            t.odd = !away && !above && near ? t.odd + dt : max(0, t.odd - dt)
            if t.odd > (blind ? 0.35 : 0.6) { t.whose = .unsure; t.odd = 0; t.good = 0 }
        }
    }
    /// รับมือใหม่เข้าเป็นมือเรา คนหนึ่งมีมือซ้ายกับขวาอย่างละข้าง
    private func settle(_ live: inout [Track]) {
        for i in live.indices.sorted(by: { live[$0].far < live[$1].far }) where live[i].whose == .unsure && live[i].bad == 0 && live[i].good >= 3 && live[i].time - live[i].goodAt > 0.028 {
            let mine = live.indices.filter { live[$0].whose == .mine }
            guard mine.count < 2 else {
                // มือที่ตามอยู่ดูไม่ค่อยเหมือนมือแล้ว ให้มือใหม่มาแทน
                if let w = mine.first(where: { live[$0].sure < 0.5 }) { live[w].whose = .other; live[i].whose = .mine }
                continue
            }
            if let o = mine.first, abs(live[o].side) > 1.2, abs(live[i].side) > 0.8, (live[o].side > 0) == (live[i].side > 0), live[i].far > live[o].far + 0.12 { live[i].whose = .other; continue }
            live[i].whose = .mine
        }
    }
}

/// ตัดภาพแบบหมุนได้จากภาพกล้อง (แผ่นความสว่าง + แผ่นสี) ออกเป็นสี่เหลี่ยมเล็กสำหรับโมเดล
struct CameraPlanes { let y: UnsafePointer<UInt8>, yRow: Int, c: UnsafePointer<UInt8>, cRow: Int, width: Int, height: Int; var full = true }
final class Cropper {
    private let ox = UnsafeMutablePointer<Int32>.allocate(capacity: 36), oy = UnsafeMutablePointer<Int32>.allocate(capacity: 36)
    deinit { ox.deallocate(); oy.deallocate() }
    /// out = ภาพ BGRA ขนาด n × n นอกขอบภาพเป็นสีดำ
    func cut(_ s: CameraPlanes, _ r: Roi, _ n: Int, _ out: UnsafeMutablePointer<UInt8>, row: Int) {
        let k = r.size / Float(n), c = cos(r.turn) * k, d = sin(r.turn) * k, one: Float = 65536
        // ภาพใหญ่กว่าช่องหลายเท่า: เฉลี่ยหลายจุดต่อหนึ่งช่อง ภาพจึงไม่แตก
        let m = max(1, min(4, Int((k * 0.8).rounded()))), count = m * m
        for a in 0..<m { for b in 0..<m {
            let u = (Float(a) + 0.5) / Float(m) - 0.5, v = (Float(b) + 0.5) / Float(m) - 0.5
            ox[a * m + b] = Int32((u * c - v * d) * one); oy[a * m + b] = Int32((u * d + v * c) * one)
        } }
        let start = r.toImage(0.5 / Float(n), 0.5 / Float(n)), cx = Int32(c * one), dx = Int32(d * one)
        let w = Int32(s.width), h = Int32(s.height), gain: Int32 = s.full ? 65536 : 76309, base: Int32 = s.full ? 0 : 16, cg: Int32 = s.full ? 65536 : 74606
        let rv = Int32(Int64(91881) * Int64(cg) >> 16), gu = Int32(Int64(22554) * Int64(cg) >> 16), gv = Int32(Int64(46802) * Int64(cg) >> 16), bu = Int32(Int64(116130) * Int64(cg) >> 16)
        @inline(__always) func byte(_ v: Int32) -> UInt8 { UInt8(truncatingIfNeeded: max(0, min(255, v >> 16))) }
        for j in 0..<n {
            var X = Int32(max(-30000, min(30000, start.x - Float(j) * d)) * one), Y = Int32(max(-30000, min(30000, start.y + Float(j) * c)) * one)
            var p = out + j * row
            for _ in 0..<n {
                var l: Int32 = 0, cb: Int32 = 0, cr: Int32 = 0
                if m == 1 {
                    // ขนาดใกล้เคียงกัน: เกลี่ยระหว่างสี่จุดรอบๆ
                    let x = X &- 32768, y = Y &- 32768, ix = x >> 16, iy = y >> 16, fx = (x & 65535) >> 8, fy = (y & 65535) >> 8
                    @inline(__always) func at(_ a: Int32, _ b: Int32) -> Int32 { a >= 0 && b >= 0 && a < w && b < h ? Int32(s.y[Int(b) * s.yRow + Int(a)]) : base }
                    let t = at(ix, iy) * (256 - fx) + at(ix + 1, iy) * fx, q = at(ix, iy + 1) * (256 - fx) + at(ix + 1, iy + 1) * fx
                    l = (t * (256 - fy) + q * fy) >> 16
                    let px = X >> 16, py = Y >> 16
                    if px >= 0, py >= 0, px < w, py < h { let e = s.c + Int(py >> 1) * s.cRow + Int(px >> 1) * 2; cb = Int32(e[0]) - 128; cr = Int32(e[1]) - 128 }
                } else {
                    for i in 0..<count {
                        let px = (X &+ ox[i]) >> 16, py = (Y &+ oy[i]) >> 16
                        guard px >= 0, py >= 0, px < w, py < h else { l &+= base; continue }
                        l &+= Int32(s.y[Int(py) * s.yRow + Int(px)])
                        let e = s.c + Int(py >> 1) * s.cRow + Int(px >> 1) * 2; cb &+= Int32(e[0]) - 128; cr &+= Int32(e[1]) - 128
                    }
                    let t = Int32(count); l = (l + t / 2) / t; cb = cb / t; cr = cr / t
                }
                let e = (l - base) * gain + 32768
                p[0] = byte(e + bu * cb); p[1] = byte(e - gu * cb - gv * cr); p[2] = byte(e + rv * cr); p[3] = 255
                p += 4; X = X &+ cx; Y = Y &+ dx
            }
        }
    }
}
