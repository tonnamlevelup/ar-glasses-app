import CoreVideo
import Metal
import RealityKit
import UIKit
import simd

/// จอสองตาสำหรับแว่น VR แบบใส่มือถือ วางทับ ARView แล้ววาดจากภาพที่ RealityKit เรนเดอร์เสร็จแต่ละเฟรม
/// กล้องปกติ: ARView ส่งภาพมาทาง encode · กล้องอัลตร้าไวด์: Canvas ส่งภาพมาทาง draw
final class StereoRenderer: @unchecked Sendable {
    /// ลำดับและชนิดต้องตรงกับ StereoParams ใน Stereo.metal ทุกตัว
    struct Params {
        var size = SIMD2<Float>(1, 1), tanHalf = SIMD2<Float>(0.6, 0.45), proj = SIMD2<Float>(0, 0.01)
        var mmPerPx: Float = 0.055, lensMM: Float = 60, eyeMM: Float = 40, zoom: Float = 1, ipd: Float = 0.063, encode: Float = 0, hand: Float = 0, debug: Float = 0
        var count: Int32 = 0, ground: Int32 = 0, scene: Int32 = 0, glue: Int32 = 1
        var bend = Fit.Look.curve, lift: Float = 0, back: Float = 1, tint: Float = 0.68, crisp: Float = 0.45
        var turn0 = SIMD4<Float>(1, 0, 0, 0), turn1 = SIMD4<Float>(0, 1, 0, 0), turn2 = SIMD4<Float>(0, 0, 1, 0)
        var test: Int32 = 0, high: Float = 0
    }
    /// ลำดับและชนิดต้องตรงกับ StereoRoom ใน Stereo.metal ทุกตัว
    struct RoomParams {
        var cam0 = SIMD4<Float>(1, 0, 0, 0), cam1 = SIMD4<Float>(0, 1, 0, 0), cam2 = SIMD4<Float>(0, 0, 1, 0)
        var han0 = SIMD4<Float>(1, 0, 0, 0), han1 = SIMD4<Float>(0, 1, 0, 0), han2 = SIMD4<Float>(0, 0, 1, 0)
        var k = SIMD2<Float>(0.376, 0.501), mid = SIMD2<Float>(0.5, 0.5), off = SIMD2<Float>(0, 0)
        var light: Float = 1, fine: Float = 1 / 1920
        var hd: Int32 = 0, clear: Int32 = 0, cut: Int32 = 1, full: Int32 = 0
        var own0 = SIMD4<Float>(0, 0, 0, 0), own1 = SIMD4<Float>(0, 0, 0, 0), move = SIMD4<Float>(0, 0, 0, 0)
        var pair: Int32 = 0
    }
    struct Plane { var origin = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>() }
    private var planes: [Plane] = [], ground: Plane?
    func setPlanes(_ p: [Plane], ground g: Plane?) { lock.lock(); planes = Array(p.prefix(32)); ground = g; lock.unlock() }
    let metal: CAMetalLayer
    private let device = MTLCreateSystemDefaultDevice()
    private var pipe: MTLComputePipelineState?, pipeWide: MTLComputePipelineState?
    private let lock = NSLock()
    private var params = Params()
    private var hands: [MTLTexture] = [], handIndex = 0, blank: MTLTexture?, masks: [MTLTexture] = [], maskIndex = 0, handTime: Double?, seats: [(sheet: Sheet, flow: SIMD2<Float>)?] = [], bare = false
    private(set) var frames = 0
    private var drewWide = false
    /// ไจโรกับเวลาที่ถ่ายภาพที่กำลังจะวาด ใช้หมุนภาพตามหัวก่อนขึ้นจอ
    let spin = Spin()
    private var taken: Double?
    func shot(_ t: Double?) { lock.lock(); taken = t; lock.unlock() }

