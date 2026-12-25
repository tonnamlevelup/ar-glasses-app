import UIKit

/// ปุ่มหนึ่งจุดบนหน้าต่าง (หน่วยเป็นพอยต์ มุมซ้ายบนเป็น 0,0)
struct Spot { let id: String; let rect: CGRect; let radius: CGFloat }

/// กระดานวาดหน้าต่าง: วาดด้วย CoreGraphics และจดตำแหน่งปุ่มไปพร้อมกัน
final class Board {
    let size: CGSize
    let ctx: CGContext
    private(set) var spots: [Spot] = []

    private init(size: CGSize, ctx: CGContext) { self.size = size; self.ctx = ctx }

    static let dark = UIColor(hex: 0x17191F)
    static func render(size: CGSize, scale: CGFloat, radius: CGFloat, baked: Bool, tone: UIColor = Board.dark, rim: Bool = true, _ draw: (Board) -> Void) -> (CGImage, [Spot])? {
        let f = UIGraphicsImageRendererFormat()
        f.scale = scale; f.opaque = false; f.preferredRange = .standard
        var spots: [Spot] = []
        let img = UIGraphicsImageRenderer(size: size, format: f).image { c in
            let b = Board(size: size, ctx: c.cgContext)
            let all = CGRect(origin: .zero, size: size)
            if baked { tone.setFill(); UIRectFill(all) } // มุมโค้งตัดด้วยรูปทรงของแผ่น
            draw(b)
            if rim { b.rim(all.insetBy(dx: 0.9, dy: 0.9), radius, strength: 0.34) }
            spots = b.spots
        }
        guard let cg = img.cgImage else { return nil }
        return (cg, spots)
    }

