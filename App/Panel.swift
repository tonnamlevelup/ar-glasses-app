import RealityKit
import ARKit
import UIKit

/// วัสดุที่ใช้ร่วมกันทั้งแอป
@MainActor final class Kit {
    static let shared = Kit()
    private var scrollBase: CustomMaterial?, pageBase: CustomMaterial?, filmBase: CustomMaterial?, iconBase: CustomMaterial?, haloBase: CustomMaterial?, pieceBase: CustomMaterial?

    private init() {
        if let dev = MTLCreateSystemDefaultDevice(), let lib = dev.makeDefaultLibrary() {
            scrollBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "scrollSurface", in: lib), lightingModel: .unlit)
            pageBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "pageSurface", in: lib), lightingModel: .unlit)
            iconBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "iconSurface", in: lib), lightingModel: .unlit)
            filmBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "filmSurface", in: lib), lightingModel: .unlit)
            haloBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "haloSurface", in: lib), lightingModel: .unlit)
            pieceBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "pieceSurface", in: lib), lightingModel: .unlit)
        }
    }
    static func texture(_ cg: CGImage, mips: Bool = true) -> TextureResource? {
        try? TextureResource.generate(from: cg, withName: nil, options: .init(semantic: .color, mipmapsMode: mips ? .allocateAndGenerateAll : .none))
    }
    func scroll(_ t: TextureResource, start: Float, span: Float) -> RealityKit.Material {
        if var m = scrollBase {
            m.baseColor.texture = CustomMaterial.Texture(t); m.custom.value = SIMD4<Float>(start, span, 0, 0)
            m.blending = .transparent(opacity: .init(scale: 1))
            return m
        }
        return Kit.picture(t)
    }
    /// หน้าเว็บ: ภาพใหม่กับภาพก่อนหน้า เลื่อนให้ต่อกันพอดี v = (เลื่อนภาพใหม่, เลื่อนภาพก่อน, แถบบนที่ตรึง, แถบล่างที่ตรึง)
    func page(_ now: TextureResource, _ before: TextureResource, _ v: SIMD4<Float>) -> RealityKit.Material {
        if var m = pageBase { m.baseColor.texture = CustomMaterial.Texture(now); m.custom.texture = CustomMaterial.Texture(before); m.custom.value = v; return m }
        var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(now)); return m
    }
    func film(_ t: TextureResource, from a: Float, to b: Float) -> RealityKit.Material {
        if var m = filmBase { m.baseColor.texture = CustomMaterial.Texture(t); m.custom.value = SIMD4<Float>(a, b, 0, 0); return m }
        var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); return m
    }
    func icon(_ t: TextureResource, alpha: Float, blur: Float) -> RealityKit.Material {
        if var m = iconBase { m.baseColor.texture = CustomMaterial.Texture(t); m.custom.value = SIMD4<Float>(alpha, blur, 0, 0); m.blending = .transparent(opacity: .init(scale: 1)); return m }
        var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); m.blending = .transparent(opacity: .init(floatLiteral: alpha)); return m
    }
    /// วงแหวนกับเงาของนิ้วบนหน้าต่าง v = (ระยะนิ้วเป็นเมตร, แรงกด 0–1, ทิศของนิ้ว, คลื่นตอนแตะ 0–1)
    func halo(_ v: SIMD4<Float>) -> RealityKit.Material? { guard var m = haloBase else { return nil }; m.custom.value = v; m.blending = .transparent(opacity: .init(scale: 1)); if #available(iOS 18.0, *) { m.writesDepth = false }; return m } // แผ่นนี้ใหญ่และเกือบทั้งแผ่นใส ถ้าเขียนความลึกจะเจาะไอคอนข้างๆ เป็นช่องสี่เหลี่ยม
    /// ส่วนหนึ่งของแผ่น ใช้วาดปุ่มที่กำลังจม box = กรอบเป็นสัดส่วนของแผ่น (ซ้าย บน กว้าง สูง)
    func piece(_ t: TextureResource, _ box: SIMD4<Float>) -> RealityKit.Material? { guard var m = pieceBase else { return nil }; m.baseColor.texture = CustomMaterial.Texture(t); m.custom.value = box; return m }
    /// แผ่นทึบ ไม่โปร่งแสง ของที่วางทับจึงเรียงหน้าหลังถูกเสมอ
    static func solid(_ t: TextureResource) -> RealityKit.Material { var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); return m }
    static func picture(_ t: TextureResource) -> RealityKit.Material {
        var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); m.blending = .transparent(opacity: .init(floatLiteral: 1)); return m
    }
    static func flat(_ c: UIColor, _ alpha: Float) -> RealityKit.Material {
        var m = UnlitMaterial(color: c); m.blending = .transparent(opacity: .init(floatLiteral: alpha)); if #available(iOS 18.0, *) { m.writesDepth = false }; return m
    }
    private static var veils: [Int: RealityKit.Material] = [:]
    /// แผ่นขาวโปร่งสำหรับไฮไลต์ปุ่ม 50 ระดับ เก็บไว้ใช้ซ้ำเพราะความสว่างเปลี่ยนแทบทุกเฟรม
    static func veil(_ alpha: Float) -> (Int, RealityKit.Material) { let k = Int((alpha * 50).rounded()); if let m = veils[k] { return (k, m) }; let m = flat(.white, Float(k) / 50); veils[k] = m; return (k, m) }
}