    // ห้องจริงจากกล้องอัลตร้าไวด์
    /// ทิศของหัวจากเซนเซอร์ ใช้แทน ARKit
    let neck = Neck()
    private struct Room { let luma: MTLTexture, tone: MTLTexture, hold: [CVMetalTexture], time: Double, p: RoomParams }
    /// ภาพห้องล่าสุด กับภาพก่อนหน้าไม่กี่ภาพ มือที่วางตามความลึกจริงตัดมาจากภาพเดียวกับที่ตัวจับมือเห็น ขอบจึงตรงเสมอ
    private var room: Room?, past: [Room] = [], cache: CVMetalTextureCache?, look = Fit.Look(), flipped = false, late = 0.0
    var usableWide: Bool { pipeWide != nil && probe != nil }
    /// มีภาพห้องมาแล้วหรือยัง
    var roomy: Bool { lock.lock(); defer { lock.unlock() }; return room != nil }
    /// การ์ดจอเขียนบอกว่าภาพของแอปมีช่องโปร่งใสจริงไหม บางเครื่องให้ภาพแบบที่ไม่มี
    private var probe: MTLBuffer?, glassy = false, flatDepth: MTLTexture?
    /// ค่าจากหน้าตั้งค่า และภาพกล้องเก่ากว่าเวลาที่แจ้งกี่วินาที
    func tune(_ l: Fit.Look, flipped f: Bool, late t: Double) { lock.lock(); look = l; flipped = f; late = t; lock.unlock() }
    /// ภาพใหม่จากกล้อง เรียกบนเธรดของกล้องได้เลย ใช้หน่วยความจำก้อนเดียวกับกล้อง ไม่ต้องคัดลอก
    func setRoom(_ s: WideEye.Shot?) {
        guard let s, let device else { lock.lock(); room = nil; past = []; lock.unlock(); return }
        if cache == nil { CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) }
        guard let cache else { return }
        let w = CVPixelBufferGetWidth(s.pixel), h = CVPixelBufferGetHeight(s.pixel)
        func plane(_ i: Int, _ f: MTLPixelFormat, _ w: Int, _ h: Int) -> CVMetalTexture? {
            var t: CVMetalTexture?; CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, s.pixel, nil, f, w, h, i, &t); return t
        }
        guard let a = plane(0, .r8Unorm, w, h), let b = plane(1, .rg8Unorm, w / 2, h / 2), let y = CVMetalTextureGetTexture(a), let c = CVMetalTextureGetTexture(b) else { return }
        lock.lock(); let l = look, sign: Float = flipped ? -1 : 1; lock.unlock()
        var p = RoomParams(); let W = Float(w), H = Float(h), span = Float(l.span)
        p.k = SIMD2<Float>(s.lens.fx / W, s.lens.fy / H) / span * sign; p.mid = SIMD2<Float>(s.lens.cx / W, s.lens.cy / H)
        p.off = SIMD2<Float>(Float(l.sideX), Float(l.sideY)) / 1000 * sign; p.light = Float(l.light); p.fine = 1 / W; p.hd = s.hd ? 1 : 0
        let r = Room(luma: y, tone: c, hold: [a, b], time: s.time, p: p); lock.lock(); room = r; past.append(r); if past.count > 4 { past.removeFirst() }; lock.unlock()
    }
    var usable: Bool { pipe != nil }

    init(_ m: CAMetalLayer) {
        metal = m
        guard let device, let lib = device.makeDefaultLibrary(), let f = lib.makeFunction(name: "stereoWarp") else { return }
        pipe = try? device.makeComputePipelineState(function: f); probe = device.makeBuffer(length: 16, options: .storageModeShared)
        if let g = lib.makeFunction(name: "stereoWide") { pipeWide = try? device.makeComputePipelineState(function: g) }
        metal.device = device; metal.pixelFormat = .bgra8Unorm; metal.framebufferOnly = false; metal.maximumDrawableCount = 3; metal.isOpaque = true; metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB) // บอกให้ชัด ระบบจะได้แปลงเป็นสีของจอเอง
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 4, height: 4, mipmapped: false); d.usage = .shaderRead
        let deep = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 4, height: 4, mipmapped: false); deep.usage = [.shaderRead, .renderTarget]; deep.storageMode = .private; flatDepth = device.makeTexture(descriptor: deep)
        blank = device.makeTexture(descriptor: d); blank?.replace(region: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 64), bytesPerRow: 16)
    }
    func change(_ f: (inout Params) -> Void) { lock.lock(); f(&params); lock.unlock() }
    /// ภาพจาก ARView เป็นสีของจอ P3 (ภาพจาก Canvas รู้เองจากภาพทดสอบ)
    private var p3 = false
    func setP3(_ on: Bool) { lock.lock(); p3 = on; lock.unlock() }

    /// อัปเดตภาพมือที่วาดทับ seen = เวลาที่กล้องอัลตร้าไวด์เห็นมือ (nil = โหมดกล้อง ARKit)
    func setHands(_ a: HandArt, view: CGSize, distance: Float, seen: Double? = nil) {
        guard !a.isEmpty, view.width > 1 else { change { $0.hand = 0 }; return }
        // เขียนลงแผ่นที่ยังไม่ได้ใช้ให้เสร็จก่อน แล้วสลับพร้อมกันทีเดียว รูปมือ เวลา และความลึกจะเป็นของภาพเดียวกันเสมอ
        let cut = seen == nil ? nil : punch(a, view)
        // มือทุกข้างวางตามความลึกจริง และไม่มีปุ่มหรือลำแสง: ไม่ต้องวาดเส้นทับเลย
        let plain = !a.hands.isEmpty && a.hands.indices.allSatisfy { a.seat($0) != nil } && a.extrasBox == nil
        let ink = plain ? nil : paint(view, wide: seen == nil ? 800 : 1600) { c in
            for (i, h) in a.hands.enumerated() where a.seat(i) == nil { c.saveGState(); c.clip(to: HandArt.box(h.state)); HandArt.hand(c, h.state, h.pinching, solid: a.solid, real: a.real); c.restoreGState() }
            UIGraphicsPushContext(c); a.extras(c); UIGraphicsPopContext()
        }
        lock.lock(); if let cut { maskIndex = cut }; if let ink { handIndex = ink }
        handTime = seen; bare = plain; seats = seen == nil || a.solid ? [] : a.hands.indices.map { a.seat($0) }; if plain || ink != nil { params.hand = 1 / max(0.2, distance) }; lock.unlock()
    }
    /// รูปมือสำหรับตัดภาพมือจริงมาวางหน้าหน้าต่าง ช่องแดง = มือแรก เขียว = มือที่สอง น้ำเงิน = ทั้งคู่แบบกว้างกว่าจริง ไว้ลบมือที่ติดมากับภาพห้อง
    private func punch(_ a: HandArt, _ view: CGSize) -> Int? {
        guard let device else { return nil }
        let w = 1000, k = CGFloat(w) / view.width, n = Int((view.height * k).rounded()), rgb = CGColorSpaceCreateDeviceRGB()
        guard n > 8, let c = CGContext(data: nil, width: w, height: n, bitsPerComponent: 8, bytesPerRow: w * 4, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(n)); c.scaleBy(x: k, y: -k); c.setBlendMode(.plusLighter)
        func ink(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(colorSpace: rgb, components: [r, g, b, 1]) ?? UIColor.black.cgColor }
        if !a.solid { for (i, h) in a.hands.prefix(2).enumerated() { HandArt.shape(c, h.state, i == 0 ? ink(1, 0, 0) : ink(0, 1, 0)); if a.seat(i) != nil { HandArt.shape(c, h.state, ink(0, 0, 1), grow: 1.32) } } }
        lock.lock(); defer { lock.unlock() }
        if masks.first.map({ $0.height != n }) ?? true {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: n, mipmapped: false); d.usage = .shaderRead
            masks = (0..<6).compactMap { _ in device.makeTexture(descriptor: d) }; maskIndex = 0
        }
        guard !masks.isEmpty, let data = c.data else { return nil }
        let i = (maskIndex + 1) % masks.count
        masks[i].replace(region: MTLRegionMake2D(0, 0, w, n), mipmapLevel: 0, withBytes: data, bytesPerRow: c.bytesPerRow); return i
    }
    /// คำแนะนำตอนปรับแว่น อยู่ใต้ลายเส้น
    func setNote(_ title: String, _ how: String, _ value: String, view: CGSize) {
        guard view.width > 1 else { return }
        let ink = paint(view, wide: 800) { c in
            UIGraphicsPushContext(c); defer { UIGraphicsPopContext() }
            let w: CGFloat = 470, r = CGRect(x: (view.width - w) / 2, y: view.height * 0.79, width: w, height: view.height * 0.19)
            UIColor(white: 0.08, alpha: 0.92).setFill(); UIBezierPath(roundedRect: r, cornerRadius: 26).fill()
            let mid = NSMutableParagraphStyle(); mid.alignment = .center
            let rows: [(String, CGFloat, CGFloat, UIColor)] = [(title, 10, 27, .white), (how, 47, 21, UIColor(white: 1, alpha: 0.86)), (value, 80, 23, UIColor(hex: 0x9FC0FF))]
            for (t, y, size, color) in rows {
                NSAttributedString(string: t, attributes: [.font: Board.font(size, .semibold), .foregroundColor: color, .paragraphStyle: mid]).draw(in: CGRect(x: r.minX + 8, y: r.minY + y, width: w - 16, height: size * 1.5))
            }
        }
        lock.lock(); if let ink { handIndex = ink; params.hand = 1 }; bare = false; seats = []; lock.unlock()
    }
    /// แผ่นใสขนาดเท่าภาพกล้อง วาดทับหลังแก้ความโค้งแล้ว คืนหมายเลขแผ่นที่เพิ่งวาด
    private func paint(_ view: CGSize, wide w: Int, _ draw: (CGContext) -> Void) -> Int? {
        guard let device else { return nil }
        let k = CGFloat(w) / view.width, n = Int((view.height * k).rounded())
        guard n > 8, let c = CGContext(data: nil, width: w, height: n, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(n)); c.scaleBy(x: k, y: -k); draw(c)
        lock.lock(); defer { lock.unlock() }
        if hands.first.map({ $0.height != n || $0.width != w }) ?? true {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: n, mipmapped: false); d.usage = .shaderRead
            hands = (0..<4).compactMap { _ in device.makeTexture(descriptor: d) }; handIndex = 0
        }
        guard !hands.isEmpty, let data = c.data else { return nil }
        let i = (handIndex + 1) % hands.count
        hands[i].replace(region: MTLRegionMake2D(0, 0, w, n), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4); return i
    }

    /// ตัวเรียกต้องไม่ผูกกับเธรดหลัก เพราะ RealityKit เรียกจากเธรดเรนเดอร์
    nonisolated func callback() -> (ARView.PostProcessContext) -> Void { { @Sendable [weak self] x in self?.encode(x) } }
    /// ค่าทั้งหมดที่ต้องมาจากเฟรมเดียวกับภาพของแอป
    struct Pack: @unchecked Sendable { var p: Params, list: [Plane], floor: Plane?, shot: Double? }
    func pack() -> Pack { lock.lock(); defer { lock.unlock() }; return Pack(p: params, list: planes, floor: ground, shot: taken) }
    /// เรียกจากเธรดเรนเดอร์ของ RealityKit
    func encode(_ x: ARView.PostProcessContext) {
        // RealityKit ต้องได้ภาพปลายทางครบทุกเฟรม ไม่อย่างนั้นจะทิ้งเฟรมนั้น แม้จะมีจอสองตาทับอยู่
        if let b = x.commandBuffer.makeBlitCommandEncoder() {
            if x.sourceColorTexture.pixelFormat == x.targetColorTexture.pixelFormat, x.sourceColorTexture.width == x.targetColorTexture.width, x.sourceColorTexture.height == x.targetColorTexture.height { b.copy(from: x.sourceColorTexture, to: x.targetColorTexture) }
            b.endEncoding()
        }
        if frames == 0 { NSLog("STEREO %@", StereoRenderer.describe(x)); Trace.mark("วาดสองตาครั้งแรก " + StereoRenderer.describe(x)) }
        let m = x.projection; var g = pack(); g.p.tanHalf = SIMD2(1 / abs(m.columns.0.x), 1 / abs(m.columns.1.y)); g.p.proj = SIMD2(m.columns.2.z, m.columns.3.z)
        draw(x.commandBuffer, g, color: x.sourceColorTexture, depth: x.sourceDepthTexture)
    }
    /// วาดสองตาจากภาพของแอปหนึ่งภาพ right = ภาพที่วาดจากตาขวาแยกต่างหาก (color จึงเป็นของตาซ้าย) depth = nil ถ้าไม่มีภาพความลึก card = ผลลองวาดของ Canvas (nil = ภาพจาก ARView)
    func draw(_ b: any MTLCommandBuffer, _ g: Pack, color: any MTLTexture, right: (any MTLTexture)? = nil, depth: (any MTLTexture)?, card: Card? = nil) {
        var p = g.p, list = g.list; let floor = g.floor, shot = g.shot
        lock.lock(); let hand = hands.isEmpty || bare ? blank : hands[handIndex], sit = seats, old = handTime.flatMap { t in past.last { abs($0.time - t) < 0.002 } }, mask = masks.isEmpty ? blank : masks[maskIndex], back = room, seen = handTime, turning = look.turn, behind = self.late, vivid = card?.p3 ?? p3; lock.unlock()
        if back != nil, !drewWide { drewWide = true; Trace.mark("กว้าง: วาดห้องครั้งแรก \(color.width)x\(color.height)") }
        let wide = p.test == 0 && pipeWide != nil ? back : nil // หน้าปรับแว่นเป็นลายเส้นล้วน ไม่ต้องใช้ภาพกล้อง
        guard let pipe = wide == nil ? pipe : pipeWide, let hand, let mask, p.size.x > 8, let out = metal.nextDrawable(), let e = b.makeComputeCommandEncoder() else { return }
        switch color.pixelFormat {
        case .bgra8Unorm_srgb, .rgba8Unorm_srgb, .bgr10_xr_srgb, .bgra10_xr_srgb, .rgba16Float, .rg11b10Float: p.encode = 1
        default: p.encode = 0
        }
        if card?.raw == true { p.encode = 0 } else if vivid, p.encode == 1 { p.encode = 2 }
        p.size = SIMD2(Float(out.texture.width), Float(out.texture.height))
        // หัวหันไปแล้วตั้งแต่ตอนถ่าย หมุนภาพไปดักทิศที่หัวจะอยู่ตอนแสงออกจากจอ (อีกราว 24 ms)
        let now = CACurrentMediaTime(), show = now + 0.024
        if let wide {
            // ห้อง หน้าต่าง และมือ เห็นคนละเวลากัน หมุนแยกกันให้มาตรงกันพอดี
            let from = shot ?? now, to = turning ? show : from
            func rows(_ t: Double) -> [SIMD4<Float>] { Spin.rows(neck.turn(from: t, to: to) ?? SIMD3<Float>(repeating: 0)) }
            let a = rows(from), c = rows(wide.time - behind), h = rows(seen.map { $0 - behind } ?? from); var r = wide.p
            p.turn0 = a[0]; p.turn1 = a[1]; p.turn2 = a[2]; r.cam0 = c[0]; r.cam1 = c[1]; r.cam2 = c[2]; r.han0 = h[0]; r.han1 = h[1]; r.han2 = h[2]
            if probe?.contents().load(as: UInt32.self) == 1 { glassy = true }
            r.pair = right != nil ? 1 : 0; e.setTexture(right ?? color, index: 9); r.clear = card?.clear ?? glassy ? 1 : 0; r.full = floor != nil ? 1 : 0; r.cut = seen != nil && !masks.isEmpty ? 1 : 0
            // มือที่วางตามความลึกจริง: เลื่อนไปดักตำแหน่งในภาพห้องล่าสุดด้วยความเร็วของนิ้ว จะได้ไม่ช้ากว่าห้อง
            let cut = old ?? wide, gone = Float(max(0, min(0.05, wide.time - cut.time)))
            for (i, s) in sit.prefix(2).enumerated() { if let s { let o = SIMD4<Float>(s.sheet.c, 1), f = s.flow * gone; if i == 0 { r.own0 = o; r.move.x = f.x; r.move.y = f.y } else { r.own1 = o; r.move.z = f.x; r.move.w = f.y } } }
            e.setBuffer(probe, offset: 0, index: 3)
            e.setTexture(wide.luma, index: 4); e.setTexture(wide.tone, index: 5); e.setTexture(mask, index: 6); e.setTexture(cut.luma, index: 7); e.setTexture(cut.tone, index: 8); e.setBytes(&r, length: MemoryLayout<RoomParams>.stride, index: 2)
            let hold = wide.hold + cut.hold; b.addCompletedHandler { _ in _ = hold } // เก็บภาพกล้องไว้จนการ์ดจอใช้เสร็จ
        } else if p.test == 0, turning, let shot, let f = spin.offset(from: shot, to: show) { let m = Spin.rows(f); p.turn0 = m[0]; p.turn1 = m[1]; p.turn2 = m[2] }
        // บางโหมดให้ภาพความลึกแบบหลายจุดต่อพิกเซล ซึ่งตัววาดอ่านไม่ได้ ใช้แผ่นเปล่าแทนและไม่อ่านความลึก
        let plain = depth.flatMap { $0.textureType == .type2D ? $0 : nil }; if plain == nil { p.scene = 0 }
        e.setComputePipelineState(pipe)
        e.setTexture(color, index: 0); e.setTexture(plain ?? flatDepth, index: 1); e.setTexture(hand, index: 2); e.setTexture(out.texture, index: 3)
        p.count = p.ipd > 0 ? Int32(list.count) : 0; p.ground = p.ipd > 0 && floor != nil ? 1 : 0; list.append(floor ?? Plane())
        e.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0); e.setBytes(&list, length: MemoryLayout<Plane>.stride * list.count, index: 1)
        let w = pipe.threadExecutionWidth, h = max(1, pipe.maxTotalThreadsPerThreadgroup / w)
        e.dispatchThreadgroups(MTLSize(width: (out.texture.width + w - 1) / w, height: (out.texture.height + h - 1) / h, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        e.endEncoding()
        b.present(out)
        frames += 1
    }
    /// ข้อมูลไว้ตรวจในตัวจำลอง
    static func describe(_ x: ARView.PostProcessContext) -> String { "color \(x.sourceColorTexture.pixelFormat.rawValue) \(x.sourceColorTexture.width)x\(x.sourceColorTexture.height) depth \(x.sourceDepthTexture.pixelFormat.rawValue) type \(x.sourceDepthTexture.textureType.rawValue) P \(x.projection.columns.0.x) \(x.projection.columns.1.y) \(x.projection.columns.2.z) \(x.projection.columns.3.z)" }
}

