import Foundation
import CoreGraphics
import simd

/// มือหนึ่งข้างที่ระบบหาเจอในภาพหนึ่งภาพ
struct HandRaw {
    var points: [CGPoint]; let right: Bool?; let time: TimeInterval; var pose: Pose? = nil
    /// ระยะของฝ่ามือกับท่อนแขน (เมตร) ใช้แยกว่าเป็นมือเราหรือมือคนอื่น
    var far: Float? = nil, arm: Float? = nil
    /// ความมั่นใจของแต่ละข้อ 0–1 (ว่าง = ไม่รู้)
    var sure: [Float] = []
    /// จากตัวจับมือ AI: หมายเลขมือที่ตามอยู่ ระยะปลายนิ้วโป้งกับนิ้วชี้ในสามมิติ (เท่าของกระดูกฝ่ามือ) และกางมือแค่ไหน (1 = กางเต็ม)
    var id: Int? = nil, deep: CGFloat? = nil, spread: CGFloat? = nil
    /// มือคนนี้ใหญ่กว่าคนทั่วไปกี่เท่า (เรียนรู้จากเครื่องวัดระยะ) และภาพถูกขยายมากี่เท่าก่อนขึ้นจอ
    var scale: Float = 1, zoom: CGFloat = 1
    /// จุดบนท่อนแขนถัดจากข้อมือ หาจากสีผิวในภาพ (ว่าง = เดาว่าแขนต่อตรงจากมือ)
    var elbow: CGPoint? = nil
    /// ระยะที่อ่านไว้แล้ว (ก่อนจุดบนมือจะถูกเลื่อน)
    var gauge: (tip: Float, palm: Float, rough: Float)? = nil
    /// ระยะตามแกนกล้องของปลายนิ้วชี้กับฝ่ามือ (เมตร) อ่านจากรูปมือในภาพ
    func reach() -> (tip: Float, palm: Float, rough: Float)? {
        let p = pose ?? Pose(), f = p.fx * zoom; guard let r = HandReach.shared.read(points, mid: p.mid, fx: f) else { return nil }
        func flat(_ q: CGPoint) -> Float { let x = Float((q.x - p.mid.x) / f), y = Float((q.y - p.mid.y) / f); return scale / (1 + x * x + y * y).squareRoot() }
        let m = CGPoint(x: (points[0].x + points[9].x) / 2, y: (points[0].y + points[9].y) / 2); return (r.tip * flat(points[8]), r.palm * flat(m), r.rough * scale)
    }
    /// เห็นชัดพอจะเริ่มตามมือใหม่ไหม มือที่ตามอยู่แล้วเห็นไม่ชัดก็ยังตามต่อได้
    var clear: Bool { sure.count < 21 || sure.reduce(0, +) / 21 > 0.38 && sure[4] > 0.15 && sure[8] > 0.15 }
    static func size(_ p: [CGPoint]) -> CGFloat { max(1, max(hypot(p[0].x - p[9].x, p[0].y - p[9].y), hypot(p[5].x - p[17].x, p[5].y - p[17].y) * 1.5)) }
}

/// มือจริงในภาพกล้องเป็นแผ่นเรียบเอียงได้ในอวกาศ: 1/ระยะ ของแต่ละจุดในภาพ = c.x + c.y·ขวา + c.z·ล่าง (หน่วย tan รอบแกนสายตา)
/// ใช้วางภาพมือให้ตาสองข้างเห็นลึกตามจริง และให้ตำแหน่งนิ้วตรงกับที่ตาเห็น
struct Sheet {
    var c = SIMD3<Float>(1, 0, 0)
    func at(_ p: SIMD2<Float>) -> Float { c.x + c.y * p.x + c.z * p.y }
    /// ผ่านปลายนิ้วกับฝ่ามือ (ทิศจากกล้อง กับ 1/ระยะ) นิ้วที่ชี้ตรงออกไปจนซ้อนกับฝ่ามือในภาพ จะไม่ทำให้แผ่นเอียงจนเพี้ยน
    init(tip: SIMD2<Float>, _ a: Float, palm: SIMD2<Float>, _ b: Float) { let d = tip - palm, k = d * ((a - b) / (d.x * d.x + d.y * d.y + 0.006)); c = SIMD3(a - (k.x * tip.x + k.y * tip.y), k.x, k.y) }
    /// ทิศจากกล้อง -> ทิศจากตา เมื่อเลนส์กล้องเยื้องจากตา off เมตร
    func seen(_ u: SIMD2<Float>, _ off: SIMD2<Float>) -> SIMD2<Float> { u - off * at(u) }
    /// แผ่นเดียวกันในทิศที่ตามอง
    func eyed(_ off: SIMD2<Float>) -> Sheet { var s = self; s.c /= max(0.3, 1 - c.y * off.x - c.z * off.y); return s }
}