/// หน้าต่างหนึ่งบาน: แผ่นสีเข้ม มีแถบจับกับปุ่มปิดลอยอยู่ใต้หน้าต่าง
@MainActor final class Panel {
    static let unit: Float = 0.001 // 1 พอยต์ = 1 มม.
    let id = UUID()
    let kind: Kind
    /// ไม่มีแผ่นหลัง (หน้าแอป)
    let bare: Bool
    let tone: UIColor
    let size: CGSize
    let radius: CGFloat
    let root = Entity()
    let body = Entity()
    let draw: (Board) -> Void
    private var drawn: [Spot] = []
    /// ปุ่มที่ขยับได้หรือเปลี่ยนบ่อย ไม่ต้องวาดแผ่นใหม่
    var extra: [Spot] = []
    var spots: [Spot] { drawn + extra + frame }
    private var frame: [Spot] = []
    private let plate = ModelEntity()
    private let glow = ModelEntity()
    private let back = ModelEntity(), spark = ModelEntity()
    private var sparkLeft: Float = 0
    private var texture: TextureResource?, backTexture: TextureResource?
    private var glowID: String?
    var anchor: Entity?
    var arAnchor: ARAnchor?
    var scale: Float = 1
    private var grow: Float = 0.8
    /// ปุ่มที่กำลังเล็งหรือจ่อนิ้วอยู่ (มือละหนึ่งปุ่ม) heat = นิ้วใกล้แค่ไหน 0–1 ยิ่งใกล้ปุ่มยิ่งสว่าง
    var hover: String?, hover2: String?, heat: Float = 1, heat2: Float = 1, pressed2 = false
    private let glow2 = ModelEntity(), bar = ModelEntity(), corner = ModelEntity(), cover = ModelEntity()
    private var glow2ID: String?, coverLeft: Float = 0, dips = [Dip(), Dip()]
    /// อยู่ในระยะเอื้อม และที่เดิมกับขนาดเดิมก่อนถูกเรียกเข้ามา (stay = ผู้ใช้ส่งกลับไปเอง อย่าเรียกเข้ามาให้อีก)
    var close = false, home: (at: simd_float4x4, scale: Float)?, stay = false
    /// ถอยจางไปชั่วคราวตอนเปิดหน้าแอป เหมือนหน้าโฮมของ Vision Pro ไอคอนจะได้ไม่ซ้อนกับตัวหนังสือข้างหลัง fade = จางไปแค่ไหน 0–1
    var away = false
    private(set) var fade: Float = 0
    var shown: Bool { fade < 0.98 }
    static let barSize = CGSize(width: 250, height: 40)
    var barRect: CGRect { CGRect(x: size.width / 2 - 125, y: size.height + 9, width: 250, height: 40) }
    /// ซ่อนแถบจับชั่วคราวตอนมีแป้นพิมพ์วางทับอยู่ข้างหน้า
    var chrome = true { didSet { bar.isEnabled = chrome; corner.isEnabled = chrome } }
    private var cornerRect: CGRect { CGRect(x: size.width - 20, y: size.height - 20, width: 44, height: 44) }
    var pressed = false
    var tick: ((Float) -> Void)?

