import UIKit

/// วาดมือแบบโปร่งเข้มมีเส้นขอบขาว ใช้ทั้งบนจอปกติและในแว่น VR
struct HandArt {
    var hands: [(state: HandLogic.State, pinching: Bool)] = []
    /// มือที่วางตามความลึกจริง (ลำดับเดียวกับ hands): แผ่นของมือ กับความเร็วปลายนิ้ว (ว่าง = ติดไปกับภาพห้อง) มือแบบนี้ไม่วาดเส้นขอบ ให้เห็นนิ้วจริงล้วนๆ
    var seats: [(sheet: Sheet, flow: SIMD2<Float>)?] = []
    func seat(_ i: Int) -> (sheet: Sheet, flow: SIMD2<Float>)? { seats.indices.contains(i) ? seats[i] : nil }
    var buttons: [PalmMenu.Button] = [], alpha: CGFloat = 0
    /// ลำแสงสั้นๆ จากปลายนิ้วไปทางจุดเล็ง
    var beam: (from: CGPoint, to: CGPoint, size: CGFloat)?
    /// มองไม่เห็นมือจริง (อยู่ในฉากเสมือนและเครื่องตัดรูปมือไม่ได้) ต้องวาดทึบ
    var solid = false
    /// เห็นมือจริงชัดเต็มๆ จากกล้องอัลตร้าไวด์อยู่แล้ว ใช้แค่เส้นบางๆ ไม่ทาทับ มือจะได้ไม่หมอง
    var real = false
    var isEmpty: Bool { hands.isEmpty && (buttons.isEmpty || alpha <= 0.01) && beam == nil }

