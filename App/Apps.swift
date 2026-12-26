import UIKit
import RealityKit

/// แอปหนึ่งตัวบนหน้าแอป: แอปในเครื่องนี้ หรือเว็บที่เปิดในหน้าต่าง
struct AppItem {
    enum Go { case kind(Kind), site(String) }
    let id: String, name: String, go: Go, symbol: String, colors: [UInt32]; var own = false
    /// เว็บที่จะไปขอไอคอน (own = เว็บย่อยที่ใช้ไอคอนรวมกันจนแยกไม่ออก ใช้สัญลักษณ์ของเราแทน)
    var host: String? { if !own, case .site(let u) = go { return URL(string: u)?.host }; return nil }
    static func app(_ k: Kind, _ symbol: String? = nil) -> AppItem { AppItem(id: k.rawValue, name: k.title, go: .kind(k), symbol: symbol ?? k.icon, colors: []) }
    static func site(_ name: String, _ url: String, _ symbol: String, _ c: UInt32, own: Bool = false) -> AppItem { AppItem(id: name, name: name, go: .site(url), symbol: symbol, colors: [c], own: own) }
    /// สามแถว แถวกลางเหลื่อมครึ่งช่องแบบรังผึ้ง
    static let rows: [[AppItem]] = [
        [app(.web, "safari.fill"), app(.settings, "gearshape.fill"), site("Spotify", "https://open.spotify.com", "music.note", 0x1E9E55), site("Twitch", "https://m.twitch.tv", "gamecontroller.fill", 0x7A4FD0), app(.script), site("Gmail", "https://mail.google.com", "envelope.fill", 0xC94F43, own: true), site("ปฏิทิน", "https://calendar.google.com", "calendar", 0x3E78D6, own: true), site("ไดรฟ์", "https://drive.google.com", "externaldrive.fill", 0x3B9C68, own: true), app(.weather)],
        [site("YouTube", "https://m.youtube.com", "play.fill", 0xC63A33), site("TikTok", "https://www.tiktok.com", "music.quarternote.3", 0x2A2D36), site("Instagram", "https://www.instagram.com", "camera.fill", 0xC2478A), site("Facebook", "https://m.facebook.com", "person.2.fill", 0x3C6FCB), site("Threads", "https://www.threads.net", "at", 0x24262D), app(.worlds), app(.media), site("Notion", "https://www.notion.so", "doc.text.fill", 0x4A4D57), site("Pinterest", "https://www.pinterest.com", "pin.fill", 0xB93A3F), app(.globe)],
        [site("X", "https://x.com", "bubble.left.fill", 0x1F2229), site("Discord", "https://discord.com/app", "headphones", 0x5661C9), site("Reddit", "https://www.reddit.com", "text.bubble.fill", 0xD0592F), site("ChatGPT", "https://chatgpt.com", "sparkles", 0x3F8F7B), site("Gemini", "https://gemini.google.com", "sparkle", 0x4B78D8), site("Claude", "https://claude.ai", "asterisk", 0xC6714F), site("วิกิพีเดีย", "https://th.m.wikipedia.org", "book.fill", 0x5B606C), app(.timer), app(.vr)]
    ]
    static func find(_ id: String) -> AppItem? { rows.joined().first { $0.id == id } }