    init(kind: Kind, size: CGSize, radius: CGFloat = 28, bare: Bool = false, tone: UIColor = Board.dark, draw: @escaping (Board) -> Void) {
        self.kind = kind; self.size = size; self.radius = radius; self.bare = bare; self.tone = tone; self.draw = draw
        root.addChild(body); body.addChild(plate); body.addChild(glow)
        let mesh = MeshResource.generatePlane(width: Float(size.width) * Panel.unit, height: Float(size.height) * Panel.unit, cornerRadius: Float(radius) * Panel.unit)
        plate.model = ModelComponent(mesh: mesh, materials: [])
        glow.isEnabled = false; spark.isEnabled = false; body.addChild(spark); glow2.isEnabled = false; body.addChild(glow2); cover.isEnabled = false; body.addChild(cover)
        if bare { redraw(); animate(0); return }
        addBar()
        back.model = ModelComponent(mesh: mesh, materials: []); back.position.z = -0.003; back.orientation = simd_quatf(angle: .pi, axis: V3(0, 1, 0)); body.addChild(back)
        drawBack(); addShadow(); redraw(); animate(0)
    }
    private static var barTextures: [String: TextureResource] = [:], cornerTexture: TextureResource?
    /// ปุ่มขวาของแถบ: เรียกเข้ามาให้แตะ หรือส่งกลับไปไกล (ว่าง = ไม่มีปุ่มนี้)
    var reachIcon = "" { didSet { if reachIcon != oldValue, !bare { dressBar() } } }
    private func dressBar() {
        let shade = UIColor(white: 0, alpha: 0.55).cgColor, icon = reachIcon
        if Panel.barTextures[icon] == nil, let (cg, _) = Board.render(size: Panel.barSize, scale: 3, radius: 0, baked: false, rim: false, { b in
            b.ctx.setShadow(offset: .zero, blur: 6, color: shade)
            b.symbol("xmark", center: CGPoint(x: 36, y: 20), size: 13, color: UIColor(white: 1, alpha: 0.95), weight: .bold); b.fill(CGRect(x: 62, y: 16.5, width: 126, height: 7), 3.5, UIColor(white: 1, alpha: 0.92))
            if !icon.isEmpty { b.symbol(icon, center: CGPoint(x: 214, y: 20), size: 14, color: UIColor(white: 1, alpha: 0.95), weight: .bold) }
        }) { Panel.barTextures[icon] = Kit.texture(cg) }
        if let t = Panel.barTextures[icon] { bar.model = ModelComponent(mesh: bar.model?.mesh ?? .generatePlane(width: 0.25, height: 0.04), materials: [Kit.picture(t)]) }
        let r = barRect; frame = [Spot(id: "close", rect: CGRect(x: r.minX + 16, y: r.minY, width: 40, height: 40), radius: 20), Spot(id: "move", rect: CGRect(x: r.minX + 58, y: r.minY + 6, width: 134, height: 28), radius: 14)]
        if kind != .keys { frame.append(Spot(id: "size", rect: cornerRect, radius: 22)) }
        if !icon.isEmpty { frame.append(Spot(id: "reach", rect: CGRect(x: r.minX + 194, y: r.minY, width: 40, height: 40), radius: 20)) }
    }
    /// แถบจับกับปุ่มปิดใต้หน้าต่าง และมุมสำหรับย่อขยาย
    private func addBar() {
        let shade = UIColor(white: 0, alpha: 0.55).cgColor
        if Panel.cornerTexture == nil, let (cg, _) = Board.render(size: CGSize(width: 44, height: 44), scale: 3, radius: 0, baked: false, rim: false, { b in
            b.ctx.setShadow(offset: .zero, blur: 5, color: shade); b.ctx.setStrokeColor(UIColor(white: 1, alpha: 0.85).cgColor); b.ctx.setLineWidth(4.5); b.ctx.setLineCap(.round)
            b.ctx.addArc(center: CGPoint(x: 8, y: 8), radius: 22, startAngle: 0.25, endAngle: .pi / 2 - 0.25, clockwise: false); b.ctx.strokePath()
        }) { Panel.cornerTexture = Kit.texture(cg) }
        dressBar()
        if let t = Panel.cornerTexture { corner.model = ModelComponent(mesh: .generatePlane(width: 0.044, height: 0.044), materials: [Kit.picture(t)]) }
        bar.position = local(CGPoint(x: barRect.midX, y: barRect.midY)); corner.position = local(CGPoint(x: cornerRect.midX, y: cornerRect.midY)); body.addChild(bar); body.addChild(corner)
    }
    /// เปิดแอป: แผ่นมืดกับไอคอนตรงกลาง แล้วจางไปเป็นเนื้อหา
    func splash(_ item: AppItem, _ logo: UIImage?) {
        guard let (cg, _) = Board.render(size: size, scale: 1.2, radius: 0, baked: true, tone: UIColor(hex: 0x101217), rim: false, { b in
            let r = CGRect(x: size.width / 2 - 48, y: size.height / 2 - 48, width: 96, height: 96)
            b.ctx.setShadow(offset: .zero, blur: 60, color: UIColor(white: 1, alpha: 0.35).cgColor); b.fill(r, 48, .white); b.ctx.setShadow(offset: .zero, blur: 0, color: nil); item.face(b, r, logo)
        }), let t = Kit.texture(cg, mips: false) else { return }
        cover.model = ModelComponent(mesh: MeshResource.generatePlane(width: Float(size.width) * Panel.unit, height: Float(size.height) * Panel.unit, cornerRadius: Float(radius) * Panel.unit), materials: [Kit.shared.icon(t, alpha: 1, blur: 0)])
        coverTexture = t; cover.position.z = 0.006; cover.isEnabled = true; coverLeft = 0.75
    }
    private var coverTexture: TextureResource?
    /// ด้านหลังหน้าต่าง: ชื่อแอป ให้คนที่เดินอ้อมไปรู้ว่าเป็นบานไหน
    private func drawBack() {
        let c = CGPoint(x: size.width / 2, y: size.height / 2), low = size.height < 150
        guard let (cg, _) = Board.render(size: size, scale: 1.6, radius: radius, baked: true, tone: tone, { b in
            if low { b.text(kind.title, CGRect(origin: .zero, size: size), size: 22, weight: .semibold, color: UIColor(white: 1, alpha: 0.85), align: .center); return }
            let i = CGRect(x: c.x - 42, y: c.y - 78, width: 84, height: 84)
            b.gradient(i, 26, kind.tint, from: .zero, to: CGPoint(x: 1, y: 1)); b.rim(i, 26, strength: 0.7); b.symbol(kind.icon, center: CGPoint(x: i.midX, y: i.midY), size: 38)
            b.text(kind.title, CGRect(x: 0, y: c.y + 18, width: size.width, height: 36), size: 25, weight: .semibold, align: .center)
            b.text("จีบเพื่อให้หันมาทางนี้", CGRect(x: 0, y: c.y + 54, width: size.width, height: 28), size: 17, color: UIColor(white: 1, alpha: 0.72), align: .center)
        }) else { return }
        backTexture = Kit.texture(cg)
    }
    /// เงานุ่มด้านหลัง ช่วยให้หน้าต่างลอยออกจากฉาก
    private func addShadow() {
        let pad: CGFloat = 60, k: CGFloat = 0.25, big = CGSize(width: size.width + pad * 2, height: size.height + pad * 2)
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
        let img = UIGraphicsImageRenderer(size: CGSize(width: big.width * k, height: big.height * k), format: f).image { c in
            let r = CGRect(x: pad * k, y: pad * k, width: size.width * k, height: size.height * k), far: CGFloat = 4000
            c.cgContext.setShadow(offset: CGSize(width: far, height: pad * k * 0.18), blur: pad * k * 0.95, color: UIColor(red: 0.03, green: 0.01, blue: 0.08, alpha: 0.62).cgColor)
            UIColor.black.setFill(); UIBezierPath(roundedRect: r.offsetBy(dx: -far, dy: 0), cornerRadius: radius * k).fill()
        }
        guard let cg = img.cgImage, let t = Kit.texture(cg, mips: false) else { return }
        let e = ModelEntity(mesh: .generatePlane(width: Float(big.width) * Panel.unit, height: Float(big.height) * Panel.unit), materials: [Kit.picture(t)])
        // อยู่ห่างไปข้างหลังพอให้ระบบวาดก่อนแถบจับ ไม่อย่างนั้นแถบจะเจาะเงาเป็นช่องสี่เหลี่ยม
        e.position.z = -0.17; e.scale = V3(repeating: 1.12); body.addChild(e)
    }
    /// วาดเนื้อหาใหม่
    func redraw() {
        guard let (cg, s) = Board.render(size: size, scale: 2.4, radius: radius, baked: !bare, tone: tone, rim: !bare, draw) else { return }
        drawn = s
        if let t = texture { try? t.replace(withImage: cg, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)) }
        else { texture = Kit.texture(cg) }
        refresh()
    }
    func refresh() {
        if let t = texture { plate.model?.materials = [bare ? Kit.picture(t) : Kit.solid(t)] }
        if let t = backTexture { back.model?.materials = [Kit.solid(t)] }
    }

    func point(_ local: V3) -> CGPoint { CGPoint(x: CGFloat(local.x / Panel.unit) + size.width / 2, y: size.height / 2 - CGFloat(local.y / Panel.unit)) }
    func local(_ p: CGPoint, z: Float = 0) -> V3 { V3(Float(p.x - size.width / 2) * Panel.unit, Float(size.height / 2 - p.y) * Panel.unit, z) }

    struct Hit { let panel: Panel; let point: CGPoint; let distance: Float; let world: V3; let spot: Spot?; var back = false }
    /// ยิงเส้นไปที่หน้าต่าง slop = เผื่อขอบปุ่มกี่พอยต์
    func hit(_ o: V3, _ d: V3, slop: CGFloat, keep: String? = nil) -> Hit? {
        guard root.isEnabled, !away, anchor != nil, let (p, t, back) = plane(o, d) else { return nil }
        // มองจากด้านหลัง: ทั้งบานเป็นปุ่มเดียว กดแล้วหันมาหาเรา
        if back {
            let all = CGRect(origin: .zero, size: size); guard !bare, all.contains(p) else { return nil }
            return Hit(panel: self, point: p, distance: t, world: o + simd_normalize(d) * t, spot: Spot(id: "flip", rect: all, radius: radius), back: true)
        }
        let edge = kind == .keys ? 40 : slop // กดพลาดขอบแป้นพิมพ์นิดเดียว ต้องไม่ทะลุไปโดนลิงก์ในเว็บข้างหลัง
        guard CGRect(origin: .zero, size: size).insetBy(dx: -edge, dy: -edge).contains(p) || !bare && chrome && (barRect.insetBy(dx: -slop, dy: -slop).contains(p) || cornerRect.insetBy(dx: -slop, dy: -slop).contains(p)) else { return nil }
        return Hit(panel: self, point: p, distance: t, world: o + simd_normalize(d) * t, spot: spot(at: p, slop: slop, keep: keep))
    }
    /// จุดบนระนาบของหน้าต่างแม้จะเลยขอบไปแล้ว ใช้ตอนนิ้วแตะค้างอยู่
    func flat(_ o: V3, _ d: V3) -> Hit? {
        guard anchor != nil, !away, let (p, t, back) = plane(o, d), !back else { return nil }
        return Hit(panel: self, point: p, distance: t, world: o + simd_normalize(d) * t, spot: nil)
    }
    /// จุดที่เส้นนี้ตัดระนาบ (พอยต์) ระยะ (เมตร) และมองจากด้านหลังหรือเปล่า
    private func plane(_ o: V3, _ d: V3) -> (CGPoint, Float, Bool)? {
        let inv = root.transformMatrix(relativeTo: nil).inverse, lo = inv * SIMD4<Float>(o, 1), ld = inv * SIMD4<Float>(d, 0)
        guard abs(ld.z) > 1e-5 else { return nil }
        let t = -lo.z / ld.z; guard t > 0 else { return nil }
        return (point(V3(lo.x + ld.x * t, lo.y + ld.y * t, 0) / scale), simd_length(d) * t, lo.z < 0)
    }
    /// ปุ่มที่ใกล้จุดนั้นที่สุด ปุ่มเดิม (keep) ได้เปรียบเล็กน้อย จะได้ไม่สลับไปมาตรงรอยต่อ
    func spot(at p: CGPoint, slop: CGFloat, keep: String? = nil) -> Spot? {
        var best: Spot?, score = CGFloat.greatestFiniteMagnitude
        for s in spots {
            let dx = max(s.rect.minX - p.x, 0, p.x - s.rect.maxX), dy = max(s.rect.minY - p.y, 0, p.y - s.rect.maxY), out = hypot(dx, dy)
            let same = s.id == keep
            let small = max(0, 46 - min(s.rect.width, s.rect.height)) * 0.5 // ปุ่มเล็กเผื่อขอบให้มากขึ้น
            guard out <= (same ? slop * 1.7 : slop) + small else { continue }
            let q = out * 3 + hypot(p.x - s.rect.midX, p.y - s.rect.midY) * 0.05 + (s.rect.width * s.rect.height) * 0.0002 - (same ? 14 : 0)
            if q < score { score = q; best = s }
        }
        return best
    }
    private static var shapes: [String: MeshResource] = [:]
    /// รูปทรงปุ่ม เก็บไว้ใช้ซ้ำ ไม่ต้องสร้างใหม่ทุกครั้งที่เล็งเปลี่ยนปุ่ม
    private static func shape(_ s: Spot) -> MeshResource {
        let r = min(s.radius, min(s.rect.width, s.rect.height) / 2), id = "\(Int(s.rect.width * 4)),\(Int(s.rect.height * 4)),\(Int(r))"
        if let m = shapes[id] { return m }
        let m = MeshResource.generatePlane(width: Float(s.rect.width) * Panel.unit, height: Float(s.rect.height) * Panel.unit, cornerRadius: Float(r) * Panel.unit)
        shapes[id] = m; return m
    }
    /// ปุ่มวาบตอนถูกกด ให้รู้ว่ากดโดนตัวไหน
    func flash(_ id: String) {
        guard let s = spots.first(where: { $0.id == id }) else { return }
        spark.model = ModelComponent(mesh: Panel.shape(s), materials: [Kit.flat(.white, 0.5)])
        spark.position = local(CGPoint(x: s.rect.midX, y: s.rect.midY), z: 0.003); spark.isEnabled = true; sparkLeft = 0.17
    }
    /// ตาอยู่ที่ไหน และวาดหน้าต่างให้ลึกกว่าที่จริงกี่เท่าตามแนวสายตา ขนาดที่เห็นเท่าเดิม ใช้ตอน ARKit ตัดรูปมือ: ค่าลึกของมือหยาบ นิ้วที่ใกล้แผ่นจะได้ไม่ถูกบัง
    var recess: (eye: V3, k: Float)?
    /// ตำแหน่งจริงของแผ่น แถบจับ และมุม ในห้อง ไม่รวมที่ถูกวางให้ลึกขึ้น
    var frameAt: simd_float4x4 { recess == nil ? body.transformMatrix(relativeTo: nil) : root.transformMatrix(relativeTo: nil) * nominal }
    var barAt: simd_float4x4 { frameAt * bar.transform.matrix }
    var cornerAt: simd_float4x4 { frameAt * corner.transform.matrix }
    private var nominal = matrix_identity_float4x4
    /// ขยับแบบนุ่มทุกเฟรม
    func animate(_ dt: Float) {
        let k = 1 - exp(-dt * 13)
        grow += (1 - grow) * k
        body.scale = V3(repeating: scale * grow)
        if let f = flyFrom { let r = max(0, 1 - grow) / 0.8; body.position = f * r; if r < 0.01 { flyFrom = nil; body.position = .zero } }
        if let g = slide {
            let left = max(0, g.left - dt / 0.38), r = left * left * (3 - 2 * left); slide = left > 0 ? (g.from, g.ratio, left) : nil
            body.position = g.from * r; body.scale = V3(repeating: scale * grow * (1 + (g.ratio - 1) * r))
        } else if flyFrom == nil { body.position = .zero }
        if away || fade > 0 { dissolve(dt) }
        nominal = body.transform.matrix
        if let c = recess, c.k > 1.001 { let at = root.position(relativeTo: nil); body.position = body.position * c.k + root.convert(direction: (at - c.eye) * (c.k - 1), from: nil); body.scale *= c.k }
        light(glow, hover, pressed ? 0.34 : 0.07 + 0.17 * heat, &glowID, &glowLevel); light(glow2, hover2, pressed2 ? 0.34 : 0.07 + 0.17 * heat2, &glow2ID, &glow2Level)
        press(0, pressed ? hover : nil, dt); press(1, pressed2 ? hover2 : nil, dt)
        if coverLeft > 0, let t = coverTexture {
            coverLeft -= dt; if coverLeft <= 0 { cover.isEnabled = false; coverTexture = nil; cover.model = nil } else if coverLeft < 0.25 { cover.model?.materials = [Kit.shared.icon(t, alpha: coverLeft / 0.25, blur: 0)] }
        }
        glow.scale = V3(repeating: 1 - 0.07 * dips[0].amount); glow2.scale = V3(repeating: 1 - 0.07 * dips[1].amount)
        if sparkLeft > 0 { sparkLeft -= dt; if sparkLeft <= 0 { spark.isEnabled = false } }
        tick?(dt)
    }
    private func dissolve(_ dt: Float) {
        let to: Float = away ? 1 : 0; fade += (to - fade) * (1 - exp(-dt * 17)); if abs(to - fade) < 0.02 { fade = to }
        body.isEnabled = shown; body.scale *= 1 - 0.07 * fade
        if #available(iOS 18.0, *) { if fade > 0 { body.components.set(OpacityComponent(opacity: 1 - fade)) } else { body.components.remove(OpacityComponent.self) } }
    }
    private var glowLevel = -1, glow2Level = -1
    private static let quiet: Set<String> = ["scroll", "video", "web"]
    private func light(_ e: ModelEntity, _ id: String?, _ alpha: Float, _ shown: inout String?, _ level: inout Int) {
        guard let id, !Panel.quiet.contains(id), !id.hasPrefix("app:") else { if shown != nil { shown = nil; e.isEnabled = false }; return }
        let (k, m) = Kit.veil(alpha)
        if id != shown {
            guard let s = spots.first(where: { $0.id == id }) else { shown = nil; e.isEnabled = false; return }
            shown = id; level = k; e.model = ModelComponent(mesh: Panel.shape(s), materials: [m]); e.position = local(CGPoint(x: s.rect.midX, y: s.rect.midY), z: 0.0025); e.isEnabled = true
        } else if k != level { level = k; e.model?.materials = [m] }
    }
    /// ปุ่มที่กำลังจม: แผ่นสีพื้นปิดปุ่มเดิมไว้ แล้ววาดปุ่มที่เล็กลงทับ ปล่อยแล้วเด้งกลับ
    private struct Dip { let hole = ModelEntity(), piece = ModelEntity(); var id: String?, amount: Float = 0 }
    private func press(_ i: Int, _ id: String?, _ dt: Float) {
        if let id, id != dips[i].id, !bare, let t = texture, let s = drawn.first(where: { $0.id == id }), !Panel.quiet.contains(id), CGRect(origin: .zero, size: size).contains(s.rect),
           let m = Kit.shared.piece(t, SIMD4<Float>(Float(s.rect.minX / size.width), Float(s.rect.minY / size.height), Float(s.rect.width / size.width), Float(s.rect.height / size.height))) {
            let d = dips[i], mesh = Panel.shape(s), at = CGPoint(x: s.rect.midX, y: s.rect.midY); if d.hole.parent == nil { body.addChild(d.hole); body.addChild(d.piece) }
            d.hole.model = ModelComponent(mesh: mesh, materials: [UnlitMaterial(color: tone)]); d.piece.model = ModelComponent(mesh: mesh, materials: [m])
            d.hole.position = local(at, z: 0.0008); d.piece.position = local(at, z: 0.0014); dips[i].id = id; dips[i].amount = 0
        }
        let on = id != nil && id == dips[i].id || id != nil && bare
        dips[i].amount += ((on ? 1 : 0) - dips[i].amount) * (1 - exp(-dt * (on ? 45 : 16)))
        guard dips[i].id != nil else { return }
        let show = dips[i].amount > 0.02; dips[i].hole.isEnabled = show; dips[i].piece.isEnabled = show
        if show { dips[i].piece.scale = V3(repeating: 1 - 0.07 * dips[i].amount) } else if !on { dips[i].id = nil }
    }
    /// เตรียมใช้ซ้ำ ให้แอนิเมชันเปิดเล่นใหม่
    private var flyFrom: V3?, slide: (from: V3, ratio: Float, left: Float)?
    /// พุ่งออกมาจากไอคอนที่กด
    func fly(from: V3) { flyFrom = from; grow = 0.2 }
    /// ย้ายที่ไปแล้ว ค่อยๆ เลื่อนจากที่เดิมมา from = ที่เดิมในห้อง was = ขนาดเดิม
    func glide(from: V3, was: Float) { slide = (root.convert(position: from, from: nil), was / max(0.01, scale), 1); grow = 1; flyFrom = nil }
    func rewind() { grow = 0.8; hover = nil; hover2 = nil; pressed = false; pressed2 = false; slide = nil }
    func remove(from view: ARView) {
        anchor?.removeFromParent(); anchor = nil
        #if !targetEnvironment(simulator)
        if let a = arAnchor { view.session.remove(anchor: a) }
        #endif
        arAnchor = nil
    }
}