final class StereoView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    /// ความละเอียดสูงสุดต่อพอยต์ ลดลงเองเมื่อเครื่องร้อน
    var quality: CGFloat = 3 { didSet { if quality != oldValue { setNeedsLayout() } } }
    private(set) lazy var renderer = StereoRenderer(layer as! CAMetalLayer)
    override init(frame: CGRect) { super.init(frame: frame); isOpaque = true; backgroundColor = .black; _ = renderer }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        let native = window?.screen.nativeScale ?? UIScreen.main.nativeScale, s = min(native, quality)
        contentScaleFactor = s; renderer.metal.contentsScale = s
        let px = CGSize(width: (bounds.width * s).rounded(), height: (bounds.height * s).rounded())
        guard px.width > 8, px.height > 8 else { return }
        renderer.metal.drawableSize = px
        // จอ iPhone แบบ 3x หนาแน่นราว 460 จุดต่อนิ้ว แบบ 2x ราว 326
        let mmPerPoint = 25.4 * native / (native > 2.5 ? 460 : 326)
        renderer.change { $0.size = SIMD2(Float(px.width), Float(px.height)); $0.mmPerPx = Float(mmPerPoint / s) }
    }
}

/// กล่องที่ให้ ARView สูงเท่าภาพกล้อง 4:3 เสมอ ส่วนที่เกินจอถูกตัด
/// ข้อดี: เห็นมือได้กว้างกว่าจอ และโหมด VR ได้ภาพเต็มความสูงโดยไม่ต้องปรับขนาดกลางคัน
final class Stage: UIView {
    let ar: ARView
    let stereo: StereoView
    /// จุดเล็งสำรอง ใช้ตอนวางเว็บจริงทับภาพ AR
    let dot: UIView = { let v = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 16)); v.layer.cornerRadius = 8; v.layer.borderWidth = 3; v.layer.borderColor = UIColor.white.cgColor; v.layer.shadowOpacity = 0.8; v.layer.shadowRadius = 2; v.layer.shadowOffset = .zero; v.isUserInteractionEnabled = false; v.isHidden = true; return v }()
    init(ar: ARView, stereo: StereoView) { self.ar = ar; self.stereo = stereo; super.init(frame: .zero); clipsToBounds = true; backgroundColor = .black; addSubview(ar); addSubview(stereo); addSubview(dot); stereo.isHidden = true }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > bounds.height, bounds.height > 10 else { return } // รอให้จอเป็นแนวนอนก่อน
        let h = max(bounds.height, bounds.width * 0.75), f = CGRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
        if ar.frame != f { ar.frame = f }
        stereo.frame = bounds
    }
}