    static let tile = CGSize(width: 104, height: 100), disc = CGRect(x: 16, y: 2, width: 72, height: 72)
    func draw(_ logo: UIImage?, scale: CGFloat = 2.8) -> CGImage? {
        Board.render(size: AppItem.tile, scale: scale, radius: 0, baked: false, rim: false) { b in
            face(b, AppItem.disc, logo)
            b.ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 5, color: UIColor(white: 0, alpha: 0.95).cgColor)
            b.text(name, CGRect(x: 0, y: 79, width: 104, height: 20), size: 13.5, weight: .semibold, align: .center)
        }?.0
    }
    /// วงกลมของแอป: ใช้ไอคอนที่เว็บนั้นประกาศไว้เอง ถ้ายังโหลดไม่ได้ใช้สัญลักษณ์กลางๆ ไปก่อน
    func face(_ b: Board, _ r: CGRect, _ logo: UIImage?) {
        let rad = r.width / 2
        if let logo, AppItem.full(logo) { b.image(logo, in: r, radius: rad) }
        else if let logo { b.fill(r, rad, .white); b.image(logo, in: r.insetBy(dx: r.width * 0.2, dy: r.width * 0.2), radius: 0) }
        else {
            var c = colors.map { UIColor(hex: $0) }; if case .kind(let k) = go { c = k.tint }; if c.count == 1 { c.append(c[0]) }
            b.gradient(r, rad, c, from: .zero, to: CGPoint(x: 1, y: 1)); b.symbol(symbol, center: CGPoint(x: r.midX, y: r.midY), size: r.width * 0.4)
        }
        b.stroke(r.insetBy(dx: 0.6, dy: 0.6), rad, UIColor(white: 1, alpha: 0.16), 1)
    }
    /// ไอคอนที่ทึบเต็มมุม ขยายให้เต็มวงกลมได้เลย
    private static func full(_ i: UIImage) -> Bool {
        guard let cg = i.cgImage else { return false }
        var px = [UInt8](repeating: 0, count: 256)
        guard let c = CGContext(data: &px, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return [4 * 1, 4 * 6, 32 * 1, 32 * 6, 32 * 1 + 28, 32 * 6 + 28].allSatisfy { px[$0 + 3] > 200 }
    }
    /// ไอคอนของเว็บ เก็บไว้ในเครื่องหลังโหลดครั้งแรก
    func logo() async -> UIImage? {
        guard let host, let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let file = dir.appendingPathComponent("icon-\(host).png")
        if let d = try? Data(contentsOf: file), let i = UIImage(data: d) { return i }
        guard let u = URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\(host)"), let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200, let i = UIImage(data: d), i.size.width * i.scale >= 32 else { return nil }
        try? d.write(to: file); return i
    }
}

/// หน้าแอปลอยกลางอากาศ: ไอคอนกลมสามแถว จีบค้างแล้วลากไปข้างๆ เพื่อเลื่อน
@MainActor final class Launcher {
    static let pitch: CGFloat = 104, row: CGFloat = 114, left: CGFloat = 66, cols: CGFloat = 5
    static let size = CGSize(width: left * 2 + pitch * cols, height: row * 3 + 56)
    private struct Icon { let item: AppItem, row: Int, col: Int, body: ModelEntity; var texture: TextureResource?, key = SIMD2<Float>(-1, -1), grow: Float = 1; var spot: String { "app:" + item.id } }
    private var icons: [Icon] = []
    private(set) lazy var panel = Panel(kind: .apps, size: Launcher.size, radius: 30, bare: true) { [weak self] b in self?.draw(b) }
    private var glide = Glide(), goal: CGFloat?, dragging = false, age: Float = 0, fade: Float = 1, closing = false
    private(set) var pos: CGFloat = 0
    private let span: CGFloat
    var onClosed: (() -> Void)?
    /// จำนวนหน้าต่างจากครั้งก่อนที่เปิดคืนได้
    var earlier = 0
    func trim() { if panel.anchor == nil { logos = logos.filter { _ in false } } }
    var isOpen: Bool { panel.anchor != nil && !closing }

