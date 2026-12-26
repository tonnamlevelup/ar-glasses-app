import Foundation
import CoreGraphics

/// บทฝึกใช้มือ ทำตามทีละขั้น แอปรู้เองว่าทำได้แล้วจึงไปขั้นถัดไป และวัดจังหวะจีบของแต่ละคนไปด้วย
struct Coach {
    enum Step: Int, CaseIterable { case show, touch, pinch, pop, move, palm, done }
    private(set) var step = Step.show, count = 0, since = 0.0
    static let pops = 4, pokes = 3
    /// ปิดการแตะด้วยนิ้วไว้ ก็ไม่ต้องฝึกแตะ
    var pokeable = true
    private var seen = 0.0, last = 0.0, peak: CGFloat = -99, shutAt = 0.0, shut = false, wide = false, sure = false, low: CGFloat = 1, peaks: [CGFloat] = []
    /// ค่าชดเชยที่วัดได้จากการจีบจริง 3 ครั้ง
    private(set) var personal: CGFloat?

    init(now: Double, pokeable: Bool = true) { since = now; self.pokeable = pokeable }
    mutating private func go(_ s: Step, _ now: Double) { step = s; count = 0; since = now; seen = 0; shut = false; wide = false; sure = false; peaks = [] }
    mutating func skip(_ now: Double) { if let n = Step(rawValue: step.rawValue + 1) { go(n == .touch && !pokeable ? .pinch : n, now) } }
    /// ติดอยู่ขั้นนี้นานแล้ว ควรบอกใบ้
    func stuck(_ now: Double) -> Bool { step != .done && now - since > 14 }

    /// เรียกทุกครั้งที่ได้ผลมือ คืน true เมื่อหน้าจอต้องเปลี่ยน
    mutating func hand(_ s: HandLogic.State?, pinching: Bool, palm: Bool, _ now: Double) -> Bool {
        let dt = min(0.1, max(0, now - last)); last = now
        switch step {
        case .show:
            seen = s != nil ? seen + dt : max(0, seen - dt); if seen > 0.7 { go(pokeable ? .touch : .pinch, now); return true }
        case .pinch:
            guard let s else { shut = false; sure = false; return false }
            // นับจากที่ระบบจับจีบได้จริง และเผื่อคนที่จีบแล้วคะแนนยังไม่ถึง โดยดูว่านิ้วหุบเข้าแล้วกางออก
            let raw = s.score - HandLogic.personal
            if pinching || raw > -0.5 || s.gap < 0.3 && raw > -3 {
                if wide, !shut { shut = true; shutAt = now; peak = raw; low = s.gap }
                if shut { peak = max(peak, raw); low = min(low, s.gap); sure = sure || pinching }
            } else if raw < -1.2, raw < -3 || s.gap > (shut ? low + 0.12 : 0.3) {
                let did = shut && now - shutAt > 0.05 && now - shutAt < 4 && (sure || peak > -3)
                shut = false; sure = false; wide = true
                guard did else { return false }
                peaks.append(peak); count += 1
                if count >= 3 { personal = Coach.tune(peaks); go(.pop, now) }
                return true
            }
        case .palm:
            seen = palm ? seen + dt : 0; if seen > 0.6, count == 0 { count = 1; return true }
        default: break
        }
        return false
    }
    /// คนที่จีบแล้วคะแนนต่ำ (นิ้วสั้น กล้องเห็นไม่ชัด) ได้แต้มต่อ แต่ไม่ให้มากจนกดเอง
    static func tune(_ p: [CGFloat]) -> CGFloat { min(2, max(0, 2.8 - median(p))) }
    /// ฟองแตก finger = แตะด้วยนิ้วจริง ขั้นฝึกแตะนับเฉพาะแบบนี้
    mutating func popped(_ now: Double, finger: Bool = false) {
        if step == .touch { guard finger else { return }; count += 1; since = now; if count >= Coach.pokes { go(.pinch, now) }; return }
        guard step == .pop else { return }; count += 1; since = now; if count >= Coach.pops { go(.move, now) }
    }
    mutating func moved(_ now: Double) { if step == .move { go(.palm, now) } }
    mutating func pressedPalm(_ now: Double) { if step == .palm { go(.done, now) } }