/// คัดเฉพาะมือของคนที่ถือเครื่องหรือใส่แว่นอยู่ ไม่เอามือคนที่ยืนข้างหน้า
/// มือเรา: อยู่ใกล้กล้องในระยะแขน และแขนทอดเข้าหาตัวเรา ส่วนมือคนอื่น: อยู่ไกลกว่า หรือแขนทอดไกลออกไป
struct OwnHands {
    private struct Track { var at: CGPoint, size: CGFloat, far: Float, time: Double, since: Double, seen = 1, strange = 0.0 }
    private var tracks: [Track] = [], depthAt = -9.0
    /// จำนวนมือในภาพที่ไม่นับ (ไว้แสดงในหน้าตั้งค่า)
    private(set) var ignored = 0
    static let near: Float = 0.72, keep: Float = 0.95

    mutating func pick(_ raws: [HandRaw], fx: CGFloat) -> [HandRaw] {
        guard let now = raws.first?.time else { ignored = 0; return [] }
        tracks.removeAll { now - $0.time > 0.6 }
        if raws.contains(where: { $0.far != nil }) { depthAt = now }
        func known(_ i: Int?) -> Bool { i.map { tracks[$0].seen >= 3 && tracks[$0].time - tracks[$0].since > 0.05 } ?? false }
        var good: [(raw: HandRaw, far: Float, size: CGFloat, old: Int?)] = []
        for r in raws {
            let p = r.points, size = HandRaw.size(p)
            // ระยะคิดจากสองทางที่ไม่เกี่ยวกัน: ขนาดมือในภาพ (แก้ตามมุมที่มือเอียง) และค่าความลึกที่ iPhone วัด
            let bySize = Float(fx) * HandLogic.length * exp(HandNet.shared.read(p).scale) / Float(size), far = r.far.map { ($0 + bySize) / 2 } ?? bySize
            let old = tracks.indices.filter { hypot(p[9].x - tracks[$0].at.x, p[9].y - tracks[$0].at.y) < max(size, tracks[$0].size) * 1.6 && abs(far - tracks[$0].far) < 0.3 }.min { hypot(p[9].x - tracks[$0].at.x, p[9].y - tracks[$0].at.y) < hypot(p[9].x - tracks[$1].at.x, p[9].y - tracks[$1].at.y) }
            // แขนไกลกว่าฝ่ามือ = คนอื่นยื่นมือมาทางเรา / แขนห้อยลงมาจากด้านบนของภาพ = ไม่ใช่แขนเรา
            let away = r.far.flatMap { f in r.arm.map { $0 - f > 0.12 } } ?? false, above = (p[0].y - p[9].y) / size < -0.45
            // มือใหม่ที่เฟรมนี้วัดระยะไม่ได้ ทั้งที่เครื่องวัดได้: รอเฟรมหน้าก่อน ยังไม่รับ
            let unsure = r.far == nil && now - depthAt < 1
            if let i = old, known(i) {
                let dt = min(0.1, now - tracks[i].time); tracks[i].strange = away ? tracks[i].strange + dt : max(0, tracks[i].strange - dt * 2)
                if far < OwnHands.keep, tracks[i].strange < 0.2 { good.append((r, far, size, i)) }
            } else if far < OwnHands.near, !away, !above, !unsure, r.clear { good.append((r, far, size, old)) }
            else if away, let i = old { tracks[i].far = 99 }
        }
        // มือที่ตามอยู่แล้วมาก่อน จากนั้นเอามือที่ใกล้กว่า คนหนึ่งมีมือซ้ายกับขวาอย่างละข้าง
        good.sort { known($0.old) != known($1.old) ? known($0.old) : $0.far < $1.far }
        var out: [HandRaw] = [], used = Set<Int>(), fresh: [Track] = []
        for g in good {
            if used.count + fresh.count >= 2 { break }
            if let i = g.old, used.contains(i) { continue }
            if !known(g.old), let s = g.raw.right, let f = out.first, f.right == s, let a = good.first, g.far > a.far + 0.12 { continue }
            let t = Track(at: g.raw.points[9], size: g.size, far: g.far, time: now, since: now)
            if let i = g.old { used.insert(i); let n = tracks[i]; tracks[i] = t; tracks[i].since = n.since; tracks[i].seen = n.seen + 1; tracks[i].strange = n.strange; out.append(g.raw) } else { fresh.append(t) }
        }
        tracks += fresh; ignored = raws.count - out.count - fresh.count
        return out
    }
}