    init() {
        let n = AppItem.rows.map { CGFloat($0.count) }
        span = max(0, max(n[1] - Launcher.cols, max(n[0], n[2]) - Launcher.cols + 1)) * Launcher.pitch
        let mesh = MeshResource.generatePlane(width: Float(AppItem.tile.width) * Panel.unit, height: Float(AppItem.tile.height) * Panel.unit)
        for (r, line) in AppItem.rows.enumerated() { for (c, a) in line.enumerated() {
            let e = ModelEntity(mesh: mesh, materials: []); e.isEnabled = false; panel.body.addChild(e); icons.append(Icon(item: a, row: r, col: c, body: e))
        } }
        Task { await load() }
    }
    /// วาดไอคอนทีละตัวนอกเธรดหลัก แล้วค่อยเติมไอคอนจริงของแต่ละเว็บ
    private func load() async {
        for i in icons.indices { await paint(i, nil) }
        for i in icons.indices { let a = icons[i].item; if a.host != nil, let l = await a.logo() { await paint(i, l) } }
    }
    private func paint(_ i: Int, _ logo: UIImage?) async {
        let a = icons[i].item, cg = await Task.detached(priority: .userInitiated) { a.draw(logo) }.value
        guard let cg, let t = Kit.texture(cg) else { return }
        icons[i].texture = t; icons[i].key = SIMD2(-1, -1); logos[a.id] = logo
    }
    private(set) var logos: [String: UIImage] = [:]

    func open() { age = 0; fade = 1; closing = false; dragging = false; goal = nil; glide.sync(pos); panel.rewind(); panel.redraw() }
    func close() { if panel.anchor != nil { closing = true; panel.extra = [] } }

    // MARK: เลื่อน
    func grab(slip: CGFloat = 0) { glide.sync(pos); glide.grab(); glide.slip(slip); goal = nil; dragging = true }
    func drag(_ d: CGFloat, _ t: Double) { glide.drag(d, t) }
    /// ปล่อยแล้วไหลไปหยุดตรงช่องพอดี
    func release(_ t: Double) {
        guard dragging else { return }
        dragging = false; glide.letGo(t)
        goal = min(span, max(0, ((glide.pos + glide.speed * 0.3) / Launcher.pitch).rounded() * Launcher.pitch)); glide.stop()
    }
    var moving: Bool { dragging || goal != nil }

    func step(_ dt: Float) {
        guard panel.anchor != nil else { return }
        age += dt
        if closing { fade = max(0, fade - dt / 0.16); if fade == 0 { closing = false; icons.forEach { $0.body.isEnabled = false }; onClosed?(); return } }
        if dragging { glide.step(CGFloat(dt), -Launcher.pitch * 0.6, span + Launcher.pitch * 0.6); pos = glide.pos }
        else if let g = goal { pos += (g - pos) * CGFloat(1 - exp(-dt * 9)); if abs(g - pos) < 0.3 { pos = g; goal = nil } }
        let L = Launcher.left, R = L + Launcher.pitch * Launcher.cols, mid = (L + R) / 2, k = 1 - exp(-dt * 16)
        var list: [Spot] = []
        for i in icons.indices {
            let c = icons[i], x = L + Launcher.pitch * (CGFloat(c.col) + (c.row == 1 ? 0.5 : 1)) - pos, y = 42 + CGFloat(c.row) * Launcher.row
            let edge = Float(min(x - L, R - x) / (Launcher.pitch * 0.5)), a = Launcher.ease((edge - 0.1) / 0.85)
            guard a > 0.01, let t = c.texture else { c.body.isEnabled = false; continue }
            // เด้งขึ้นมาทีละตัวจากตรงกลาง
            let wait = Float(hypot(x - mid, CGFloat(c.row - 1) * Launcher.row) / Launcher.pitch) * 0.045, s = max(0, min(1, (age - wait) / 0.36)), q = s - 1, pop = 1 + 2.4 * q * q * q + 1.4 * q * q
            let hot = panel.hover == c.spot, want: Float = hot ? (panel.pressed ? 0.97 : 1.13) : 1
            icons[i].grow += (want - c.grow) * k
            let alpha = a * min(1, s * 1.8) * fade
            c.body.isEnabled = alpha > 0.02
            c.body.position = panel.local(CGPoint(x: x, y: y + 12), z: 0.002 + 0.012 * max(0, min(1, (icons[i].grow - 1) / 0.13))) // ตัวที่เล็งนูนเข้าหาเรา พอนิ้วกดก็จมลงไปกับนิ้ว
            c.body.scale = V3(repeating: max(0.01, (0.72 + 0.28 * a) * (0.45 + 0.55 * pop) * icons[i].grow))
            let key = SIMD2((alpha * 40).rounded() / 40, ((1 - a) * 20).rounded() / 20)
            if key != c.key { icons[i].key = key; c.body.model?.materials = [Kit.shared.icon(t, alpha: key.x, blur: key.y * 3.4)] }
            if a > 0.55, !closing { list.append(Spot(id: c.spot, rect: CGRect(x: x - 42, y: y - 42, width: 84, height: 84), radius: 42)) }
        }
        panel.extra = closing ? [] : list
    }
    private static func ease(_ v: Float) -> Float { let t = max(0, min(1, v)); return t * t * (3 - 2 * t) }
    /// จุดกลางของไอคอนในห้อง ใช้เป็นจุดที่หน้าต่างพุ่งออกมา
    func spotPosition(_ id: String) -> V3? { icons.first { $0.item.id == id }.map { $0.body.position(relativeTo: nil) } }
    /// แผ่นที่มองเห็นอยู่ ใช้คิดระยะลึกในโหมด VR
    func planes() -> [(Entity, Float, Float)] { icons.filter { $0.body.isEnabled }.map { ($0.body, 0.076, 0.1) } }