    var title: String { ["ยกมือขึ้นมา", "ยื่นนิ้วไปแตะฟอง", "จีบนิ้ว 3 ครั้ง", "เล็งแล้วจีบให้ฟองแตก", "ลองย้ายหน้าต่าง", "หงายฝ่ามือเข้าหาตัว", "เก่งมาก พร้อมใช้แล้ว"][step.rawValue] }
    var note: String {
        ["ให้มืออยู่หน้ากล้อง ห่างราวหนึ่งไม้บรรทัด จะเห็นเส้นขอบรอบมือ", "ชี้นิ้วชี้แล้วแตะลงบนฟองได้เลย เหมือนแตะจอมือถือ วงแหวนจะเล็กลงตอนนิ้วใกล้ถึง", "แตะปลายนิ้วโป้งกับนิ้วชี้ แล้วแยกออก แอปจะจำจังหวะมือของคุณ", "ขยับมือให้จุดขาวอยู่บนฟอง แล้วจีบหนึ่งครั้ง", "เล็งแถบขาวใต้หน้าต่างนี้ จีบค้าง ลากไปที่อื่น แล้วปล่อยนิ้ว", count > 0 ? "เห็นฝ่ามือแล้ว แตะปุ่มด้วยนิ้วอีกข้าง หรือหงายค้างไว้จนวงแหวนเต็ม" : "ปุ่มจะขึ้นบนมือ แตะด้วยนิ้วอีกข้าง หรือหงายค้างไว้", "อยากฝึกอีกเมื่อไร เปิดได้ที่ ตั้งค่า"][step.rawValue]
    }
    var hint: String { ["ยังไม่เห็นมือ ลองเปิดไฟเพิ่ม หรือเลื่อนมือมากลางภาพ", "ยื่นนิ้วต่อไปอีกนิด จนได้ยินเสียงแตะ", "แยกนิ้วให้กว้างก่อน แล้วค่อยแตะกันให้สุด", "จุดขาวตามมือของคุณ ลองขยับช้าๆ", "แถบขาวยาวๆ อยู่ใต้ขอบล่างของหน้าต่าง", "หันฝ่ามือเข้าหากล้อง แล้วกางนิ้วออก", ""][step.rawValue] }
    /// ตำแหน่งฟองบนหน้าต่าง
    static let bubbles: [CGRect] = [CGRect(x: 420, y: 196, width: 104, height: 104), CGRect(x: 316, y: 240, width: 92, height: 92), CGRect(x: 520, y: 172, width: 82, height: 82), CGRect(x: 372, y: 178, width: 74, height: 74)]
}

/// หน้าต่างที่เปิดค้างไว้ จำไว้เผื่อแอปถูกปิด
struct SavedWindow: Codable, Equatable {
    var kind: String, scale: Float, url: String? = nil
    static func load(_ d: UserDefaults = .standard) -> [SavedWindow] { d.data(forKey: "windows").flatMap { try? JSONDecoder().decode([SavedWindow].self, from: $0) } ?? [] }
    static func save(_ w: [SavedWindow], _ d: UserDefaults = .standard) { if let x = try? JSONEncoder().encode(w) { d.set(x, forKey: "windows") } }
}

#if canImport(UIKit)
import UIKit