/// อ่านท่ามือจากจุด 21 จุด: จีบ ปล่อย ลาก หงายฝ่ามือ
/// ตัวตัดสินคือ HandNet (โครงข่ายประสาทที่ฝึกจากมือคนใส่แว่น VR จริง) แล้วสะสมหลักฐานตามเวลา ภาพเดียวที่อ่านพลาดจึงไม่ทำให้กดเองหรือหลุดมือ
final class HandLogic {
    struct State {
        var raw: [CGPoint]; var points: [CGPoint]; var size: CGFloat; var near: CGFloat // 0–1 ใกล้จีบแค่ไหน
        var cursor: CGPoint; var pinch: CGPoint; var tip: CGPoint; var pointing: Bool; var palm: Bool; var menu: CGFloat; var time: TimeInterval
        /// ระยะตามแกนกล้องของปลายนิ้วชี้กับฝ่ามือในภาพนี้ (เมตร ยังไม่กรอง) ค่านี้หยาบแค่ไหน และนิ้วชี้เหยียดพอจะแตะไหม
        var tipZ: Float = 0.45, palmZ: Float = 0.4, rough: Float = 0; var reaching = false
        /// จุดบนท่อนแขน และความเร็วปลายนิ้วในห้อง (tan/วิ ขวาและล่างเป็นบวก)
        var elbow: CGPoint? = nil, flow = SIMD2<Float>(0, 0)
        /// จุดที่เลยข้อมือไปทางแขน k เท่าของฝ่ามือ
        func sleeve(_ k: CGFloat) -> CGPoint {
            let a = elbow.map { CGPoint(x: $0.x - raw[0].x, y: $0.y - raw[0].y) } ?? CGPoint(x: raw[0].x - raw[9].x, y: raw[0].y - raw[9].y), l = max(1, hypot(a.x, a.y)), n = max(hypot(raw[0].x - raw[9].x, raw[0].y - raw[9].y), size * 0.8) * k / l
            return CGPoint(x: points[0].x + a.x * n, y: points[0].y + a.y * n)
        }
        /// เวลาที่ถ่ายภาพ ท่ากล้องตอนนั้น ทิศของปลายนิ้วในห้อง และจุดจับสำหรับเลื่อน (คิดจากข้อนิ้ว จึงไม่ขยับเวลานิ้วหุบหรือคลาย)
        var stamp: TimeInterval = 0; var pose = Pose(); var tipRay = V3(0, 0, -1); var grip = CGPoint.zero
        /// นิ้วเหยียดออก (ใช้คู่กับหงายฝ่ามือ)
        var open = false
        /// ทิศที่มือเล็งในห้องจริง และระยะฝ่ามือจากกล้อง (เมตร)
        var aim = V3(0, 0, -1), far: Float = 0.4
        /// ความเร็วมือ (หน่วยมุม/วิ)
        var speed: CGFloat = 0
        /// คะแนนจีบของภาพนี้ (บวก = จีบ) และระยะนิ้วโป้งกับนิ้วชี้เทียบขนาดมือ ใช้ในหน้าฝึกใช้มือ
        var score: CGFloat = -6, gap: CGFloat = 1
    }
    /// ค่าที่จูนกับการเคลื่อนไหวมือจริง
    struct Tune { var floor: CGFloat = 3, top: CGFloat = 4, on: CGFloat = 1.8, off: CGFloat = -1.4, clip: CGFloat = 3.2, bias: CGFloat = 0, ready: CGFloat = -1.2, cool = 0.12, close: CGFloat = 1.2, part: CGFloat = 1, grip: CGFloat = 1.6, swift: CGFloat = 1.3, deep: CGFloat = 0.8, touch: CGFloat = 0.12 }
    static var tune = Tune()
    /// ข้อมือถึงโคนนิ้วกลาง (เมตร)
    static let length: Float = 0.092
    /// ชดเชยเฉพาะคน ได้จากหน้าฝึกใช้มือ
    static var personal: CGFloat = 0