    private static let fingers = [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10, 11, 12], [13, 14, 15, 16], [17, 18, 19, 20]]
    private static let wide: [CGFloat] = [0.25, 0.205, 0.205, 0.195, 0.17]
    static func box(_ h: HandLogic.State) -> CGRect {
        var r = CGRect(origin: h.points[0], size: .zero); for p in h.points { r = r.union(CGRect(origin: p, size: .zero)) }
        return r.insetBy(dx: -h.size * 0.45, dy: -h.size * 0.45).integral
    }
    static func hand(_ c: CGContext, _ h: HandLogic.State, _ pinching: Bool, solid: Bool, real: Bool = false) {
        let p = h.points, z = h.size, rim = max(2.6, z * 0.026) * (real ? 0.8 : 1)
        c.saveGState(); c.beginTransparencyLayer(auxiliaryInfo: nil); c.setLineCap(.round); c.setLineJoin(.round)
        func ink(_ u: UIColor) { c.setFillColor(u.cgColor); c.setStrokeColor(u.cgColor) }
        func finger(_ n: Int, _ add: CGFloat, tipOnly: Bool = false) {
            let f = fingers[n], w = z * wide[n], m = p[f[2]], t = p[f[3]]
            c.setLineWidth(w + add); c.move(to: p[f[tipOnly ? 1 : 0]]); if !tipOnly { c.addLine(to: p[f[1]]) }; c.addLine(to: m); c.strokePath()
            c.setLineWidth(w * 0.86 + add); c.move(to: m); c.addLine(to: CGPoint(x: m.x + (t.x - m.x) * 1.04, y: m.y + (t.y - m.y) * 1.04)); c.strokePath()
        }
        func palm(_ add: CGFloat) {
            c.setLineWidth(z * 0.22 + add); c.move(to: p[0]); for i in [1, 5, 9, 13, 17] { c.addLine(to: p[i]) }; c.closePath(); c.drawPath(using: .fillStroke)
            c.setLineWidth(z * 0.52 + add); c.move(to: CGPoint(x: p[0].x + (p[9].x - p[0].x) * 0.15, y: p[0].y + (p[9].y - p[0].y) * 0.15)); c.addLine(to: h.sleeve(0.5)); c.strokePath()
        }
        let white = UIColor(white: 1, alpha: real ? 0.72 : 0.92), fill = solid ? UIColor(hex: 0x2C313D, 0.95) : UIColor(hex: 0x14161D, real ? 0.06 : 0.42)
        ink(white); palm(rim); for n in 0..<5 { finger(n, rim) }
        c.setBlendMode(.copy); ink(fill); palm(0); for n in 0..<5 { finger(n, 0) }
        // นิ้วที่งอพาดทับฝ่ามือ มีเส้นขอบของตัวเอง
        func reach(_ i: Int) -> CGFloat { hypot(p[i].x - p[0].x, p[i].y - p[0].y) }
        for n in [4, 3, 2, 1, 0] where n == 0 ? pinching : reach(fingers[n][3]) < reach(fingers[n][1]) + z * 0.12 {
            c.setBlendMode(.normal); ink(white); finger(n, rim, tipOnly: true); c.setBlendMode(.copy); ink(fill); finger(n, 0)
        }
        // ข้อมือค่อยๆ จางหายไป
        let e = h.sleeve(1), l = max(1, hypot(e.x - p[0].x, e.y - p[0].y)), d = CGPoint(x: (e.x - p[0].x) / l, y: (e.y - p[0].y) / l)
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 1).cgColor] as CFArray, locations: nil) {
            c.setBlendMode(.destinationOut)
            c.drawLinearGradient(g, start: CGPoint(x: p[0].x - d.x * z * 0.2, y: p[0].y - d.y * z * 0.2), end: CGPoint(x: p[0].x + d.x * z * 0.38, y: p[0].y + d.y * z * 0.38), options: [.drawsAfterEndLocation])
        }
        c.setBlendMode(.normal)
        if h.near > 0.4, !h.palm { let r = z * 0.07 * h.near; ink(UIColor(white: 1, alpha: (h.near - 0.4) * 1.3)); c.fillEllipse(in: CGRect(x: h.pinch.x - r, y: h.pinch.y - r, width: r * 2, height: r * 2)) }
        c.endTransparencyLayer(); c.restoreGState()
    }
    /// รูปมือกับแขนแบบทึบ ใช้ตัดภาพมือจริงมาวางหน้าหน้าต่าง grow = อ้วนกว่าจริงกี่เท่า
    static func shape(_ c: CGContext, _ h: HandLogic.State, _ color: CGColor, grow: CGFloat = 1) {
        let p = h.points, z = h.size; guard p.count == 21 else { return }
        c.saveGState(); defer { c.restoreGState() }
        c.setLineCap(.round); c.setLineJoin(.round); c.setStrokeColor(color); c.setFillColor(color)
        for n in 0..<5 { let f = fingers[n]; c.setLineWidth(z * wide[n] * 1.05 * grow); c.move(to: p[f[0]]); for i in f.dropFirst() { c.addLine(to: p[i]) }; c.strokePath() }
        c.setLineWidth(z * 0.25 * grow); c.move(to: p[0]); for i in [1, 5, 9, 13, 17] { c.addLine(to: p[i]) }; c.closePath(); c.drawPath(using: .fillStroke)
        // ข้อมือกลมๆ แล้วต่อด้วยท่อนแขนไปทางที่แขนอยู่จริง
        let r = z * 0.29 * grow, k = CGPoint(x: p[0].x + (p[9].x - p[0].x) * 0.12, y: p[0].y + (p[9].y - p[0].y) * 0.12); c.fillEllipse(in: CGRect(x: k.x - r, y: k.y - r, width: r * 2, height: r * 2))
        // แขนยิ่งใกล้ตัวยิ่งดูกว้าง รูปที่ใช้ลบแขนออกจากห้องต้องกว้างกว่าแขนจริงพอ ไม่อย่างนั้นจะเหลือเศษสีผิวข้างแขน
        let a = h.sleeve(0.12), b = h.sleeve(3.2), l = max(1, hypot(b.x - a.x, b.y - a.y)), nx = -(b.y - a.y) / l, ny = (b.x - a.x) / l, ra = z * 0.30 * grow, rb = z * (grow > 1 ? 0.80 : 0.40)
        c.move(to: CGPoint(x: a.x + nx * ra, y: a.y + ny * ra)); c.addLine(to: CGPoint(x: b.x + nx * rb, y: b.y + ny * rb)); c.addLine(to: CGPoint(x: b.x - nx * rb, y: b.y - ny * rb)); c.addLine(to: CGPoint(x: a.x - nx * ra, y: a.y - ny * ra)); c.closePath(); c.fillPath()
        c.fillEllipse(in: CGRect(x: a.x - ra, y: a.y - ra, width: ra * 2, height: ra * 2))
    }
    private static var icons: [String: UIImage] = [:]
    static func trim() { icons = [:] }
    private static func icon(_ n: String, _ size: CGFloat, _ color: UIColor, _ tag: String) -> UIImage? {
        let s = (size / 4).rounded() * 4, id = "\(n)\(Int(s))\(tag)"; if let i = icons[id] { return i }
        let i = UIImage(systemName: n, withConfiguration: UIImage.SymbolConfiguration(pointSize: s, weight: .semibold))?.withTintColor(color, renderingMode: .alwaysOriginal)
        icons[id] = i; return i
    }
    /// ต้องเรียกตอนที่มี UIKit context อยู่
    func extras(_ c: CGContext) {
        if alpha > 0.01 {
            c.saveGState(); c.setAlpha(alpha)
            for b in buttons {
                let r = b.r * (0.7 + 0.3 * alpha) * (1 + 0.12 * b.hot), e = CGRect(x: b.at.x - r, y: b.at.y - r, width: r * 2, height: r * 2)
                c.setFillColor(UIColor(white: b.hot > 0 ? 1 : 0.06, alpha: b.hot > 0 ? 0.92 : 0.42).cgColor); c.fillEllipse(in: e)
                c.setStrokeColor(UIColor(white: 1, alpha: 0.85).cgColor); c.setLineWidth(max(1.4, r * 0.08)); c.strokeEllipse(in: e)
                if b.ring > 0.12 { c.setStrokeColor(UIColor(hex: 0x5B8CFF).cgColor); c.setLineWidth(r * 0.2); c.setLineCap(.round); c.addArc(center: b.at, radius: r * 1.18, startAngle: -.pi / 2, endAngle: -.pi / 2 + .pi * 2 * b.ring, clockwise: false); c.strokePath() }
                if let i = HandArt.icon(b.icon, r * 0.95, b.hot > 0 ? UIColor(hex: 0x14161D) : .white, b.hot > 0 ? "d" : "w") { i.draw(at: CGPoint(x: b.at.x - i.size.width / 2, y: b.at.y - i.size.height / 2)) }
            }
            c.restoreGState()
        }
        if let b = beam {
            let l = hypot(b.to.x - b.from.x, b.to.y - b.from.y); guard l > b.size * 0.3 else { return }
            let d = CGPoint(x: (b.to.x - b.from.x) / l, y: (b.to.y - b.from.y) / l), n = CGPoint(x: -d.y, y: d.x), a = b.size * 0.16, e = min(l * 0.8, b.size * 0.48), w0 = b.size * 0.032, w1 = b.size * 0.012
            c.move(to: CGPoint(x: b.from.x + d.x * a + n.x * w0, y: b.from.y + d.y * a + n.y * w0)); c.addLine(to: CGPoint(x: b.from.x + d.x * e + n.x * w1, y: b.from.y + d.y * e + n.y * w1))
            c.addLine(to: CGPoint(x: b.from.x + d.x * e - n.x * w1, y: b.from.y + d.y * e - n.y * w1)); c.addLine(to: CGPoint(x: b.from.x + d.x * a - n.x * w0, y: b.from.y + d.y * a - n.y * w0)); c.closePath()
            c.setFillColor(UIColor(white: 1, alpha: 0.92).cgColor); c.fillPath()
        }
    }
    var extrasBox: CGRect? {
        var r: CGRect?
        func add(_ q: CGRect) { r = r.map { $0.union(q) } ?? q }
        if alpha > 0.01 { for b in buttons { add(CGRect(x: b.at.x, y: b.at.y, width: 0, height: 0).insetBy(dx: -b.r * 1.6, dy: -b.r * 1.6)) } }
        if let b = beam { add(CGRect(origin: b.from, size: .zero).insetBy(dx: -b.size * 0.6, dy: -b.size * 0.6)) }
        return r?.integral
    }
}