    // MARK: รูปทรง
    /// UIBezierPath เปลี่ยนมุมมนเป็นทรงแคปซูลเองเมื่อรัศมีเกินราวหนึ่งในสามของด้านสั้น ขอบจะไม่ตรงกับแผ่นจริง ช่วงนั้นจึงใช้มุมวงกลมธรรมดา
    func path(_ r: CGRect, _ radius: CGFloat) -> UIBezierPath {
        let side = min(r.width, r.height), k = min(radius, side / 2)
        return k > side * 0.3 && k < side * 0.49 ? UIBezierPath(cgPath: CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)) : UIBezierPath(roundedRect: r, cornerRadius: k)
    }
    func fill(_ r: CGRect, _ radius: CGFloat, _ color: UIColor) { color.setFill(); path(r, radius).fill() }
    func stroke(_ r: CGRect, _ radius: CGFloat, _ color: UIColor, _ width: CGFloat) { color.setStroke(); let p = path(r, radius); p.lineWidth = width; p.stroke() }
    func gradient(_ r: CGRect, _ radius: CGFloat, _ colors: [UIColor], from: CGPoint = CGPoint(x: 0, y: 0), to: CGPoint = CGPoint(x: 0, y: 1)) {
        ctx.saveGState(); path(r, radius).addClip()
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: nil) {
            ctx.drawLinearGradient(g, start: CGPoint(x: r.minX + r.width * from.x, y: r.minY + r.height * from.y), end: CGPoint(x: r.minX + r.width * to.x, y: r.minY + r.height * to.y), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()
    }
    /// ขอบกระจกสว่างด้านบนซ้าย จางลงด้านล่างขวา
    func rim(_ r: CGRect, _ radius: CGFloat, strength: CGFloat = 1) {
        ctx.saveGState()
        let p = path(r, radius)
        ctx.addPath(p.cgPath); ctx.setLineWidth(1.8); ctx.replacePathWithStrokedPath(); ctx.clip()
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [UIColor(white: 1, alpha: 0.85 * strength).cgColor, UIColor(white: 1, alpha: 0.22 * strength).cgColor, UIColor(white: 1, alpha: 0.10 * strength).cgColor, UIColor(white: 1, alpha: 0.42 * strength).cgColor] as CFArray, locations: [0, 0.35, 0.7, 1]) {
            ctx.drawLinearGradient(g, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY), options: [])
        }
        ctx.restoreGState()
    }

    // MARK: ตัวหนังสือและสัญลักษณ์
    static func font(_ size: CGFloat, _ weight: UIFont.Weight, rounded: Bool = false, mono: Bool = false) -> UIFont {
        if mono { return UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight) }
        let f = UIFont.systemFont(ofSize: size, weight: weight)
        if rounded, let d = f.fontDescriptor.withDesign(.rounded) { return UIFont(descriptor: d, size: size) }
        return f
    }
    @discardableResult
    func text(_ s: String, _ r: CGRect, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = .white, align: NSTextAlignment = .left, lines: Int = 1, middle: Bool = true, mono: Bool = false, lineHeight: CGFloat = 1.0) -> CGFloat {
        let st = NSMutableParagraphStyle(); st.alignment = align; st.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping; st.lineHeightMultiple = lineHeight
        let a = NSAttributedString(string: s, attributes: [.font: Board.font(size, weight, mono: mono), .foregroundColor: color, .paragraphStyle: st])
        let opt: NSStringDrawingOptions = lines == 1 ? [.usesLineFragmentOrigin, .truncatesLastVisibleLine] : [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let h = min(r.height, ceil(a.boundingRect(with: CGSize(width: r.width, height: lines == 1 ? size * 1.6 : r.height), options: opt, context: nil).height))
        let y = middle ? r.minY + (r.height - h) / 2 : r.minY
        a.draw(with: CGRect(x: r.minX, y: y, width: r.width, height: h + 1), options: opt, context: nil)
        return h
    }
    func symbol(_ name: String, center: CGPoint, size: CGFloat, color: UIColor = .white, weight: UIImage.SymbolWeight = .semibold, multicolor: Bool = false) {
        var cfg = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
        if multicolor { cfg = cfg.applying(UIImage.SymbolConfiguration.preferringMulticolor()) }
        guard var img = UIImage(systemName: name, withConfiguration: cfg) else { return }
        if !multicolor { img = img.withTintColor(color, renderingMode: .alwaysOriginal) }
        img.draw(at: CGPoint(x: center.x - img.size.width / 2, y: center.y - img.size.height / 2))
    }
    func image(_ img: UIImage, in r: CGRect, radius: CGFloat) {
        ctx.saveGState(); path(r, radius).addClip()
        let k = max(r.width / img.size.width, r.height / img.size.height), w = img.size.width * k, h = img.size.height * k
        img.draw(in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
        ctx.restoreGState()
    }

    // MARK: ปุ่ม
    func spot(_ id: String, _ r: CGRect, _ radius: CGFloat) { spots.append(Spot(id: id, rect: r, radius: radius)) }
    func button(_ id: String, _ r: CGRect, title: String? = nil, icon: String? = nil, size: CGFloat = 18, prominent: Bool = false, on: Bool = false) {
        let radius = min(r.height, r.width) / 2
        fill(r, radius, prominent || on ? UIColor(white: 1, alpha: 0.94) : UIColor(white: 1, alpha: 0.15))
        if !(prominent || on) { rim(r, radius, strength: 0.45) }
        let ink: UIColor = prominent || on ? UIColor(red: 0.13, green: 0.10, blue: 0.22, alpha: 1) : .white
        if let t = title {
            let tw = (t as NSString).size(withAttributes: [.font: Board.font(size, .semibold)]).width
            let iw: CGFloat = icon == nil ? 0 : size * 1.55
            let x = r.midX - (tw + iw) / 2
            if let i = icon { symbol(i, center: CGPoint(x: x + size * 0.62, y: r.midY), size: size * 0.95, color: ink) }
            text(t, CGRect(x: x + iw, y: r.minY, width: tw + 6, height: r.height), size: size, weight: .semibold, color: ink)
        } else if let i = icon { symbol(i, center: CGPoint(x: r.midX, y: r.midY), size: size, color: ink) }
        spot(id, r, radius)
    }
    /// หัวหน้าต่าง: ไอคอนกับชื่อ (ปุ่มปิดและแถบจับอยู่ใต้หน้าต่าง)
    func header(_ title: String, _ icon: String, _ tint: [UIColor]) {
        let i = CGRect(x: 24, y: 20, width: 44, height: 44)
        gradient(i, 22, tint, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 1, y: 1))
        symbol(icon, center: CGPoint(x: i.midX, y: i.midY), size: 20)
        text(title, CGRect(x: 82, y: 20, width: size.width - 110, height: 44), size: 23, weight: .semibold)
    }
}