    private(set) var state: State?
    private(set) var pinching = false
    /// ส่วนของภาพที่มองเห็นบนจอจริง
    var visible = CGRect.zero
    var onDown: (() -> Void)?, onUp: ((Bool) -> Void)?, onDrag: (() -> Void)?, onMenu: (() -> Void)?
    private var pts = [(Smooth, Smooth)](repeating: (Smooth(), Smooth()), count: 21), ax = Smooth(), ay = Smooth(), dx = Smooth(), dy = Smooth()
    private var last: TimeInterval = 0, seen = 0.0, proof: CGFloat = 0, palmT = 0.0, side: CGFloat = 0, ready = false, cool: TimeInterval = 0, menuAt: TimeInterval = 0, menuDone = false
    private var ext = SIMD4<Float>(), gapS: CGFloat = 1, first = true, gaps: [(t: Double, g: CGFloat)] = []
    private(set) var moved = false
    private(set) var origin = CGPoint.zero
    /// กำลังเลื่อนเนื้อหา: ใช้ข้อนิ้วเป็นหลัก เริ่มขยับไวกว่าการย้ายหน้าต่าง
    var fine = false
    private var tipX = Smooth(), tipY = Smooth(), gripX = Smooth(), gripY = Smooth(), gripStart = CGPoint.zero
    private var sizeFar: Float?, jumpAt = 0.0, openAt = 0.0

