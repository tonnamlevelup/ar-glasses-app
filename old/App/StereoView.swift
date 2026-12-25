import UIKit
import RealityKit
import Metal

/// จอสองตาสำหรับแว่น VR แบบใส่มือถือ วางทับ ARView แล้ววาดจากภาพที่ RealityKit เรนเดอร์เสร็จแต่ละเฟรม
final class StereoRenderer: @unchecked Sendable {
    struct Params {
        var size = SIMD2<Float>(1, 1), tanHalf = SIMD2<Float>(0.6, 0.45), proj = SIMD2<Float>(0, 0.01)
        var mmPerPx: Float = 0.055, lensMM: Float = 63, eyeMM: Float = 42, zoom: Float = 1.3, ipd: Float = 0.063, encode: Float = 0, hand: Float = 0, debug: Float = 0
        var count: Int32 = 0, ground: Int32 = 0, scene: Int32 = 0, pad2: Int32 = 0
    }
    struct Plane { var origin = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>() }
    private var planes: [Plane] = [], ground: Plane?
    func setPlanes(_ p: [Plane], ground g: Plane?) { lock.lock(); planes = Array(p.prefix(32)); ground = g; lock.unlock() }
    let metal: CAMetalLayer
    private let device = MTLCreateSystemDefaultDevice()
    private var pipe: MTLComputePipelineState?
    private let lock = NSLock()
    private var params = Params()
    private var hands: [MTLTexture] = [], handIndex = 0, blank: MTLTexture?
    private(set) var frames = 0
    var usable: Bool { pipe != nil }

    init(_ m: CAMetalLayer) {
        metal = m
        guard let device, let lib = device.makeDefaultLibrary(), let f = lib.makeFunction(name: "stereoWarp") else { return }
        pipe = try? device.makeComputePipelineState(function: f)
        metal.device = device; metal.pixelFormat = .bgra8Unorm; metal.framebufferOnly = false; metal.maximumDrawableCount = 3; metal.isOpaque = true
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 4, height: 4, mipmapped: false); d.usage = .shaderRead
        blank = device.makeTexture(descriptor: d); blank?.replace(region: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 64), bytesPerRow: 16)
    }
    func change(_ f: (inout Params) -> Void) { lock.lock(); f(&params); lock.unlock() }

    /// อัปเดตภาพมือที่วาดทับ ให้ตาสองข้างเห็นตรงระยะมือ
    func setHands(_ a: HandArt, view: CGSize, distance: Float) {
        guard !a.isEmpty, let device, view.width > 1 else { change { $0.hand = 0 }; return }
        let k = 800 / view.width, w = 800, n = Int((view.height * k).rounded())
        guard let c = CGContext(data: nil, width: w, height: n, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        c.translateBy(x: 0, y: CGFloat(n)); c.scaleBy(x: k, y: -k)
        for h in a.hands { c.saveGState(); c.clip(to: HandArt.box(h.state)); HandArt.hand(c, h.state, h.pinching, solid: a.solid); c.restoreGState() }
        UIGraphicsPushContext(c); a.extras(c); UIGraphicsPopContext()
        lock.lock(); defer { lock.unlock() }
        if hands.first.map({ $0.height != n }) ?? true {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: n, mipmapped: false); d.usage = .shaderRead
            hands = (0..<4).compactMap { _ in device.makeTexture(descriptor: d) }
        }
        guard !hands.isEmpty, let data = c.data else { return }
        handIndex = (handIndex + 1) % hands.count
        hands[handIndex].replace(region: MTLRegionMake2D(0, 0, w, n), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        params.hand = 1 / max(0.2, distance)
    }

    /// ตัวเรียกต้องไม่ผูกกับเธรดหลัก เพราะ RealityKit เรียกจากเธรดเรนเดอร์
    nonisolated func callback() -> (ARView.PostProcessContext) -> Void { { @Sendable [weak self] x in self?.encode(x) } }
    /// เรียกจากเธรดเรนเดอร์ของ RealityKit
    func encode(_ x: ARView.PostProcessContext) {
        if let b = x.commandBuffer.makeBlitCommandEncoder() {
            if x.sourceColorTexture.pixelFormat == x.targetColorTexture.pixelFormat, x.sourceColorTexture.width == x.targetColorTexture.width, x.sourceColorTexture.height == x.targetColorTexture.height { b.copy(from: x.sourceColorTexture, to: x.targetColorTexture) }
            b.endEncoding()
        }
        lock.lock(); var p = params; var list = planes; let floor = ground; let hand = hands.isEmpty ? blank : hands[handIndex]; lock.unlock()
        if frames == 0 { NSLog("STEREO %@", StereoRenderer.describe(x)) }
        guard let pipe, let hand, p.size.x > 8, let out = metal.nextDrawable(), let e = x.commandBuffer.makeComputeCommandEncoder() else { return }
        let m = x.projection
        p.tanHalf = SIMD2(1 / abs(m.columns.0.x), 1 / abs(m.columns.1.y)); p.proj = SIMD2(m.columns.2.z, m.columns.3.z)
        switch x.sourceColorTexture.pixelFormat {
        case .bgra8Unorm_srgb, .rgba8Unorm_srgb, .bgr10_xr_srgb, .bgra10_xr_srgb, .rgba16Float, .rg11b10Float: p.encode = 1
        default: p.encode = 0
        }
        p.size = SIMD2(Float(out.texture.width), Float(out.texture.height))
        e.setComputePipelineState(pipe)
        e.setTexture(x.sourceColorTexture, index: 0); e.setTexture(x.sourceDepthTexture, index: 1); e.setTexture(hand, index: 2); e.setTexture(out.texture, index: 3)
        p.count = p.ipd > 0 ? Int32(list.count) : 0; p.ground = p.ipd > 0 && floor != nil ? 1 : 0; list.append(floor ?? Plane())
        e.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0); e.setBytes(&list, length: MemoryLayout<Plane>.stride * list.count, index: 1)
        let w = pipe.threadExecutionWidth, h = max(1, pipe.maxTotalThreadsPerThreadgroup / w)
        e.dispatchThreadgroups(MTLSize(width: (out.texture.width + w - 1) / w, height: (out.texture.height + h - 1) / h, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        e.endEncoding()
        x.commandBuffer.present(out)
        frames += 1
    }
    /// ข้อมูลไว้ตรวจในตัวจำลอง
    static func describe(_ x: ARView.PostProcessContext) -> String { "color \(x.sourceColorTexture.pixelFormat.rawValue) \(x.sourceColorTexture.width)x\(x.sourceColorTexture.height) depth \(x.sourceDepthTexture.pixelFormat.rawValue) type \(x.sourceDepthTexture.textureType.rawValue) P \(x.projection.columns.0.x) \(x.projection.columns.1.y) \(x.projection.columns.2.z) \(x.projection.columns.3.z)" }
}

final class StereoView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    /// ความละเอียดสูงสุดต่อพอยต์ ลดลงเองเมื่อเครื่องร้อน
    var quality: CGFloat = 2.6 { didSet { if quality != oldValue { setNeedsLayout() } } }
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
    let ar: ARView, stereo: StereoView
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
