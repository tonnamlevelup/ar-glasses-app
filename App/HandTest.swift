#if targetEnvironment(simulator) || LOCAL
import Foundation
import CoreGraphics
import simd
import QuartzCore

/// ตรวจตรรกะการจีบด้วยมือจำลอง (รันเฉพาะในตัวจำลอง)
extension HandLogic {
    static func sample(_ v: CGSize) -> State {
        let o: [(CGFloat, CGFloat)] = [(0.18, 1), (-0.2, 0.8), (-0.42, 0.55), (-0.55, 0.3), (-0.68, 0.1), (-0.24, 0.06), (-0.38, -0.2), (-0.45, -0.38), (-0.5, -0.52), (0, 0), (-0.03, -0.36), (-0.05, -0.56), (-0.06, -0.72), (0.2, 0.04), (0.2, -0.28), (0.2, -0.46), (0.2, -0.6), (0.38, 0.14), (0.42, -0.08), (0.44, -0.22), (0.46, -0.34)]
        let p = o.map { CGPoint(x: v.width * 0.6 + $0.0 * 110, y: v.height * 0.72 + $0.1 * 110) }
        return State(raw: p, points: p, size: 110, near: 0.4, cursor: p[8], pinch: p[4], tip: p[8], pointing: false, palm: false, menu: 0, time: 0)
    }
    /// มือสองข้างสลับที่กันในรายการได้ทุกเฟรม ตัวติดตามต้องไม่สลับตาม และปุ่มบนฝ่ามือต้องกดได้ครั้งเดียวต่อการแตะ
    static func pairTest() -> String {
        var last: [State?] = [nil, nil], bad = 0
        for i in 0..<80 {
            let x = CGFloat(i) * 4, l = pose(CGPoint(x: 200 + x, y: 300), 100, .open, left: true), r = pose(CGPoint(x: 700 - x * 0.6, y: 320), 100, .open)
            let a = HandRaw(points: l.points, right: Bool.random() ? false : nil, time: 0), b = HandRaw(points: r.points, right: true, time: 0)
            var list = Bool.random() ? [a, b] : [b, a]; if i > 5, i % 7 == 0 { list.removeLast() }
            let got = HandPair.assign(list, to: last)
            for (k, w) in [l, r].enumerated() { if let g = got[k] { if g.points[9] != w.points[9] { bad += 1 }; last[k] = w } }
        }
        let m = PalmMenu(), host = pose(CGPoint(x: 300, y: 300), 120, .palm); var fired: [String] = [], t = 1000.0
        func run(_ n: Int, _ other: State?, _ me: State? = nil, hold: Bool = false) { for _ in 0..<n { t += 1 / 30; if let f = m.step([me ?? host, other], now: t, canHold: hold) { fired.append(f) } } }
        func finger(_ p: CGPoint) -> State { var s = pose(p, 120, .point); let d = CGPoint(x: p.x - s.points[8].x, y: p.y - s.points[8].y); s.points = s.points.map { CGPoint(x: $0.x + d.x, y: $0.y + d.y) }; return s }
        run(10, nil); let at = m.buttons.map { $0.at }
        if at.count == 3 { run(6, finger(CGPoint(x: at[0].x + 90, y: at[0].y))); run(20, finger(at[0])); run(6, finger(CGPoint(x: at[1].x + 90, y: at[1].y))); run(10, finger(at[1])) }
        let tapped = fired; m.reset(); fired = []; run(50, nil, hold: true)
        return "\(bad == 0 ? "ผ่าน" : "ไม่ผ่าน") แยกสองมือ (สลับ \(bad)) · \(tapped == ["apps", "windows"] && fired == ["apps"] ? "ผ่าน" : "ไม่ผ่าน") ปุ่มฝ่ามือ แตะ \(tapped) ค้าง \(fired)"
    }
    /// คนอื่นอยู่ในภาพด้วย: ต้องได้เฉพาะมือเรา
    static func ownTest() -> String {
        let fx: CGFloat = 700; var log: [String] = [], time = 50.0
        func hand(_ x: CGFloat, _ y: CGFloat, _ far: CGFloat, left: Bool, depth: Bool, arm: CGFloat, down: Bool = false) -> HandRaw {
            let s = pose(CGPoint(x: x, y: y), fx * 0.092 / far, .open, left: left)
            let p = s.points.map { CGPoint(x: $0.x + noise(1.5), y: (down ? 2 * y - $0.y : $0.y) + noise(1.5)) }
            return HandRaw(points: p, right: Int.random(in: 0..<20) == 0 ? nil : !left, time: time, far: depth && Int.random(in: 0..<12) > 0 ? Float(far + noise(0.03)) : nil, arm: depth && CGFloat.random(in: 0...1) > (arm < -0.05 ? 0.5 : 0.05) ? Float(far + arm + noise(0.02)) : nil) // แขนเรามักหลุดขอบภาพ
        }
        /// scene คืน (มือเรา, มือคนอื่น) ของเฟรมที่ i
        func run(_ name: String, _ scene: (Int, Bool) -> ([HandRaw], [HandRaw])) {
            var miss = 0, wrong = 0, total = 0
            for depth in [true, false] {
                var f = OwnHands()
                for i in 0..<150 {
                    time += 1 / 30; let (mine, others) = scene(i, depth), got = f.pick((mine + others).shuffled(), fx: fx)
                    wrong += got.filter { g in others.contains { $0.points[0] == g.points[0] } }.count
                    if i > 5 { total += mine.count; miss += mine.count - got.filter { g in mine.contains { $0.points[0] == g.points[0] } }.count }
                }
                time += 2
            }
            log.append("\(wrong <= 2 && miss * 50 <= total ? "ผ่าน" : "ไม่ผ่าน") \(name) (มือคนอื่นหลุดมา \(wrong) มือเราหาย \(miss)/\(total))")
        }
        run("คนยืนข้างหน้า") { i, d in
            let k = CGFloat(sin(Double(i) * 0.08)); return ([hand(300 + k * 40, 380, 0.42, left: true, depth: d, arm: -0.08), hand(560, 360 + k * 50, 0.5, left: false, depth: d, arm: -0.1)], [hand(420 + k * 60, 260, 1.1, left: true, depth: d, arm: 0.02), hand(500, 300, 1.4, left: false, depth: d, arm: 0)])
        }
        run("มีแต่มือคนอื่น") { i, d in ([], [hand(400 + CGFloat(i), 300, 0.95, left: false, depth: d, arm: 0.05), hand(600, 280, 1.6, left: true, depth: d, arm: 0, down: true)]) }
        run("เราเหยียดแขนสุด") { i, d in ([hand(440, 360, min(0.8, 0.45 + CGFloat(i) * 0.005), left: false, depth: d, arm: -0.12)], [hand(300, 250, 1.2, left: true, depth: d, arm: 0)]) }
        run("คนอื่นยื่นมือมาใกล้") { i, d in ([hand(560, 380, 0.45, left: false, depth: d, arm: -0.1)], d ? [hand(300, 250, max(0.55, 1.2 - CGFloat(i) * 0.01), left: true, depth: d, arm: 0.25)] : []) }
        return log.joined(separator: " · ")
    }
    static func selfTest() -> String {
        // ท่าเฉลี่ยจากมือจริงหน้ากล้อง (ชุดข้อมูลสาธารณะ Apache 2.0)
        let open: [(CGFloat, CGFloat)] = [(0.10, 0.77), (-0.22, 0.62), (-0.43, 0.40), (-0.60, 0.17), (-0.76, 0.05), (-0.23, 0.02), (-0.33, -0.40), (-0.36, -0.64), (-0.37, -0.83), (0.00, 0.00), (0.02, -0.48), (0.05, -0.77), (0.07, -0.97), (0.23, 0.06), (0.34, -0.35), (0.41, -0.62), (0.45, -0.82), (0.42, 0.18), (0.58, -0.12), (0.66, -0.29), (0.73, -0.43)]
        let pinch: [(CGFloat, CGFloat)] = [(0.09, 1.00), (-0.31, 0.82), (-0.59, 0.59), (-0.81, 0.36), (-0.79, 0.11), (-0.19, 0.13), (-0.43, -0.17), (-0.64, -0.11), (-0.74, 0.06), (0.00, 0.00), (-0.12, -0.41), (-0.26, -0.69), (-0.38, -0.90), (0.19, -0.02), (0.21, -0.43), (0.16, -0.71), (0.10, -0.94), (0.36, 0.05), (0.47, -0.28), (0.50, -0.53), (0.49, -0.75)]
        let fist: [(CGFloat, CGFloat)] = [(0.10, 0.81), (-0.19, 0.59), (-0.37, 0.25), (-0.40, -0.09), (-0.33, -0.34), (-0.21, -0.05), (-0.20, -0.30), (-0.21, -0.03), (-0.22, 0.05), (0.00, 0.00), (0.02, -0.22), (-0.04, 0.14), (-0.05, 0.11), (0.21, 0.08), (0.23, -0.08), (0.13, 0.24), (0.12, 0.22), (0.42, 0.17), (0.41, 0.04), (0.31, 0.26), (0.29, 0.27)]
        let point: [(CGFloat, CGFloat)] = [(0.10, 0.85), (-0.12, 0.71), (-0.25, 0.47), (-0.19, 0.26), (-0.04, 0.08), (-0.23, -0.01), (-0.29, -0.37), (-0.28, -0.61), (-0.25, -0.83), (0.00, 0.00), (0.08, -0.06), (0.04, 0.26), (-0.01, 0.41), (0.22, 0.08), (0.28, 0.09), (0.19, 0.37), (0.12, 0.48), (0.40, 0.19), (0.44, 0.18), (0.34, 0.39), (0.25, 0.47)]
        let view = CGSize(width: 874, height: 402); var log: [String] = []; var time = 100.0
        func run(_ name: String, _ want: String, _ steps: [([(CGFloat, CGFloat)], CGPoint, Bool, Int)]) {
            let h = HandLogic(); var ev = ""
            h.onDown = { ev += "D" }; h.onUp = { ev += $0 ? "M" : "U" }; h.onDrag = { if !ev.hasSuffix("d") { ev += "d" } }; h.onMenu = { ev += "H" }
            for (pose, at, mirror, n) in steps { for _ in 0..<n {
                time += 1 / 30; let j = { CGFloat.random(in: -2...2) }
                let p = pose.map { CGPoint(x: at.x + (mirror ? -1 : 1) * $0.0 * 100 + j(), y: at.y + $0.1 * 100 + j()) }
                h.feed(HandRaw(points: p, right: true, time: time), now: time, view: view, sens: 1)
            } }
            log.append("\(ev == want ? "ผ่าน" : "ไม่ผ่าน(" + ev + ")") \(name)")
        }
        let a = CGPoint(x: 400, y: 220), b = CGPoint(x: 520, y: 200)
        run("จีบ", "DU", [(open, a, false, 25), (pinch, a, false, 12), (open, a, false, 12)])
        run("กำมือ", "", [(open, a, false, 25), (fist, a, false, 25), (open, a, false, 10), (fist, a, false, 20)])
        run("ลาก", "DdM", [(open, a, false, 25), (pinch, a, false, 10), (pinch, b, false, 12), (open, b, false, 10)])
        run("ฝ่ามือเปิดเมนู", "H", [(open, a, true, 25), (pinch, a, true, 60), (open, a, true, 10)])
        run("เข้ามาแบบจีบอยู่แล้ว", "", [(pinch, a, false, 25)])
        run("ชี้นิ้ว", "", [(open, a, false, 20), (point, a, false, 30), (fist, a, false, 10), (point, b, false, 20)])
        let p = HandLogic(); for i in 0..<20 { p.feed(HandRaw(points: point.map { CGPoint(x: 400 + $0.0 * 120, y: 220 + $0.1 * 120) }, right: true, time: 50 + Double(i) / 30), now: 50 + Double(i) / 30, view: view, sens: 1) }
        log.append("\(p.state?.pointing == true && !p.pinching ? "ผ่าน" : "ไม่ผ่าน") รู้ว่ากำลังชี้")
        log.append(aimTest()); log.append(tapTests()); log.append(coachTest(open, pinch, fist)); log.append(coachTest(sideOpen, sidePinch, fist))
        log.append(typeTest(open)); log.append(typeTest(open, hz: 60)); log.append(touchTest(hz: 30)); log.append(touchTest(hz: 60)); log.append(scrollTest(open, pinch)); log.append(pairTest()); log.append(ownTest())
        return log.joined(separator: " · ")
    }
    /// เล็งปุ่ม A อยู่ พอหุบนิ้วจุดเล็งไถลไปโดนปุ่ม B ต้องยังได้ปุ่ม A ส่วนถ้าย้ายไปเล็ง B จริงต้องได้ B
    static func aimTest() -> String {
        func run(_ f: (Double) -> (String, CGFloat)) -> String { var a = AimTrail(); for i in 0..<60 { let t = Double(i) / 60, x = f(t); a.add(t, x.0, CGPoint(x: 5, y: 5), near: x.1) }; return a.pick(59 / 60)?.id ?? "-" }
        let slip = run { t in t < 0.84 ? ("A", 0.1) : t < 0.9 ? ("A", 0.6) : ("B", 0.9) }, off = run { t in t < 0.88 ? ("A", 0.2) : ("", 0.9) }
        let move = run { t in t < 0.6 ? ("A", 0.1) : t < 0.88 ? ("B", 0.1) : ("B", 0.9) }, pass = run { t in t < 0.72 ? ("", 0.1) : t < 0.745 ? ("A", 0.1) : ("", 0.5) }
        // จ่อนิ้วที่แป้นแล้วจีบ: คนที่พักมือแบบนิ้วเกือบชิดกัน (0.45) ย้ายจากปุ่มก่อนหน้ามาปุ่มใหม่ แล้วหุบช้าๆ จนปลายนิ้วไถล
        var poke = Poke(); for i in 0..<66 { let t = Double(i) / 60, x = t < 0.3 ? 0 : t < 0.55 ? (t - 0.3) * 400 : t < 0.8 ? 100 : 100 + (t - 0.8) * 90; poke.add(t, CGPoint(x: x, y: 0), near: t < 0.8 ? 0.45 + CGFloat(i % 3) * 0.02 : min(1, 0.45 + CGFloat(t - 0.8) * 2)) }
        let tip = poke.beforePinch()?.x ?? 0
        return "\(abs(tip - 100) < 8 && slip == "A" && off == "A" && move == "B" && pass == "-" ? "ผ่าน" : "ไม่ผ่าน") จำปุ่มที่เล็ง (ไถล \(slip) หลุด \(off) ย้าย \(move) ผ่านแวบ \(pass) ปลายนิ้ว \(Int(tip)))"
    }
    /// พิมพ์ด้วยการเล็งแล้วจีบบนปุ่มกว้าง 3.5 ซม. ห่าง 60 ซม. มือหมุนตามธรรมชาติตอนหุบนิ้ว หุบช้าบ้างเร็วบ้าง ต้องได้ปุ่มที่เล็งไว้
    static func tapTest(hz: Int, slow: Double, count: Int = 120) -> (ok: Int, wrong: Int, none: Int) {
        let h = HandLogic(), view = CGSize(width: 874, height: 655), dt = 1 / Double(hz); var trail = AimTrail(), t = 10.0, got: [String] = [], at = CGPoint(x: 420, y: 420), size: CGFloat = 130
        let kw: CGFloat = 47, kh: CGFloat = 61 // หน่วยมุม 800 ต่อเรเดียน
        func key(_ a: V3) -> (String, CGPoint) { let x = CGFloat(atan2(a.x, -a.z)) * 800, y = -CGFloat(asin(a.y)) * 800; return ("\(Int((x / kw).rounded())),\(Int((y / kh).rounded()))", CGPoint(x: x, y: y)) }
        h.onDown = { got.append(trail.pick(t)?.id ?? "-") }
        func step(_ k: CGFloat, _ tremor: CGFloat = 0.7) {
            t += dt; var p: [CGPoint] = []
            for (a, b) in zip(sideOpen, sidePinch) { let x: CGFloat = a.0 + (b.0 - a.0) * k, y: CGFloat = a.1 + (b.1 - a.1) * k; p.append(CGPoint(x: at.x + x * size + noise(tremor), y: at.y + y * size + noise(tremor))) }
            var r = HandRaw(points: p, right: true, time: t); r.id = 1; r.far = 0.45; h.feed(r, now: t, view: view, sens: 1)
            if let s = h.state, !h.pinching { let q = key(s.aim); trail.add(t, q.0, q.1, near: s.near) }
        }
        for _ in 0..<hz { step(0) }
        var ok = 0, wrong = 0, none = 0
        for i in 0..<count {
            size = 105 + CGFloat(i % 5) * 14; let col = Int.random(in: -4...4), row = Int.random(in: -1...1), goal = CGPoint(x: CGFloat(col) * kw + noise(4), y: CGFloat(row) * kh + noise(5)); var calm = 0
            for _ in 0..<(hz * 3) where calm < hz / 10 { step(0); guard let s = h.state else { continue }; let a = key(s.aim).1, ex = goal.x - a.x, ey = goal.y - a.y; calm = hypot(ex, ey) < 13 ? calm + 1 : 0; let g = min(1, dt * 9); at.x += max(-700 * dt, min(700 * dt, ex * g)); at.y += max(-700 * dt, min(700 * dt, ey * g)) }
            got = []; let n = max(2, Int(slow * Double(hz)))
            for k in 1...n { step(CGFloat(k) / CGFloat(n)) }; for _ in 0..<(hz / 8) { step(1) }
            let m = max(2, hz / 8); for k in 1...m { step(1 - CGFloat(k) / CGFloat(m)) }; for _ in 0..<(hz / 5) { step(0) }
            if got.isEmpty { none += 1 } else { if got[0] == "\(col),\(row)" { ok += 1 } else { wrong += 1 }; if got.count > 1 { wrong += 1 } }
        }
        return (ok, wrong, none)
    }
    static func tapTests() -> String {
        var all = (0, 0, 0), text: [String] = []
        for (hz, slow) in [(30, 0.12), (60, 0.12), (60, 0.25), (60, 0.5), (10, 0.7)] { let r = tapTest(hz: hz, slow: slow); all = (all.0 + r.ok, all.1 + r.wrong, all.2 + r.none); text.append("\(Int(slow * 1000))ms@\(hz) \(r.ok)/120") }
        return "\(all.0 >= 588 ? "ผ่าน" : "ไม่ผ่าน") เล็งแล้วจีบปุ่มเล็ก \(all.0)/600 ผิด \(all.1) ไม่ติด \(all.2) (\(text.joined(separator: " ")))"
    }
    // ท่ามือมุมมองจากกล้องที่หัว: กาง และจีบ (ข้อมือหมุนตามไปด้วยราว 20 องศา)
    static let sideOpen: [(CGFloat, CGFloat)] = [(0.365, 0.931), (-0.123, 0.828), (-0.484, 0.599), (-0.770, 0.451), (-1.010, 0.360), (-0.186, -0.002), (-0.517, -0.206), (-0.748, -0.186), (-0.890, -0.093), (0.000, 0.000), (-0.309, -0.255), (-0.542, -0.229), (-0.705, -0.151), (0.105, 0.075), (-0.128, -0.140), (-0.342, -0.168), (-0.495, -0.104), (0.164, 0.153), (-0.036, -0.022), (-0.193, -0.072), (-0.318, -0.054)]
    static let sidePinch: [(CGFloat, CGFloat)] = [(-0.014, 1.000), (-0.474, 0.792), (-0.650, 0.465), (-0.766, 0.217), (-0.827, 0.060), (-0.162, -0.032), (-0.510, -0.185), (-0.746, -0.088), (-0.843, 0.045), (0.000, 0.000), (-0.343, -0.215), (-0.587, -0.136), (-0.740, -0.023), (0.047, 0.073), (-0.226, -0.146), (-0.461, -0.103), (-0.600, -0.004), (0.062, 0.131), (-0.158, -0.043), (-0.332, -0.048), (-0.463, -0.001)]
    /// หน้าฝึกใช้มือ: ต้องเดินครบทุกขั้น นับเฉพาะการจีบ ไม่นับการกำ และคนที่คะแนนต่ำได้แต้มต่อ
    static func coachTest(_ open: [(CGFloat, CGFloat)], _ pinch: [(CGFloat, CGFloat)], _ fist: [(CGFloat, CGFloat)]) -> String {
        let h = HandLogic(), view = CGSize(width: 874, height: 655); var c = Coach(now: 10), t = 10.0
        func go(_ s: [(CGFloat, CGFloat)], _ n: Int) { for _ in 0..<n { t += 1 / 30; h.feed(HandRaw(points: s.map { CGPoint(x: 430 + $0.0 * 120 + noise(0.8), y: 330 + $0.1 * 120 + noise(0.8)) }, right: true, time: t), now: t, view: view, sens: 1); _ = c.hand(h.state, pinching: h.pinching, palm: false, t) } }
        go(open, 25); let z = c.step; c.popped(t); let w = c.count; for _ in 0..<Coach.pokes { c.popped(t, finger: true) }; let a = c.step; go(fist, 12); go(open, 12); let b = c.count; for _ in 0..<3 { go(pinch, 8); go(open, 12) }
        let d = c.step; for _ in 0..<Coach.pops { c.popped(t) }; c.moved(t); for _ in 0..<25 { t += 1 / 30; _ = c.hand(nil, pinching: false, palm: true, t) }; let e = c.count; c.pressedPalm(t)
        return "\(z == .touch && w == 0 && a == .pinch && b == 0 && d == .pop && e == 1 && c.step == .done && Coach.tune([0.5, 1, 0.2]) > 1.5 && Coach.tune([5, 4, 6]) == 0 ? "ผ่าน" : "ไม่ผ่าน") ฝึกใช้มือ (\(a) \(b) \(d) \(e) \(c.step))"
    }
    private static func noise(_ s: CGFloat) -> CGFloat { (CGFloat.random(in: -1...1) + .random(in: -1...1) + .random(in: -1...1)) * s }
    /// พิมพ์แป้นที่ห่าง 42 ซม. 200 ครั้ง ปุ่มกว้าง 2.5 ซม. ทั้งสาย: จุดบนมือที่สั่น -> ตรรกะมือ -> ระยะจากรูปมือ -> การแตะ ขณะหัวส่ายตลอด ต้องได้ปุ่มถูกครั้งละหนึ่งตัว
    static func typeTest(_ open: [(CGFloat, CGFloat)], hz: Int = 30) -> String {
        let h = HandLogic(), view = CGSize(width: 874, height: 655), fx: CGFloat = 700, wall: Float = 0.42, unit: Float = 0.0004, pitch: CGFloat = 25
        var touch = Touch(), time = 200.0, right = 0, wrong = 0, extra = 0, x: CGFloat = 0, size3: Float = 1, seen: [Float] = []
        func frame(_ x: CGFloat, _ gap: Float, learn: Bool = false) -> Touch.Event? { // x = มิลลิเมตรบนแป้น
            time += 1 / Double(hz); let yaw = Float(sin(time * 1.3) * 0.06), q = simd_quatf(angle: yaw, axis: V3(0, 1, 0))
            let pose = Pose(eye: V3(0, 0, 0), right: q.act(V3(1, 0, 0)), up: V3(0, 1, 0), fwd: q.act(V3(0, 0, -1)), fx: fx, mid: CGPoint(x: view.width / 2, y: view.height / 2))
            let v = V3(Float(x) / 1000, -0.07, -wall), t = simd_normalize(v) * (simd_length(v) - gap), r = simd_dot(t, pose.right), f = simd_dot(t, pose.fwd), size = fx * 0.092 / CGFloat(f)
            let tx: CGFloat = view.width / 2 + CGFloat(r / f) * fx, ty: CGFloat = view.height / 2 - CGFloat(t.y / f) * fx, o = CGPoint(x: tx - open[8].0 * size, y: ty - open[8].1 * size)
            var p: [CGPoint] = []
            for j in open { let px: CGFloat = o.x + j.0 * size, py: CGFloat = o.y + j.1 * size; p.append(CGPoint(x: px + noise(1), y: py + noise(1))) }
            var raw = HandRaw(points: p, right: true, time: time, pose: pose); raw.scale = size3
            h.feed(raw, now: time, view: view, sens: 1)
            guard let s = h.state, s.tipRay.z < -0.1 else { return nil }
            if learn { seen.append(s.tipZ / f) }
            let d = s.tipRay, far = wall / -d.z
            return touch.feed(s.stamp, CGPoint(x: CGFloat(d.x * far / unit), y: 0), gap: far - s.tipZ / max(0.5, simd_dot(d, pose.fwd)), unit: unit, rough: s.rough, ready: s.reaching)
        }
        for _ in 0..<hz { _ = frame(0, 0.055, learn: true) }; size3 = 1 / max(0.2, seen.sorted()[seen.count / 2]); touch = Touch() // มือคนนี้ใหญ่เล็กแค่ไหน แอปปรับแผ่นให้เอง ในการทดสอบหารออกเลย
        for _ in 0..<hz { _ = frame(0, 0.055) }
        for _ in 0..<200 {
            let to = CGFloat(Int.random(in: -5...5)) * pitch, n = hz / 30; var hits: [CGFloat] = []
            func go(_ x: CGFloat, _ g: Float) { if frame(x, g) == .down { hits.append(touch.start.x * CGFloat(unit) * 1000) } }
            for k in 1...(8 * n) { go(x + (to - x) * CGFloat(k) / CGFloat(8 * n), 0.055) }
            x = to; let slip = CGFloat.random(in: -6...6) // นิ้วไถลข้างระหว่างจิ้มแบบคนจริง
            for (k, g) in [0.055, 0.052, 0.045, 0.034, 0.02, 0.006, -0.006, -0.013, -0.014, -0.008, 0.004, 0.018, 0.032, 0.045, 0.055, 0.055].enumerated() { for _ in 0..<n { go(x + slip * CGFloat(max(0, k - 5)) / 10, Float(g)) } }
            if let f = hits.first { if abs(f - x) < pitch / 2 { right += 1 } else { wrong += 1 }; extra += hits.count - 1 }
        }
        return "\(right >= 194 && extra + wrong <= 2 ? "ผ่าน" : "ไม่ผ่าน") พิมพ์ด้วยนิ้ว \(hz) ภาพ/วิ \(right)/200 ผิด \(wrong) เกิน \(extra)"
    }
    /// ท่าแตะแบบต่างๆ 60 รอบ ระยะแกว่งเป็นเซนติเมตรแบบกล้องตัวเดียว: แตะ แตะสองครั้งติด ลาก จ่อค้าง มือโผล่จากหลังแผ่น และภาพมือหาย
    static func touchTest(hz: Int) -> String {
        let unit: Float = 0.0005; var bad: [String: Int] = [:], drift: Float = 0
        func run(_ name: String, _ want: String, _ path: [(Double, Float, CGFloat)], hidden: ClosedRange<Double>? = nil, check: (Touch) -> Bool = { _ in true }) { // (วินาที, ระยะเมตร, เลื่อนข้างมิลลิเมตร)
            for _ in 0..<60 {
                var t = 0.0, k = Touch(), got = "", shift: CGFloat = 0; drift = 0
                while t < path[path.count - 1].0 {
                    t += 1 / Double(hz); drift = drift * 0.9 + Float(noise(0.0011)) // ความคลาดที่ค่อยๆ เปลี่ยน
                    let i = max(1, path.firstIndex { $0.0 >= t } ?? path.count - 1), a = path[i - 1], b = path[i], u = (t - a.0) / max(1e-6, b.0 - a.0), z = a.1 + (b.1 - a.1) * Float(u), x = a.2 + (b.2 - a.2) * CGFloat(u)
                    let e = hidden?.contains(t) == true ? k.lose(t) : k.feed(t, CGPoint(x: (x + noise(0.25)) / CGFloat(unit * 1000), y: 0), gap: z + drift + Float(noise(0.0014)), unit: unit)
                    switch e { case .down?: got += "ล"; shift = 0; case .tap?: got += "ก"; case .lift?: got += "ย"; case .cancel?: got += "x"; case .drag?: shift = (k.at.x - k.start.x) * CGFloat(unit * 1000); default: break }
                    if !check(k) { got += "!" }
                }
                if got != want || want == "ลย" && shift < 60 { bad[name + " " + got, default: 0] += 1 }
            }
        }
        run("แตะ", "ลก", [(0, 0.1, 0), (0.5, 0.05, 0), (0.7, -0.012, 3), (0.8, -0.012, 8), (1.0, 0.05, 12), (1.3, 0.1, 12)])
        run("แตะเบา", "ลก", [(0, 0.08, 0), (0.6, 0.04, 0), (0.85, -0.008, 2), (0.95, -0.008, 3), (1.2, 0.05, 4), (1.4, 0.08, 4)])
        run("แตะสองครั้ง", "ลกลก", [(0, 0.08, 0), (0.4, 0.04, 0), (0.55, -0.014, 0), (0.75, 0.024, 0), (0.95, -0.014, 0), (1.2, 0.05, 0), (1.4, 0.08, 0)])
        run("ลาก", "ลย", [(0, 0.08, 0), (0.4, 0.04, 0), (0.6, -0.014, 0), (0.75, -0.016, 0), (1.0, -0.006, 45), (1.25, -0.02, 90), (1.45, 0.05, 100), (1.6, 0.08, 100)])
        run("จ่อค้าง 3 วิ", "", [(0, 0.1, 0), (0.5, 0.035, 0), (3.5, 0.03, 5), (3.8, 0.1, 0)])
        run("โผล่จากหลังแผ่น", "", [(0, -0.05, 0), (0.6, -0.04, 0), (1.2, -0.05, 20)])
        run("มือหายแวบตอนแตะ", "ลก", [(0, 0.1, 0), (0.5, 0.05, 0), (0.7, -0.014, 0), (0.95, -0.014, 2), (1.15, 0.05, 4), (1.4, 0.09, 4)], hidden: 0.80...0.90)
        run("มือหายไปเลย", "ลx", [(0, 0.1, 0), (0.5, 0.05, 0), (0.7, -0.014, 0), (2, -0.014, 0)], hidden: 0.9...2)
        let n = bad.values.reduce(0, +); return "\(n <= 10 ? "ผ่าน" : "ไม่ผ่าน") ท่าแตะ \(hz) ภาพ/วิ พลาด \(n)/480 \(bad.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key)×\($0.value)" })"
    }
    /// จีบค้าง ลากขึ้น หยุดนิ่ง แล้วคลายนิ้ว ขณะหัวส่าย: หน้าต้องไม่กระชาก ไม่ไหลเองตอนนิ่ง ไม่เด้งตอนปล่อย
    static func scrollTest(_ open: [(CGFloat, CGFloat)], _ pinch: [(CGFloat, CGFloat)]) -> String {
        let h = HandLogic(), view = CGSize(width: 874, height: 655), open = pinch.enumerated().map { (2...8).contains($0.offset) && $0.offset != 5 ? open[$0.offset] : $0.element }; var g = Glide(), time = 300.0, last: CGFloat?, up = false, y: [CGFloat] = []
        g.sync(2000); h.onDown = { h.fine = true }
        h.onDrag = { guard let s = h.state else { return }; if let l = last { g.drag(-(s.grip.y - l) / Pose.k * 1200 * 2 / 1.3, s.stamp) } else { g.grab() }; last = s.grip.y }
        h.onUp = { _ in up = true; g.letGo(time) }
        for i in 0..<130 {
            time += 1 / 30; let t = Double(i) / 30, pitch = Float(sin(t * 3) * 0.012), q = simd_quatf(angle: pitch, axis: V3(1, 0, 0))
            let pose = Pose(eye: V3(0, 0, 0), right: V3(1, 0, 0), up: q.act(V3(0, 1, 0)), fwd: q.act(V3(0, 0, -1)), fx: 700, mid: CGPoint(x: 437, y: 327))
            var m = 0.0, k: CGFloat = 0
            if t > 1.6 { let f = min(1, (t - 1.6) / 0.5); m = -55 * (1 - cos(Double.pi * f)) }
            if t > 3 { k = CGFloat(max(0, 1 - (t - 3) * 8)) } else if t > 0.9 { k = 1 } else if t > 0.8 { k = CGFloat((t - 0.8) * 10) }
            let y0: CGFloat = 400 + CGFloat(m) + CGFloat(tan(pitch)) * 700
            var p: [CGPoint] = []
            for (a, b) in zip(open, pinch) {
                let jx: CGFloat = a.0 + (b.0 - a.0) * k, jy: CGFloat = a.1 + (b.1 - a.1) * k
                p.append(CGPoint(x: 437 + jx * 120 + noise(1.6), y: y0 + jy * 120 + noise(1.6)))
            }
            h.feed(HandRaw(points: p, right: true, time: time, pose: pose), now: time, view: view, sens: 1)
            for _ in 0..<2 { g.step(1 / 60, 0, 9000); y.append(g.pos) }
        }
        let jerk = zip(y, y.dropFirst()).map { abs($1 - $0) }.max() ?? 0, rest = y[142..<178], still = (rest.max() ?? 0) - (rest.min() ?? 0), after = abs((y.last ?? 0) - y[178]), far = (y.last ?? 0) - 2000
        return "\(up && far > 80 && jerk < 24 && still < 9 && after < 12 ? "ผ่าน" : "ไม่ผ่าน") เลื่อน \(Int(far)) px ก้าวใหญ่สุด \(Int(jerk)) นิ่งแกว่ง \(Int(still)) ปล่อยแล้วไหล \(Int(after))"
    }
}
#endif