    func reset() {
        if pinching { pinching = false; onUp?(true) }
        state = nil; seen = 0; proof = 0; palmT = 0; side = 0; ready = false; menuAt = 0; menuDone = false; first = true; ext = SIMD4(); gapS = 1; gaps = []
        pts = [(Smooth, Smooth)](repeating: (Smooth(), Smooth()), count: 21); ax = Smooth(); ay = Smooth(); dx = Smooth(); dy = Smooth()
        tipX = Smooth(); tipY = Smooth(); gripX = Smooth(); gripY = Smooth(); sizeFar = nil; jumpAt = 0; openAt = 0; fine = false
    }
    /// now = นาฬิกาเดียวกับเวลาของภาพ เรียกหนึ่งครั้งต่อภาพ แม้ไม่เจอมือ
    func feed(_ r: HandRaw?, now: Double, view: CGSize, sens: CGFloat) {
        // มือหายไปชั่วครู่ (เบลอ หลุดขอบ มีอะไรบัง): ถ้ากำลังจีบหรือลากอยู่ให้รอนานขึ้น ของจะไม่หลุดมือ
        guard let r else { if let s = state, now - s.time > (pinching ? (moved ? 0.9 : 0.55) : 0.4) { reset() }; return }
        var p = r.points
        // ข้อที่มองไม่เห็นเลย: ใช้ท่าล่าสุดเทียบกับข้อก่อนหน้าแทน
        if r.sure.count == 21, let s = state { for i in 1..<21 where r.sure[i] < 0.04 { let a = i % 4 == 1 ? 0 : i - 1; p[i] = CGPoint(x: p[a].x + s.raw[i].x - s.raw[a].x, y: p[a].y + s.raw[i].y - s.raw[a].y) } }
        // จุดกระโดดไกลผิดธรรมชาติในเฟรมเดียว = จับผิดมือ ข้ามไปก่อน ถ้ายังอยู่ที่ใหม่จริงค่อยเริ่มนับใหม่
        if let s = state, r.time - s.stamp < 0.2, hypot(p[9].x - s.raw[9].x, p[9].y - s.raw[9].y) > s.size * (1.2 + 6 * CGFloat(max(0, r.time - s.stamp - 0.017))) { if jumpAt == 0 { jumpAt = now }; if now - jumpAt < 0.075 { return }; reset() }
        jumpAt = 0
        let dt = first ? 1 / 30 : CGFloat(min(0.2, max(0.008, r.time - last))); first = false; last = r.time; seen += Double(dt)
        let beat = min(2, dt * 30) // 1 = หนึ่งภาพที่ 30 ภาพ/วิ
        func mix(_ a: Float) -> Float { 1 - pow(1 - a, Float(beat)) }
        func D(_ a: Int, _ b: Int) -> CGFloat { hypot(p[a].x - p[b].x, p[a].y - p[b].y) }
        let size = HandRaw.size(p), gap = D(4, 8) / size, net = HandNet.shared.read(p), tune = HandLogic.tune
        ext += (net.ext - ext) * mix(0.5); gapS += (CGFloat(net.gap) - gapS) * CGFloat(mix(0.6))
        for i in 0..<21 { pts[i].0.step(p[i].x, dt, 4, 0.06); pts[i].1.step(p[i].y, dt, 4, 0.06) }

        // จีบ: คะแนนจากโครงข่าย เชื่อน้อยลงเมื่อเห็นปลายนิ้วไม่ชัด
        var z = CGFloat(net.pinch) + tune.bias + HandLogic.personal + (sens - 1) * 8
        // คนตั้งใจจีบ นิ้วจะหุบเข้าหากันเร็ว ส่วนมือที่พักอยู่เฉยๆ ระยะนิ้วแทบไม่เปลี่ยน ใช้เป็นหลักฐานเพิ่มทั้งตอนกดและตอนปล่อย
        gaps.append((r.time, CGFloat(net.gap))); gaps.removeAll { r.time - $0.t > 0.45 }
        var shutting: CGFloat = 0, loose = false // นิ้วเริ่มคลาย: หยุดลากไว้ก่อน ของจะไม่กระตุกตามข้อนิ้วตอนปล่อย
        if pinching { let low = gaps.map { $0.g }.min() ?? 0; loose = gapS - low > 0.09; z -= tune.part * max(0, min(1, (gapS - low - 0.1) / 0.2)) }
        else { let high = gaps.map { $0.g }.max() ?? 0; shutting = max(0, min(1, (high - gapS - 0.06) / 0.2)); let fall = high - min(gapS, CGFloat(net.gap)); z += tune.close * (max(0, min(1, (fall - 0.1) / 0.25)) - 0.4) + tune.swift * max(0, min(1, (fall - 0.3) / 0.3)) }
        // ตัวจับมือ AI บอกระยะนิ้วในสามมิติมาด้วย ใช้เป็นเสียงที่สอง
        if let d = r.deep { z += tune.deep * max(-1, min(1, (0.5 - d) / 0.3)) }
        // จีบค้างอยู่และปลายนิ้วยังทับกันในภาพ: ยังไม่ใช่การปล่อย แม้มุมมองจะทำให้อ่านท่าผิดไปบ้าง
        if pinching, (r.deep ?? 0) < 0.8 { z = max(z, -0.3 - max(0, gap - tune.touch) * 45) }
        z = min(z, (0.4 - gap) * 40) // ในภาพปลายนิ้วห่างกันชัดเจน ยังไงก็ไม่ใช่จีบ
        let sure = r.sure.count == 21 ? CGFloat(min(r.sure[4], r.sure[8])) : 1, w = max(0.35, min(1, sure / 0.4))
        // จีบค้างอยู่: เห็นนิ้วห่างกันชัดปล่อยทันที ถ้าก้ำกึ่งให้รอดูก่อน ของจะไม่หลุดมือ
        let wide = max(0, min(1, (gap - 0.24) / 0.18)), drop = pinching ? tune.grip + (4 - tune.grip) * wide : tune.clip
        proof = max(-tune.floor, min(tune.top + (pinching && moved ? 1 : 0), proof + max(-drop, min(tune.clip, z)) * beat * w))
        let near = pinching ? 1 : max(0, min(1, (0.62 - gapS) / 0.44)) * max(0, min(1, (z + 9) / 5))

        // จุดเล็ง: ตำแหน่งมือตามไว ส่วนทิศที่มือเอียงกรองหนักกว่า เพราะเป็นตัวที่สั่น ยิ่งใกล้จีบยิ่งหนืด จะได้ไม่ไถลหลุดปุ่ม
        func unit(_ a: Int, _ b: Int) -> CGPoint { let n = max(1, D(a, b)); return CGPoint(x: (p[a].x - p[b].x) / n, y: (p[a].y - p[b].y) / n) }
        let u = unit(9, 0), q = unit(5, 17), vx = u.x * 0.75 + q.x * 0.8, vy = u.y * 0.75 + q.y * 0.8, l = max(0.3, hypot(vx, vy)), box = visible.isEmpty ? CGRect(origin: .zero, size: view) : visible, reach = min(size * 0.98, max(130, box.height * 0.5))
        let hold = (1 - 0.88 * near * near) * (1 - 0.8 * shutting)
        dx.step(vx / l, dt, 0.8 * hold, 0.7 * hold); dy.step(vy / l, dt, 0.8 * hold, 0.7 * hold)
        let sx = p[5].x + dx.v * reach + (p[5].x - view.width / 2) * 0.4, sy = p[5].y + dy.v * reach + (p[5].y - (box.minY + box.height * 0.65)) * 0.4
        let cursor = CGPoint(x: min(view.width - 6, max(6, sx)), y: min(box.maxY - 6, max(box.minY + 6, sy)))
        // จุดที่ใช้เล็ง ชี้ และเลื่อน กรองในมุมของห้องจริง หัวขยับจึงไม่พาจุดไปด้วย
        let pose = r.pose ?? Pose(mid: CGPoint(x: view.width / 2, y: view.height / 2))
        // ปลายสุดของนิ้วอยู่เลยจุดที่ตัวจับมือบอกไปอีกราว 6 มม. ตามแนวนิ้ว
        let ca = pose.steady(cursor), ta = pose.steady(CGPoint(x: p[8].x + (p[8].x - p[7].x) * 0.25, y: p[8].y + (p[8].y - p[7].y) * 0.25)), ga = pose.steady(CGPoint(x: (p[5].x + p[9].x) / 2, y: (p[5].y + p[9].y) / 2))
        ax.step(ax.on ? Pose.wrap(ca.x, near: ax.v) : ca.x, dt, 1.2 * hold, 0.014 * hold); ay.step(ca.y, dt, 1.2 * hold, 0.014 * hold)
        tipX.step(tipX.on ? Pose.wrap(ta.x, near: tipX.v) : ta.x, dt, 2.4, 0.04); tipY.step(ta.y, dt, 2.4, 0.04)
        gripX.step(gripX.on ? Pose.wrap(ga.x, near: gripX.v) : ga.x, dt, 1.8, 0.03); gripY.step(ga.y, dt, 1.8, 0.03)

        // ระยะฝ่ามือสำหรับการหยิบและย้าย ส่วนปลายนิ้วส่งค่าดิบให้ตัวจับการแตะกรองเอง
        let deep3 = r.gauge ?? r.reach() ?? (tip: 0.45, palm: 0.4, rough: 0), far = min(1.2, max(0.12, r.id != nil ? r.far ?? deep3.palm : deep3.palm)), fs = sizeFar.map { $0 + (far - $0) * mix(0.25) } ?? far; sizeFar = fs

        // หงายฝ่ามือ: ซ้ายหรือขวาให้หลายภาพช่วยกันลงคะแนน ภาพเดียวที่อ่านสลับข้างจึงไม่มีผล
        if let k = r.right { side = max(-12, min(12, side + (k ? 1 : -1) * beat)) }
        let cr = ((p[5].x - p[0].x) * (p[17].y - p[0].y) - (p[5].y - p[0].y) * (p[17].x - p[0].x)) / (size * size)
        let facing = abs(side) > 1.5 && abs(cr) > 0.25 && (side > 0 ? cr < 0 : cr > 0)
        palmT = max(0, min(0.4, palmT + (facing ? 1 : -1) * Double(min(dt, 0.1))))
        let palm = !pinching && (state?.palm == true ? palmT > 0.1 : palmT > 0.29)
        let curled = D(12, 0) / size < 1.35 && D(16, 0) / size < 1.35
        let mx = (p[4].x + p[8].x) / 2, my = (p[4].y + p[8].y) / 2

        var s = State(raw: p, points: pts.map { CGPoint(x: $0.0.v + $0.0.s * 0.03, y: $0.1.v + $0.1.s * 0.03) }, size: size, near: near, cursor: cursor, pinch: CGPoint(x: mx, y: my), tip: CGPoint(x: pts[8].0.v, y: pts[8].1.v),
                      pointing: gapS > 0.36 && gap > 0.34 && (ext[0] > 0.4 && ext[1] < 0 && ext[2] < 0 || D(8, 0) / size > 1.5 && curled), palm: palm, menu: 0, time: now)
        s.reaching = ext[0] > 0 || D(8, 0) / size > 1.2; s.open = D(8, 0) / size > 1.45 && D(12, 0) / size > 1.5 && D(16, 0) / size > 1.4 || ext[0] > 1 && ext[1] > 1 && ext[2] > 1 || (r.spread ?? 0) > 0.95
        s.tipZ = deep3.tip; s.palmZ = deep3.palm; s.rough = deep3.rough; s.stamp = r.time; s.pose = pose; s.tipRay = Pose.ray(CGPoint(x: tipX.v, y: tipY.v)); s.grip = CGPoint(x: gripX.v, y: gripY.v)
        s.aim = Pose.ray(CGPoint(x: ax.v, y: ay.v)); s.far = fs; s.speed = hypot(gripX.s, gripY.s); s.elbow = r.elbow; s.flow = SIMD2(Float(tipX.s / Pose.k), Float(tipY.s / Pose.k)); s.score = z; s.gap = gapS
        defer { state = s }
        guard seen > 0.09 else { return }
        if proof < tune.ready { ready = true }
        if palm {
            if proof > tune.on, !menuDone { if menuAt == 0 { menuAt = now }; s.menu = CGFloat(min(1, (now - menuAt) / 0.55)); if s.menu >= 1 { menuDone = true; ready = false; cool = now; state = s; onMenu?() } }
            else if proof < tune.off { menuAt = 0; menuDone = false }
            return
        }
        menuAt = 0; if proof < tune.off { menuDone = false }
        if !pinching {
            if !menuDone, ready, proof > tune.on, now - cool > tune.cool { ready = false; pinching = true; moved = false; origin = s.pinch; gripStart = s.grip; fine = false; state = s; onDown?() }
        } else {
            state = s
            if !moved { moved = hypot(s.grip.x - gripStart.x, s.grip.y - gripStart.y) > (fine ? max(16, size * 0.17) : max(30, size * 0.34)) }
            if moved, !loose { onDrag?() }
            // กำลังลากของอยู่ ต้องเห็นว่าปล่อยจริงต่อเนื่องอีกนิด ภาพสะดุดแวบเดียวของจะไม่ร่วง
            if proof < max(0.4 - tune.floor, moved ? tune.off - 0.6 : tune.off) { if openAt == 0 { openAt = now }; if !moved || now - openAt > 0.06 { pinching = false; openAt = 0; cool = now; onUp?(moved) } } else { openAt = 0 }
        }
    }
}

