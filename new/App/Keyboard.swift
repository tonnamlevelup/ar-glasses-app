import UIKit
import RealityKit

/// แป้นพิมพ์ลอย ไทย (เกษมณี) และอังกฤษ พิมพ์ได้สองมือ มีคำแนะนำให้แตะ
@MainActor final class Keyboard {
    enum Goal { case address, field(secret: Bool) }
    static let size = CGSize(width: 820, height: 420)
    let goal: Goal
    var text: String { didSet { if text != oldValue { drawTop() } } }
    /// ข้อความกับคำแนะนำอยู่คนละแผ่นกับปุ่ม พิมพ์แต่ละตัวจึงไม่ต้องวาดแป้นใหม่
    private let top = ModelEntity()
    private var topTexture: TextureResource?, picks: [Suggest.Pick] = []
    /// จำนวนตัวที่ส่งให้เว็บแล้วแต่ยังไม่ตอบกลับ
    var waiting = 0
    private(set) lazy var panel = Panel(kind: .keys, size: Keyboard.size, radius: 26, tone: UIColor(hex: 0x1A2430)) { [weak self] b in self?.draw(b) }
    private(set) var thai: Bool, shift = false, marks = false

    private static let en = [["qwertyuiop", "asdfghjkl", "zxcvbnm,."], ["QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM!?"]]
    private static let th = [["ๅ/-ภถุึคตจขช", "ๆไำพะัีรนยบล", "ฟหกดเ้่าสวง", "ผปแอิืทมใฝ"], ["+๑๒๓๔ู฿๕๖๗๘๙", "๐\"ฎฑธํ๊ณฯญฐ,", "ฤฆฏโฌ็๋ษศซ.", "()ฉฮฺ์?ฒฬฦ"]]
    private static let signs = ["1234567890", "@#$&*()'\"", "%-+=/;:!?_~"]