    private func draw(_ b: Board) {
        let h = Launcher.row * 3, pill = CGRect(x: 4, y: h / 2 - 78, width: 46, height: 144), dark = UIColor(white: 0.10, alpha: 0.62)
        b.fill(pill, 23, dark); b.stroke(pill.insetBy(dx: 0.5, dy: 0.5), 23, UIColor(white: 1, alpha: 0.12), 1)
        let dim = Prefs.shared.dim
        for (i, s) in [("roomdim", dim < 0.1 ? "sun.max.fill" : dim < 0.5 ? "sun.min.fill" : "moon.fill"), ("aimmode", Prefs.shared.gaze ? "eye.fill" : "hand.point.up.left.fill"), ("worldlist", "mountain.2.fill")].enumerated() {
            let r = CGRect(x: 6, y: pill.minY + 6 + CGFloat(i) * 44, width: 42, height: 44); b.symbol(s.1, center: CGPoint(x: r.midX, y: r.midY), size: 17); b.spot(s.0, r.insetBy(dx: 1, dy: 2), 20)
        }
        let w = Launcher.size.width, c = CGRect(x: w / 2 - 46, y: h + 12, width: 92, height: 34), soft = UIColor(white: 1, alpha: 0.85)
        b.fill(c, 17, dark); b.symbol("xmark", center: CGPoint(x: c.minX + 24, y: c.midY), size: 12); b.text("ปิด", CGRect(x: c.minX + 38, y: c.minY, width: 46, height: 34), size: 15, weight: .semibold); b.spot("appsclose", c, 17)
        // ซ้าย: เวลากับแบตเตอรี่ ขวา: เปิดหน้าต่างครั้งก่อน หรือฝึกใช้มือ
        let l = CGRect(x: c.minX - 168, y: c.minY, width: 156, height: 34), level = UIDevice.current.batteryLevel
        b.fill(l, 17, dark); b.text(Engine.time() + (level >= 0 ? "  ·  แบต \(Int((level * 100).rounded()))%" : ""), l, size: 14.5, weight: .medium, color: soft, align: .center)
        let r = CGRect(x: c.maxX + 12, y: c.minY, width: 156, height: 34), back = earlier > 0
        b.fill(r, 17, dark); b.symbol(back ? "arrow.uturn.backward" : "hand.point.up.left.fill", center: CGPoint(x: r.minX + 22, y: r.midY), size: 13, color: soft)
        b.text(back ? "เปิดหน้าต่างเดิม" : "ฝึกใช้มือ", CGRect(x: r.minX + 38, y: r.minY, width: 114, height: 34), size: 14.5, weight: .semibold, color: soft); b.spot(back ? "reopen" : "coach", r, 17)
    }
}