extension HandLogic {
    enum Shape { case open, palm, point, pinch }
    /// มือตัวอย่างสำหรับภาพประกอบ: ฝ่ามือหงาย นิ้วชี้ชี้ออก หรือกำลังจีบ
    static func pose(_ at: CGPoint, _ size: CGFloat, _ shape: Shape, left: Bool = false, now: Double = ProcessInfo.processInfo.systemUptime) -> State {
        var o: [(CGFloat, CGFloat)] = [(0.18, 1), (-0.2, 0.8), (-0.42, 0.55), (-0.55, 0.3), (-0.68, 0.1), (-0.24, 0.06), (-0.38, -0.2), (-0.45, -0.38), (-0.5, -0.52), (0, 0), (-0.03, -0.36), (-0.05, -0.56), (-0.06, -0.72), (0.2, 0.04), (0.2, -0.28), (0.2, -0.46), (0.2, -0.6), (0.38, 0.14), (0.42, -0.08), (0.44, -0.22), (0.46, -0.34)]
        if shape == .point { for (i, v) in [(3, (-0.36, 0.34)), (4, (-0.2, 0.24)), (10, (-0.05, -0.16)), (11, (-0.02, 0.1)), (12, (0.0, 0.26)), (14, (0.18, -0.1)), (15, (0.18, 0.14)), (16, (0.18, 0.28)), (18, (0.38, 0.02)), (19, (0.34, 0.2)), (20, (0.32, 0.32))] as [(Int, (CGFloat, CGFloat))] { o[i] = v } }
        if shape == .pinch { for (i, v) in [(2, (-0.42, 0.45)), (3, (-0.56, 0.12)), (4, (-0.6, -0.12)), (6, (-0.42, -0.2)), (7, (-0.58, -0.24)), (8, (-0.63, -0.16))] as [(Int, (CGFloat, CGFloat))] { o[i] = v } }
        let p = o.map { CGPoint(x: at.x + (left ? -1 : 1) * $0.0 * size, y: at.y + $0.1 * size) }
        var s = State(raw: p, points: p, size: size, near: shape == .pinch ? 1 : 0, cursor: p[8], pinch: CGPoint(x: (p[4].x + p[8].x) / 2, y: (p[4].y + p[8].y) / 2), tip: p[8], pointing: shape == .point, palm: shape == .palm, menu: 0, time: now)
        s.open = shape == .open || shape == .palm; return s
    }
}