    init(goal: Goal, text: String = "", thai: Bool) { self.goal = goal; self.text = text; self.thai = thai
        panel.scale = 0.58; panel.redraw()
        top.model = ModelComponent(mesh: .generatePlane(width: Float(Keyboard.size.width) * Panel.unit, height: 0.1), materials: [])
        top.position = panel.local(CGPoint(x: Keyboard.size.width / 2, y: 50), z: 0.0015); panel.body.addChild(top); drawTop()
    }
    private func drawTop() {
        let w = Keyboard.size.width, r = CGRect(x: 24, y: 6, width: w - 48, height: 42)
        picks = secret ? [] : Suggest.next(text, thai: thai)
        panel.extra = picks.indices.map { Spot(id: "k:s\($0)", rect: CGRect(x: CGFloat($0) * w / 4 + 5, y: 52, width: w / 4 - 10, height: 44), radius: 12) }
        guard let (cg, _) = Board.render(size: CGSize(width: w, height: 100), scale: 2, radius: 0, baked: false, rim: false, { b in
            let shown = String((secret ? String(repeating: "•", count: text.count) : text).suffix(90))
            if shown.isEmpty { b.text({ if case .address = goal { return "ค้นหาหรือพิมพ์ชื่อเว็บ" }; return "พิมพ์ข้อความ" }(), r, size: 21, color: UIColor(white: 1, alpha: 0.45)) }
            else {
                var tail = shown; let font = Board.font(23, .medium)
                while tail.count > 1, ((tail + "|") as NSString).size(withAttributes: [.font: font]).width > r.width { tail.removeFirst() }
                b.text(tail + "|", r, size: 23, weight: .medium)
            }
            for (i, p) in picks.enumerated() {
                b.text(p.show, CGRect(x: CGFloat(i) * w / 4 + 8, y: 52, width: w / 4 - 16, height: 44), size: 21, weight: .medium, color: UIColor(white: 1, alpha: 0.9), align: .center)
                if i > 0 { b.fill(CGRect(x: CGFloat(i) * w / 4 - 0.75, y: 60, width: 1.5, height: 28), 0.7, UIColor(white: 1, alpha: 0.13)) }
            }
        }) else { return }
        if let t = topTexture { try? t.replace(withImage: cg, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)) }
        else if let t = Kit.texture(cg) { topTexture = t; top.model?.materials = [Kit.picture(t)] }
    }

    enum Press { case insert(String), delete, go, close, none }
    /// แปลปุ่มที่กดเป็นคำสั่ง
    func press(_ id: String) -> Press {
        switch id {
        case "k:shift": shift.toggle(); panel.redraw(); return .none
        case "k:lang": thai.toggle(); shift = false; marks = false; panel.redraw(); drawTop(); return .none
        case "k:num": marks.toggle(); shift = false; panel.redraw(); return .none
        case "k:space": return .insert(" ")
        case "k:del": return .delete
        case "k:go": return .go
        case "k:close": return .close
        case "k:com": return .insert(".com")
        default:
            if id.hasPrefix("k:s"), let i = Int(id.dropFirst(3)) { return picks.indices.contains(i) ? .insert(picks[i].add) : .none }
            // นับเป็นรหัสอักขระ ไม่ใช่ตัวอักษร เพราะสระบนล่างกับวรรณยุกต์จะไปเกาะกับเครื่องหมาย = ข้างหน้า
            let u = Array(id.unicodeScalars); guard u.count > 2, u[0] == "k", u[1] == "=" else { return .none }
            var c = ""; for x in u.dropFirst(2) { c.unicodeScalars.append(x) }
            if shift { shift = false; panel.redraw() }
            return .insert(c)
        }
    }
    private func rows() -> [[String]] { (marks ? Keyboard.signs : (thai ? Keyboard.th : Keyboard.en)[shift ? 1 : 0]).map { $0.unicodeScalars.map { String($0) } } }
    private var secret: Bool { if case .field(true) = goal { return true }; return false }

    private func draw(_ b: Board) {
        let m: CGFloat = 14, g: CGFloat = 7, w = b.size.width - m * 2, big = thai && !marks, n: CGFloat = big ? 13 : 11
        let kw = (w - g * (n - 1)) / n, h: CGFloat = big ? 52 : 72, gap: CGFloat = big ? 58 : 79, lines = rows()
        b.fill(CGRect(x: 0, y: 0, width: b.size.width, height: 50), 0, UIColor(white: 1, alpha: 0.045))
        for (r, line) in lines.enumerated() {
            let y = 104 + CGFloat(r) * gap, end = r == lines.count - 1 && !marks; var x = m
            func put(_ id: String, _ width: CGFloat, _ t: String?, _ icon: String?, dim: Bool = false, lit: Bool = false) { key(b, id, CGRect(x: x, y: y, width: width, height: h), t, icon, dim: dim, lit: lit, size: big ? 25 : 27); x += width + g }
            if end { put("k:shift", kw, nil, shift ? "shift.fill" : "shift", dim: true, lit: shift) }
            else if !big, r == 1 { x += kw * 0.3 } else if big, r == 2 { x += kw * 0.5 }
            for ch in line { put("k=" + ch, kw, ch, nil) }
            let rest = m + w - x
            if r == 0 { put("k:del", rest, nil, "delete.left", dim: true) }
            else if r == 1 { put("k:go", rest, nil, "arrow.right", lit: true) }
            else if end, rest > 20 { put("k:shift", rest, nil, shift ? "shift.fill" : "shift", dim: true, lit: shift) }
        }
        var x = m
        func low(_ id: String, _ width: CGFloat, _ t: String?, _ icon: String?, dim: Bool = true) { key(b, id, CGRect(x: x, y: 341, width: width, height: 64), t, icon, dim: dim, lit: false, size: 20); x += width + g }
        low("k:lang", 92, thai ? "EN" : "ไทย", nil); low("k:num", 92, marks ? (thai ? "กขค" : "abc") : "!123", nil)
        low("k:space", w - 92 * 2 - 84 * 2 - g * 4, nil, nil, dim: false); low("k:com", 84, ".com", nil); low("k:close", 84, nil, "keyboard.chevron.compact.down")
    }
    private func key(_ b: Board, _ id: String, _ r: CGRect, _ t: String?, _ icon: String?, dim: Bool, lit: Bool, size: CGFloat) {
        b.fill(r, 11, lit ? UIColor(hex: 0x3568F0) : UIColor(white: 1, alpha: dim ? 0.055 : 0.105))
        if let icon { b.symbol(icon, center: CGPoint(x: r.midX, y: r.midY), size: size) } else if let t { b.text(t, r, size: size, weight: .medium, color: UIColor(white: 1, alpha: 0.95), align: .center) }
        b.spot(id, r, 11)
    }
}
