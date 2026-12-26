import Metal
import QuartzCore
import RealityKit
import UIKit
import simd

/// ที่วาดของในแอปตอนที่ ARKit พักอยู่ (โหมดกล้องอัลตร้าไวด์)
@MainActor protocol Easel: AnyObject {
    /// ของทุกชิ้นที่จะวาดต้องอยู่ใต้ตัวนี้
    var base: Entity { get }
    /// สาเหตุที่วาดต่อไม่ได้ (nil = ปกติ)
    var trouble: String? { get }
    /// วาดออกจอได้แล้วหรือยัง
    var live: Bool { get }
    /// วาดแยกให้ตาซ้ายกับตาขวาคนละภาพ หน้าต่างที่ซ้อนกันจะบังกันถูกทั้งสองตา ปิดเองถ้าเครื่องนี้วาดสองรอบไม่ได้
    var pair: Bool { get set }
    /// เริ่มเดินเฟรม each = ขยับของก่อนวาด (วินาทีที่ผ่านไป)
    func begin(_ each: @escaping (Float) -> Void)
    func end()
    func resize(_ view: CGSize, scale: CGFloat)
    func backdrop(_ c: UIColor?)
    /// วางกล้อง half = tan ของครึ่งมุมแนวนอน
    func place(_ eye: SIMD3<Float>, _ turn: simd_quatf, half: Float)
}

