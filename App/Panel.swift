import RealityKit
import ARKit
import UIKit

/// วัสดุที่ใช้ร่วมกันทั้งแอป
@MainActor final class Kit {
    static let shared = Kit()
    private var scrollBase: CustomMaterial?, pageBase: CustomMaterial?, filmBase: CustomMaterial?, iconBase: CustomMaterial?

    private init() {
        if let dev = MTLCreateSystemDefaultDevice(), let lib = dev.makeDefaultLibrary() {
            scrollBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "scrollSurface", in: lib), lightingModel: .unlit)
            pageBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "pageSurface", in: lib), lightingModel: .unlit)
            iconBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "iconSurface", in: lib), lightingModel: .unlit)
            filmBase = try? CustomMaterial(surfaceShader: CustomMaterial.SurfaceShader(named: "filmSurface", in: lib), lightingModel: .unlit)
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
    /// แผ่นทึบ ไม่โปร่งแสง ของที่วางทับจึงเรียงหน้าหลังถูกเสมอ
    static func solid(_ t: TextureResource) -> RealityKit.Material { var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); return m }
    static func picture(_ t: TextureResource) -> RealityKit.Material {
        var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); m.blending = .transparent(opacity: .init(floatLiteral: 1)); return m
    }
    static func flat(_ c: UIColor, _ alpha: Float) -> RealityKit.Material {
        var m = UnlitMaterial(color: c); m.blending = .transparent(opacity: .init(floatLiteral: alpha)); return m
    }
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
    var spots: [Spot] { drawn + extra }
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
    var hover: String?, hover2: String?
    private let glow2 = ModelEntity(), bar = ModelEntity(), corner = ModelEntity(), cover = ModelEntity()
    private var glow2ID: String?, coverLeft: Float = 0
    static let barSize = CGSize(width: 250, height: 40)
    var barRect: CGRect { CGRect(x: size.width / 2 - 125, y: size.height + 9, width: 250, height: 40) }
    var barEntity: Entity { bar }; var cornerEntity: Entity { corner }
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
    private static var barTexture: TextureResource?, cornerTexture: TextureResource?
    /// แถบจับกับปุ่มปิดใต้หน้าต่าง และมุมสำหรับย่อขยาย
    private func addBar() {
        let shade = UIColor(white: 0, alpha: 0.55).cgColor
        if Panel.barTexture == nil, let (cg, _) = Board.render(size: Panel.barSize, scale: 3, radius: 0, baked: false, rim: false, { b in
            b.ctx.setShadow(offset: .zero, blur: 6, color: shade)
            b.symbol("xmark", center: CGPoint(x: 36, y: 20), size: 13, color: UIColor(white: 1, alpha: 0.95), weight: .bold); b.fill(CGRect(x: 62, y: 16.5, width: 126, height: 7), 3.5, UIColor(white: 1, alpha: 0.92))
        }) { Panel.barTexture = Kit.texture(cg) }
        if Panel.cornerTexture == nil, let (cg, _) = Board.render(size: CGSize(width: 44, height: 44), scale: 3, radius: 0, baked: false, rim: false, { b in
            b.ctx.setShadow(offset: .zero, blur: 5, color: shade); b.ctx.setStrokeColor(UIColor(white: 1, alpha: 0.85).cgColor); b.ctx.setLineWidth(4.5); b.ctx.setLineCap(.round)
            b.ctx.addArc(center: CGPoint(x: 8, y: 8), radius: 22, startAngle: 0.25, endAngle: .pi / 2 - 0.25, clockwise: false); b.ctx.strokePath()
        }) { Panel.cornerTexture = Kit.texture(cg) }
        if let t = Panel.barTexture { bar.model = ModelComponent(mesh: .generatePlane(width: 0.25, height: 0.04), materials: [Kit.picture(t)]) }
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
        if !bare {
            let r = barRect; drawn += [Spot(id: "close", rect: CGRect(x: r.minX + 16, y: r.minY, width: 40, height: 40), radius: 20), Spot(id: "move", rect: CGRect(x: r.minX + 58, y: r.minY + 6, width: 134, height: 28), radius: 14)]
            if kind != .keys { drawn.append(Spot(id: "size", rect: cornerRect, radius: 22)) }
        }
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
        guard root.isEnabled, anchor != nil else { return nil }
        let inv = root.transformMatrix(relativeTo: nil).inverse
        let lo = inv * SIMD4<Float>(o, 1), ld = inv * SIMD4<Float>(d, 0)
        // มองจากด้านหลัง: ทั้งบานเป็นปุ่มเดียว กดแล้วหันมาหาเรา
        if ld.z > 1e-5, lo.z < 0, !bare {
            let t = -lo.z / ld.z, p = point(V3(lo.x + ld.x * t, lo.y + ld.y * t, 0) / scale), all = CGRect(origin: .zero, size: size)
            return all.contains(p) ? Hit(panel: self, point: p, distance: simd_length(d) * t, world: o + d * t, spot: Spot(id: "flip", rect: all, radius: radius), back: true) : nil
        }
        guard ld.z < -1e-5, lo.z > 0 else { return nil }
        let t = -lo.z / ld.z, l = V3(lo.x + ld.x * t, lo.y + ld.y * t, 0) / scale, p = point(l)
        let edge = kind == .keys ? 40 : slop // กดพลาดขอบแป้นพิมพ์นิดเดียว ต้องไม่ทะลุไปโดนลิงก์ในเว็บข้างหลัง
        guard CGRect(origin: .zero, size: size).insetBy(dx: -edge, dy: -edge).contains(p) || !bare && chrome && (barRect.insetBy(dx: -slop, dy: -slop).contains(p) || cornerRect.insetBy(dx: -slop, dy: -slop).contains(p)) else { return nil }
        return Hit(panel: self, point: p, distance: simd_length(d) * t, world: o + d * t, spot: spot(at: p, slop: slop, keep: keep))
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
    /// ขยับแบบนุ่มทุกเฟรม
    func animate(_ dt: Float) {
        let k = 1 - exp(-dt * 13)
        grow += (1 - grow) * k
        body.scale = V3(repeating: scale * grow)
        if let f = flyFrom { let r = max(0, 1 - grow) / 0.8; body.position = f * r; if r < 0.01 { flyFrom = nil; body.position = .zero } }
        if hover != glowID {
            glowID = hover
            if let h = hover, h != "scroll", h != "video", h != "web", !h.hasPrefix("app:"), let s = spots.first(where: { $0.id == h }) {
                glow.model = ModelComponent(mesh: Panel.shape(s), materials: [Kit.flat(.white, 0.20)])
                glow.position = local(CGPoint(x: s.rect.midX, y: s.rect.midY), z: 0.0025); glow.isEnabled = true
            } else { glow.isEnabled = false }
        }
        if hover2 != glow2ID {
            glow2ID = hover2
            if let h = hover2, let s = spots.first(where: { $0.id == h }) { glow2.model = ModelComponent(mesh: Panel.shape(s), materials: [Kit.flat(.white, 0.20)]); glow2.position = local(CGPoint(x: s.rect.midX, y: s.rect.midY), z: 0.0025); glow2.isEnabled = true } else { glow2.isEnabled = false }
        }
        if coverLeft > 0, let t = coverTexture {
            coverLeft -= dt; if coverLeft <= 0 { cover.isEnabled = false; coverTexture = nil; cover.model = nil } else if coverLeft < 0.25 { cover.model?.materials = [Kit.shared.icon(t, alpha: coverLeft / 0.25, blur: 0)] }
        }
        glow.scale = V3(repeating: pressed ? 0.95 : 1)
        if sparkLeft > 0 { sparkLeft -= dt; if sparkLeft <= 0 { spark.isEnabled = false } }
        tick?(dt)
    }
    /// เตรียมใช้ซ้ำ ให้แอนิเมชันเปิดเล่นใหม่
    private var flyFrom: V3?
    /// พุ่งออกมาจากไอคอนที่กด
    func fly(from: V3) { flyFrom = from; grow = 0.2 }
    func rewind() { grow = 0.8; hover = nil; hover2 = nil; pressed = false }
    func remove(from view: ARView) {
        anchor?.removeFromParent(); anchor = nil
        #if !targetEnvironment(simulator)
        if let a = arAnchor { view.session.remove(anchor: a) }
        #endif
        arAnchor = nil
    }
}