extension Coach {
    func draw(_ b: Board, beat: Int, stuck: Bool) {
        let dim = UIColor(white: 1, alpha: 0.75), art = CGRect(x: 24, y: 84, width: 262, height: 262)
        // จุดบอกขั้น
        for i in 0..<6 { b.fill(CGRect(x: 476 + CGFloat(i) * 24, y: 38, width: i == step.rawValue ? 18 : 10, height: 10), 5, UIColor(white: 1, alpha: i < step.rawValue ? 0.9 : i == step.rawValue ? 1 : 0.28)) }
        b.fill(art, 30, UIColor(white: 1, alpha: 0.07)); b.rim(art, 30, strength: 0.4)
        picture(b, art, beat)
        b.text(title, CGRect(x: 310, y: 82, width: 318, height: 38), size: 27, weight: .semibold)
        b.text(stuck && !hint.isEmpty ? hint : note, CGRect(x: 310, y: 124, width: 312, height: 88), size: 19, color: stuck ? UIColor(hex: 0xFFD27A) : dim, lines: 3, middle: false)
        if step == .pinch { for i in 0..<3 { let r = CGRect(x: 312 + CGFloat(i) * 74, y: 236, width: 60, height: 60); if i < count { b.fill(r, 30, UIColor(hex: 0x39C07A)); b.symbol("checkmark", center: CGPoint(x: r.midX, y: r.midY), size: 25, weight: .bold) } else { b.stroke(r.insetBy(dx: 2, dy: 2), 28, UIColor(white: 1, alpha: 0.45), 3); b.text("\(i + 1)", r, size: 24, weight: .semibold, color: dim, align: .center) } } }
        if step == .pop || step == .touch, count < Coach.bubbles.count {
            let r = Coach.bubbles[count]; b.gradient(r, r.width / 2, [UIColor(hex: 0x8FD3FF), UIColor(hex: 0x5B6CFF)], from: .zero, to: CGPoint(x: 1, y: 1)); b.rim(r, r.width / 2, strength: 1)
            b.fill(CGRect(x: r.minX + r.width * 0.22, y: r.minY + r.width * 0.18, width: r.width * 0.2, height: r.width * 0.13), 20, UIColor(white: 1, alpha: 0.75)); b.spot("bubble", r, r.width / 2)
            b.text("เหลืออีก \((step == .touch ? Coach.pokes : Coach.pops) - count) ฟอง", CGRect(x: 310, y: 318, width: 306, height: 26), size: 16, color: dim)
        }
        if step == .done { b.button("coachend", CGRect(x: 310, y: 226, width: 220, height: 60), title: "เริ่มใช้งาน", icon: "sparkles", size: 21, prominent: true) }
        else {
            b.button("coachskip", CGRect(x: 310, y: 362, width: 150, height: 50), title: "ข้ามขั้นนี้", icon: "forward.fill", size: 17)
            b.button("coachend", CGRect(x: 472, y: 362, width: 144, height: 50), title: "เลิกฝึก", icon: "xmark", size: 17)
        }
    }
    private func picture(_ b: Board, _ r: CGRect, _ beat: Int) {
        let c = b.ctx, on = beat % 2 == 1, mid = CGPoint(x: r.midX, y: r.midY); c.saveGState(); b.path(r, 30).addClip(); defer { c.restoreGState() }
        func hand(_ at: CGPoint, _ size: CGFloat, _ s: HandLogic.Shape, left: Bool = false) { let h = HandLogic.pose(at, size, s, left: left); HandArt.hand(c, h, s == .pinch, solid: true) }
        switch step {
        case .show: hand(CGPoint(x: mid.x + 8, y: mid.y + (on ? 6 : 26)), 118, .open)
        case .touch: // นิ้วยื่นไปแตะ วงแหวนหดลงตอนโดน
            let tip = CGPoint(x: r.minX + 92, y: r.minY + 84), q: CGFloat = on ? 26 : 58, size: CGFloat = on ? 104 : 116, d: CGFloat = on ? 0 : 20
            b.fill(CGRect(x: tip.x - 40, y: tip.y - 40, width: 80, height: 80), 40, UIColor(hex: 0x8FD3FF, on ? 0.55 : 0.28)); b.stroke(CGRect(x: tip.x - q / 2, y: tip.y - q / 2, width: q, height: q), q / 2, .white, on ? 4 : 2.5)
            hand(CGPoint(x: tip.x + 0.5 * size + d, y: tip.y + 0.62 * size + d), size, .point)
        case .pinch: hand(CGPoint(x: mid.x + 26, y: mid.y + 14), 118, on ? .pinch : .open)
        case .pop:
            hand(CGPoint(x: mid.x + 46, y: mid.y + 40), 100, on ? .pinch : .open); let q: CGFloat = on ? 9 : 14
            b.fill(CGRect(x: r.minX + 62 - q / 2, y: r.minY + 62 - q / 2, width: q, height: q), q / 2, .white); b.stroke(CGRect(x: r.minX + 28, y: r.minY + 28, width: 68, height: 68), 34, UIColor(hex: 0x8FD3FF), 4)
        case .move:
            let x: CGFloat = on ? 34 : -6, w = CGRect(x: r.minX + 44 + x, y: r.minY + 38, width: 130, height: 78)
            b.fill(w, 14, UIColor(white: 1, alpha: 0.2)); b.fill(CGRect(x: w.midX - 34, y: w.maxY + 10, width: 68, height: 7), 3.5, .white); hand(CGPoint(x: w.midX + 58, y: w.maxY + 32), 88, .pinch)
        case .palm:
            hand(CGPoint(x: mid.x, y: mid.y + 14), 118, .palm, left: true)
            for (i, p) in [CGPoint(x: mid.x + 6, y: mid.y + 40), CGPoint(x: mid.x - 26, y: mid.y + 92), CGPoint(x: mid.x + 92, y: mid.y - 24)].enumerated() { b.fill(CGRect(x: p.x - 19, y: p.y - 19, width: 38, height: 38), 19, UIColor(white: i == 0 && on ? 1 : 0.1, alpha: 0.9)); b.symbol(["circle.hexagongrid.fill", "rectangle.on.rectangle", "line.3.horizontal"][i], center: p, size: 15, color: i == 0 && on ? .black : .white) }
        case .done: b.symbol("hands.clap.fill", center: mid, size: 96, color: UIColor(hex: 0xFFD27A))
        }
    }
}
#endif