/// ชั้นที่วางทับจอปกติ วาดเฉพาะกรอบเล็กๆ รอบมือ ไม่วาดทั้งจอ
final class GloveView: UIView {
    private let layers = (0..<3).map { _ in CALayer() }
    override init(frame: CGRect) { super.init(frame: frame); isOpaque = false; backgroundColor = .clear; isUserInteractionEnabled = false; layers.forEach { layer.addSublayer($0) } }
    required init?(coder: NSCoder) { nil }
    func show(_ a: HandArt) {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        for i in 0..<2 {
            guard i < a.hands.count else { layers[i].contents = nil; continue }
            let h = a.hands[i], r = HandArt.box(h.state).intersection(bounds.insetBy(dx: -40, dy: -40))
            put(layers[i], r) { HandArt.hand($0, h.state, h.pinching, solid: a.solid) }
        }
        if let r = a.extrasBox { put(layers[2], r) { a.extras($0) } } else { layers[2].contents = nil }
    }
    private func put(_ l: CALayer, _ r: CGRect, _ draw: (CGContext) -> Void) {
        guard r.width > 8, r.height > 8, r.width < 2000, r.height < 2000 else { l.contents = nil; return }
        let f = UIGraphicsImageRendererFormat(); f.scale = 2; f.opaque = false; f.preferredRange = .standard
        l.contents = UIGraphicsImageRenderer(size: r.size, format: f).image { x in x.cgContext.translateBy(x: -r.minX, y: -r.minY); draw(x.cgContext) }.cgImage
        l.frame = r
    }
}