/// วาดด้วย RealityRenderer ลงภาพของเราเอง แล้วส่งให้ตัววาดสองตา
///
/// เดิมใช้ ARView อีกตัวแบบไม่มี ARKit แต่บน iOS 27 แค่ตั้ง renderCallbacks ให้ ARView แบบนั้น ระบบก็ปิดแอปทันที
/// ทางนี้ไม่ต้องใช้คำสั่งนั้นเลย และคุมมุมกล้องกับจังหวะเองได้ทั้งหมด
@available(iOS 18.0, *) @MainActor final class Canvas: NSObject, Easel {
    /// ภาพสามใบที่ใช้วนกัน แตะจากหลายเธรด
    private final class Slots: @unchecked Sendable {
        private let lock = NSLock(); private var busy = [false, false, false], _card: Card?, _bad: String?, _at = 0.0
        private func safe<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
        var card: Card? { safe { _card } }; var bad: String? { safe { _bad } }; var at: Double { safe { _at } }
        func take() -> Int? { safe { guard let i = busy.firstIndex(of: false) else { return nil }; busy[i] = true; return i } }
        func give(_ i: Int) { let t = CACurrentMediaTime(); safe { busy[i] = false; _at = t } }
        func wake(_ t: Double) { safe { _at = t } }
        func pass(_ c: Card) { safe { if _card == nil { _card = c } } }
        func fail(_ s: String) { safe { if _bad == nil { _bad = s } } }
    }
    /// รอให้ภาพของตาทั้งสองข้างเสร็จก่อน
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock(); private var left: Int
        init(_ n: Int) { left = n }
        func pass() -> Bool { lock.lock(); defer { lock.unlock() }; left -= 1; return left == 0 }
    }
    enum Fault: Error { case noGPU }
    let base = Entity()
    private(set) var live = false
    var pair: Bool { get { two } set { let v = newValue && !cannot; if v != two { two = v; if ring.count == 3 { let t = ring[0][0]; size(t.width, t.height) } } } }
    private var two = false, cannot = false
    private let painter: RealityRenderer, device: any MTLDevice, queue: any MTLCommandQueue, screen: StereoRenderer
    private let camera = PerspectiveCamera(), slots = Slots(), out = DispatchQueue(label: "canvas.out", qos: .userInteractive)
    /// ภาพสามชุดที่ใช้วนกัน ชุดละหนึ่งใบ (วาดจากกลางตา) หรือสองใบ (ตาซ้าย ตาขวา)
    private var ring: [[any MTLTexture]] = [], head = (at: SIMD3<Float>(), turn: simd_quatf(angle: 0, axis: [0, 1, 0]))
    private var tests: [(any MTLTexture, any MTLBuffer)] = [], link: CADisplayLink?, each: ((Float) -> Void)?
    private var last = 0.0, tries = 0, half: Float = 1.33

    init(_ s: StereoRenderer) throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw Fault.noGPU }
        painter = try RealityRenderer(); device = d; queue = q; screen = s
        super.init()
        painter.cameraSettings.isToneMappingEnabled = false; painter.cameraSettings.antialiasing = .multisample4X; backdrop(nil)
        base.addChild(camera); camera.camera.near = 0.02; camera.camera.far = 900; camera.camera.fieldOfViewOrientation = .vertical
        // ตัววาดนี้ไม่มีแสงมาให้เหมือน ARView ของที่ใช้แสง (ลูกโลก) จะดำสนิท จึงติดไฟไว้กับหัว หันไปทางไหนก็สว่างเท่ากัน
        for (up, side, lux) in [(Float(-0.6), Float(-0.55), Float(1500)), (0.35, 0.8, 700)] { let l = DirectionalLight(); l.light.intensity = lux; l.orientation = simd_quatf(angle: side, axis: [0, 1, 0]) * simd_quatf(angle: up, axis: [1, 0, 0]); camera.addChild(l) }
        // ฉากทดสอบ: มุมแนวตั้ง 90 องศา ของอยู่ห่าง 2 เมตร ภาพจึงสูง 4 เมตรพอดี
        let test = Entity(), eye = PerspectiveCamera(), wide = Float(Card.width) / Float(Card.height); eye.camera.fieldOfViewInDegrees = 90; eye.camera.fieldOfViewOrientation = .vertical
        let grey = ModelEntity(mesh: .generatePlane(width: 4 * wide * Card.share, height: 4 * Card.share), materials: [UnlitMaterial(color: UIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))]); grey.position = [0, 0, -2]
        let dot = ModelEntity(mesh: .generatePlane(width: 0.5, height: 0.5), materials: [UnlitMaterial(color: UIColor(red: 1, green: 1, blue: 1, alpha: 1))]); dot.position = [2 * wide * Card.dot, 2 * Card.dot, -2]
        let red = ModelEntity(mesh: .generatePlane(width: 0.4, height: 0.4), materials: [UnlitMaterial(color: UIColor(red: 1, green: 0, blue: 0, alpha: 1))]); red.position = [2 * wide * Card.red, 2 * Card.red, -1.99]
        for e in [eye, grey, dot, red] { test.addChild(e) }; painter.entities.append(test); painter.activeCamera = eye
        for _ in 0..<3 { if let t = texture(Card.width, Card.height), let b = d.makeBuffer(length: Card.width * Card.height * 4, options: .storageModeShared) { tests.append((t, b)) } }
        guard tests.count == 3 else { throw Fault.noGPU }
    }
    private func texture(_ w: Int, _ h: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private; return device.makeTexture(descriptor: d)
    }

    func begin(_ f: @escaping (Float) -> Void) {
        end(); each = f; let l = CADisplayLink(target: self, selector: #selector(paintFrame)); l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60); l.add(to: .main, forMode: .common); link = l
    }
    func end() { link?.invalidate(); link = nil; each = nil; last = 0 }
    func resize(_ view: CGSize, scale: CGFloat) {
        let w = Int((view.width * scale / 4).rounded()) * 4, h = w / 4 * 3; guard w > 64, ring.first?.first?.width != w else { return }
        size(w, h)
    }
    private func size(_ w: Int, _ h: Int) {
        let n = two ? 2 : 1, new = (0..<3).map { _ in (0..<n).compactMap { _ in texture(w, h) } }
        if new.allSatisfy({ $0.count == n }) { ring = new } else if ring.isEmpty { slots.fail("จองภาพ \(w)x\(h) ไม่ได้") } else if two { cannot = true; two = false; Trace.mark("สองตา: จองภาพไม่ได้") }
    }
    func backdrop(_ c: UIColor?) { painter.cameraSettings.colorBackground = .color((c ?? UIColor(red: 0, green: 0, blue: 0, alpha: 0)).cgColor) }
    func place(_ eye: SIMD3<Float>, _ turn: simd_quatf, half h: Float) {
        if abs(h - half) > 1e-4 || !live { half = h; camera.camera.fieldOfViewInDegrees = 2 * atan(h * 0.75) * 180 / .pi }
        head = (eye, turn); camera.setPosition(eye, relativeTo: nil); camera.setOrientation(turn, relativeTo: nil)
    }
    var trouble: String? { slots.bad ?? (last > 0 && CACurrentMediaTime() - slots.at > 3 ? "การ์ดจอไม่ส่งภาพกลับมา" : nil) }

    @objc private func paintFrame() {
        let now = CACurrentMediaTime(), gap = now - last; if last == 0 || gap > 0.5 { slots.wake(now) } // เพิ่งเริ่ม หรือเพิ่งกลับมาจากเบื้องหลัง
        let dt = last == 0 ? 1.0 / 60 : min(0.1, max(0.001, gap)); last = now; each?(Float(dt))
        guard link != nil, slots.bad == nil, let i = slots.take() else { return } // การ์ดจอยังไม่ว่าง ข้ามเฟรมนี้
        guard let card = slots.card else { attempt(i, dt); return }
        if !live { live = true; painter.entities.replaceAll([base]); painter.activeCamera = camera; Trace.mark("กว้าง: ลองวาดแล้ว มุม \(card.scale.x) \(card.scale.y) สี \(card.raw ? "แปลงแล้ว" : "ปกติ")\(card.p3 ? " P3" : "") พื้น \(card.clear ? "ใส" : "ทึบ") ครั้งที่ \(tries)") }
        guard ring.count == 3 else { slots.give(i); return }
        // เก็บท่าหัวและตำแหน่งหน้าต่างของเฟรมนี้ไว้ด้วยกัน ภาพเสร็จทีหลังจะได้หมุนชดเชยถูก
        var pack = screen.pack(); pack.p.tanHalf = SIMD2(half, half * 0.75) * card.scale
        let g = pack, t = ring[i], s = slots, o = out, q = queue, r = screen, both = t.count == 2 && g.p.ipd > 0 && g.p.test == 0 && r.roomy, gate = Gate(both ? 2 : 1)
        func paint(_ k: Int, _ dt: Double) throws {
            try painter.updateAndRender(deltaTime: dt, cameraOutput: RealityRenderer.CameraOutput(.singleProjection(colorTexture: t[k])), onComplete: { @Sendable _ in
                guard gate.pass() else { return }
                o.async {
                    guard let b = q.makeCommandBuffer() else { s.give(i); return }
                    b.addCompletedHandler { _ in s.give(i) }; r.draw(b, g, color: t[0], right: both ? t[1] : nil, depth: nil, card: card); b.commit()
                }
            })
        }
        do {
            guard both else { try paint(0, dt); return }
            // ย้ายกล้องไปที่ตาแต่ละข้างแล้ววาดฉากเดียวกันสองครั้ง เวลาในฉากเดินแค่ครั้งแรก
            let side = head.turn.act([g.p.ipd / 2, 0, 0]); camera.setPosition(head.at - side, relativeTo: nil); try paint(0, dt)
            camera.setPosition(head.at + side, relativeTo: nil)
            do { try paint(1, 0) } catch { Trace.mark("สองตา: วาดรอบสองไม่ได้ \(error)"); slots.give(i); cannot = true; pair = false }
            camera.setPosition(head.at, relativeTo: nil)
        } catch { slots.give(i); slots.fail("วาดไม่ได้ \(error)") }
    }
    /// วาดฉากทดสอบแล้วอ่านกลับ ทำซ้ำจนเห็นภาพ (เฟรมแรกๆ ระบบยังเตรียมของไม่เสร็จ) ไม่เกินราวสองวินาที
    private func attempt(_ i: Int, _ dt: Double) {
        tries += 1; let n = tries, (t, back) = tests[i], s = slots, o = out, q = queue, w = Card.width, h = Card.height
        do {
            try painter.updateAndRender(deltaTime: dt, cameraOutput: RealityRenderer.CameraOutput(.singleProjection(colorTexture: t)), onComplete: { @Sendable _ in
                o.async {
                    guard let b = q.makeCommandBuffer(), let e = b.makeBlitCommandEncoder() else { s.give(i); return }
                    e.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1), to: back, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4); e.endEncoding()
                    b.addCompletedHandler { _ in
                        if let c = Card(back.contents().assumingMemoryBound(to: UInt8.self), w, h, strict: n < 60) { s.pass(c) } else if n > 120 { s.fail("วาดไม่ขึ้น") }
                        s.give(i)
                    }
                    b.commit()
                }
            })
        } catch { slots.give(i); slots.fail("ลองวาดไม่ได้ \(error)") }
    }
}