/// จับคู่มือที่เห็นในภาพกับตัวติดตามซ้าย/ขวา ให้แต่ละมืออยู่กับตัวเดิมตลอด
enum HandPair {
    static func assign(_ raws: [HandRaw], to last: [HandLogic.State?]) -> [HandRaw?] {
        func far(_ r: HandRaw, _ i: Int) -> CGFloat { guard let s = last[i] else { return .greatestFiniteMagnitude }; return hypot(r.points[9].x - s.raw[9].x, r.points[9].y - s.raw[9].y) / max(1, s.size) }
        guard let a = raws.first else { return [nil, nil] }
        guard raws.count > 1 else {
            let d0 = far(a, 0), d1 = far(a, 1)
            var i = a.right == false ? 0 : 1
            if min(d0, d1) < 2.4 { i = d0 < d1 ? 0 : 1 } else if last[0] != nil, last[1] == nil { i = 1 } else if last[1] != nil, last[0] == nil { i = 0 }
            return i == 0 ? [a, nil] : [nil, a]
        }
        let b = raws[1], keep: Bool // true = a อยู่ช่อง 0
        if last[0] != nil, last[1] != nil { keep = far(a, 0) + far(b, 1) <= far(b, 0) + far(a, 1) }
        else if last[0] != nil { keep = far(a, 0) <= far(b, 0) }
        else if last[1] != nil { keep = far(b, 1) <= far(a, 1) }
        else if let r = a.right, r != b.right { keep = !r }
        else { keep = a.points[9].x < b.points[9].x }
        return keep ? [a, b] : [b, a]
    }
}

/// ปุ่มบนฝ่ามือ: หงายมือเข้าหาตัวแล้วปุ่มขึ้น ใช้นิ้วชี้ของอีกมือแตะ หรือหงายค้างไว้ถ้ามีมือเดียว
final class PalmMenu {
    struct Button { var id: String, icon: String, at: CGPoint, r: CGFloat, hot: CGFloat = 0, ring: CGFloat = 0 }
    private(set) var buttons: [Button] = []
    private(set) var alpha: CGFloat = 0
    /// มือที่หงายอยู่ และมือที่กำลังเอื้อมมาแตะ
    private(set) var host: Int?, busy: Int?
    private var seen = 0.0, last = 0.0, count: [String: Double] = [:], armed: Set<String> = [], hold = 0.0, held = false, alone = 0.0
    static let holdTime = 1.1

    func reset() { buttons = []; alpha = 0; host = nil; busy = nil; hold = 0; held = false; count = [:] }
    /// เรียกหนึ่งครั้งต่อภาพมือ คืนชื่อปุ่มที่ถูกกด
    func step(_ hands: [HandLogic.State?], now: Double, canHold: Bool) -> String? {
        let dt = min(0.1, max(0, now - last)); last = now
        if host == nil, let i = hands.indices.first(where: { hands[$0]?.palm == true && hands[$0]?.open == true }) { host = i; seen = now; armed = []; count = [:]; alone = now }
        guard let i = host else { fade(-dt); busy = nil; hold = 0; held = false; return nil }
        let me = hands[i], other = hands[1 - i]
        if let me, me.palm { layout(me); seen = now }
        // อีกมือบังอยู่ ระบบอาจมองไม่เห็นฝ่ามือชั่วครู่ ให้ปุ่มอยู่ที่เดิมก่อน
        let size = buttons.first.map { $0.r / 0.15 } ?? 100, mid = buttons.first?.at ?? .zero
        let near = other.map { hypot($0.points[8].x - mid.x, $0.points[8].y - mid.y) < size * 1.5 } ?? false
        busy = near ? 1 - i : nil
        if now - seen > (near ? 1.5 : 0.35) { host = nil; return nil }
        fade(dt)
        if let o = other, near {
            hold = 0; alone = now
            for k in buttons.indices {
                let b = buttons[k], on = hypot(o.points[8].x - b.at.x, o.points[8].y - b.at.y) < b.r * 1.35, n = on ? (count[b.id] ?? 0) + dt : 0
                if !on { armed.insert(b.id) }
                count[b.id] = n; buttons[k].hot = on ? 1 : 0; buttons[k].ring = 0
                if n > 0.115, armed.contains(b.id) { armed.remove(b.id); held = true; return b.id }
            }
            return nil
        }
        for k in buttons.indices { buttons[k].hot = 0; buttons[k].ring = 0 }
        if other != nil { alone = now }
        // มีมือเดียว (อีกมือถือเครื่อง): หงายค้างไว้ = เปิดหน้าแอป
        if canHold, !held, me?.palm == true, now - alone > 0.3 {
            hold += dt; if let k = buttons.firstIndex(where: { $0.id == "apps" }) { buttons[k].ring = CGFloat(min(1, hold / PalmMenu.holdTime)) }
            if hold >= PalmMenu.holdTime { held = true; hold = 0; return "apps" }
        }
        return nil
    }
    private func fade(_ d: Double) { alpha = max(0, min(1, alpha + CGFloat(d) * 6)); if alpha == 0 { buttons = [] } }
    private func layout(_ h: HandLogic.State) {
        let p = h.points, z = h.size, n = max(1, hypot(p[5].x - p[17].x, p[5].y - p[17].y)), u = CGPoint(x: (p[5].x - p[17].x) / n, y: (p[5].y - p[17].y) / n)
        func along(_ k: CGFloat, _ side: CGFloat) -> CGPoint { CGPoint(x: p[0].x + (p[9].x - p[0].x) * k + u.x * z * side, y: p[0].y + (p[9].y - p[0].y) * k + u.y * z * side) }
        let m = CGPoint(x: (p[4].x + p[8].x) / 2, y: (p[4].y + p[8].y) / 2)
        let at = [along(0.68, 0.10), along(0.34, -0.13), CGPoint(x: m.x + (m.x - p[9].x) * 0.2, y: m.y + (m.y - p[9].y) * 0.2)]
        let old = buttons
        buttons = [("apps", "circle.hexagongrid.fill"), ("windows", "rectangle.on.rectangle"), ("menu", "line.3.horizontal")].enumerated().map { k, b in
            Button(id: b.0, icon: b.1, at: at[k], r: z * 0.15, hot: old.count == 3 ? old[k].hot : 0, ring: old.count == 3 ? old[k].ring : 0)
        }
    }
}
