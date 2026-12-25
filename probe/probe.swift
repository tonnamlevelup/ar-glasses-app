import AppKit
import Metal
import QuartzCore
import RealityKit
import simd
// ตัวทดลองบน Mac: ใช้ Canvas.swift กับ Card.swift ตัวจริงของแอป และลองคำสั่งเดิมที่ทำแอปล้ม
typealias UIColor = NSColor
func say(_ s: String) { print("PROBE " + s); fflush(stdout) }
enum Trace { static func mark(_ s: String) { say(s) } }
/// จังหวะเฟรมแทนของ iPhone
@MainActor final class CADisplayLink: NSObject {
    private weak var target: NSObject?; private let what: Selector; private var timer: Timer?
    var preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    init(target t: NSObject, selector s: Selector) { target = t; what = s }
    func add(to r: RunLoop, forMode m: RunLoop.Mode) { let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { guard let self else { return }; _ = self.target?.perform(self.what) } }; timer = t; r.add(t, forMode: m) }
    func invalidate() { timer?.invalidate(); timer = nil }
}
func save(_ p: UnsafeMutableRawPointer, _ w: Int, _ h: Int, _ name: String) {
    guard let c = CGContext(data: p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), let i = c.makeImage() else { return }
    try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "out/" + name)); say("บันทึกภาพ \(name) \(w)x\(h)")
}
final class StereoRenderer: @unchecked Sendable {
    struct P { var tanHalf = SIMD2<Float>(1, 1) }
    struct Pack: @unchecked Sendable { var p = P() }
    let dev = MTLCreateSystemDefaultDevice()!; var n = 0, t0 = 0.0
    func pack() -> Pack { Pack() }
    func draw(_ b: any MTLCommandBuffer, _ g: Pack, color: any MTLTexture, depth: (any MTLTexture)?, card: Card? = nil) {
        n += 1; if n == 1 { t0 = CACurrentMediaTime() }; guard [1, 2, 10, 60, 120].contains(n) else { return }
        let w = color.width, h = color.height, k = n, s = dev.makeBuffer(length: w * h * 4, options: .storageModeShared)!, e = b.makeBlitCommandEncoder()!
        e.copy(from: color, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1), to: s, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4); e.endEncoding()
        b.addCompletedHandler { _ in
            let p = s.contents().assumingMemoryBound(to: UInt8.self); func at(_ x: Double, _ y: Double) -> [UInt8] { let i = (Int(y * Double(h)) * w + Int(x * Double(w))) * 4; return [p[i], p[i + 1], p[i + 2], p[i + 3]] }
            say("ภาพที่ \(k) tan \(g.p.tanHalf) กลาง \(at(0.5, 0.5)) มุม \(at(0.01, 0.01)) ขวาบน \(at(0.7, 0.3)) ซ้ายล่าง \(at(0.3, 0.7))"); if k >= 60 { say("เฉลี่ย \(Int(Double(k - 1) / max(0.001, CACurrentMediaTime() - self.t0))) เฟรม/วิ") }
            save(s.contents(), w, h, (CommandLine.arguments.last ?? "x") + "-\(k).png")
        }
    }
}
@MainActor func box(_ c: NSColor, _ at: SIMD3<Float>, _ s: Float) -> ModelEntity { let m = ModelEntity(mesh: .generatePlane(width: s, height: s), materials: [UnlitMaterial(color: c)]); m.position = at; return m }
nonisolated func hook(_ name: String) -> (ARView.PostProcessContext) -> Void {
    let n = NSLock(); nonisolated(unsafe) var k = 0
    return { @Sendable x in n.lock(); k += 1; let i = k; n.unlock(); if i == 1 || i == 30 { say("\(name) ภาพที่ \(i) color \(x.sourceColorTexture.pixelFormat.rawValue) \(x.sourceColorTexture.width)x\(x.sourceColorTexture.height)") }; if let e = x.commandBuffer.makeBlitCommandEncoder() { e.copy(from: x.sourceColorTexture, to: x.targetColorTexture); e.endEncoding() } }
}
@MainActor func window(_ v: NSView) -> NSWindow { let w = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 600, height: 450), styleMask: [.titled], backing: .buffered, defer: false); w.contentView = v; w.makeKeyAndOrderFront(nil); return w }
@MainActor func scene() -> AnchorEntity { let a = AnchorEntity(world: .zero); a.addChild(box(.red, [0, 0, -2], 0.5)); let c = PerspectiveCamera(); a.addChild(c); return a }

@MainActor final class Runner {
    var hold: [Any] = []
    func later(_ s: Double, _ f: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } } }
    func go(_ mode: String) {
        switch mode {
        case "gpu":
            guard let d = MTLCreateSystemDefaultDevice() else { say("ไม่มีการ์ดจอ"); exit(3) }
            say("การ์ดจอ \(d.name) mac2 \(d.supportsFamily(.mac2)) metal3 \(d.supportsFamily(.metal3)) common3 \(d.supportsFamily(.common3)) msaa4 \(d.supportsTextureSampleCount(4)) argument \(d.argumentBuffersSupport.rawValue) \(ProcessInfo.processInfo.operatingSystemVersionString)"); exit(0)
        case "canvas":
            do {
                let r = StereoRenderer(), c = try Canvas(r); hold = [r, c]; say("สร้าง Canvas แล้ว")
                let stand = Entity(); c.base.addChild(stand)
                stand.addChild(box(NSColor(red: 1, green: 0, blue: 0, alpha: 1), [0, 1.5, -2], 0.8)); stand.addChild(box(NSColor(red: 0, green: 1, blue: 0, alpha: 1), [1, 2.1, -2], 0.5)); stand.addChild(box(NSColor(red: 0, green: 0, blue: 1, alpha: 1), [-1, 0.9, -2], 0.5))
                var half = UnlitMaterial(color: NSColor(red: 1, green: 1, blue: 1, alpha: 1)); half.blending = .transparent(opacity: 0.5); let g = ModelEntity(mesh: .generatePlane(width: 0.5, height: 0.5), materials: [half]); g.position = [-1, 2.1, -2]; stand.addChild(g)
                var pbr = PhysicallyBasedMaterial(); pbr.baseColor = .init(tint: .white); pbr.roughness = 0.7; let ball = ModelEntity(mesh: .generateSphere(radius: 0.25), materials: [pbr]); ball.position = [1, 0.9, -2]; stand.addChild(ball)
                c.resize(CGSize(width: 600, height: 450), scale: 2); c.place([0, 1.5, 0], simd_quatf(angle: 0, axis: [0, 1, 0]), half: 1.0); c.backdrop(nil)
                var n = 0; c.begin { _ in n += 1; if n == 90 { c.place([0, 1.5, 0], simd_quatf(angle: 0.3, axis: [0, 1, 0]), half: 1.0) } }
                for k in 1...6 { later(Double(k) * 2) { say("\(k * 2) วิ ขยับ \(n) วาด \(r.n) live \(c.live) ปัญหา \(c.trouble ?? "ไม่มี")") } }
                later(13) { c.end(); say("จบ ปัญหา \(c.trouble ?? "ไม่มี")"); exit(c.live ? 0 : 4) }
            } catch { say("สร้าง Canvas ไม่ได้ \(error)"); exit(5) }
        case "globe":
            do {
                let r = StereoRenderer(), c = try Canvas(r); hold = [r, c]
                guard let i = NSImage(contentsOfFile: "App/Resources/earth.jpg")?.cgImage(forProposedRect: nil, context: nil, hints: nil), let t = try? TextureResource(image: i, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)) else { say("เปิดภาพโลกไม่ได้"); exit(6) }
                func ball(_ x: Float, _ y: Float, _ f: (inout PhysicallyBasedMaterial) -> Void) { var m = PhysicallyBasedMaterial(); m.baseColor = .init(tint: .white, texture: .init(t)); m.roughness = 0.75; m.metallic = 0.0; m.emissiveColor = .init(color: .white, texture: .init(t)); m.emissiveIntensity = 0.12; f(&m); let s = ModelEntity(mesh: .generateSphere(radius: 0.4), materials: [m]); s.position = [x, 1.5 + y, -2]; s.orientation = simd_quatf(angle: -1.75, axis: [0, 1, 0]); c.base.addChild(s) }
                ball(-1.1, 0.6) { _ in }; ball(0, 0.6) { $0.specular = .init(floatLiteral: 0) }; ball(1.1, 0.6) { $0.emissiveIntensity = 0 }
                ball(-1.1, -0.6) { $0.emissiveColor = .init(color: .black, texture: .init(t)) }; ball(1.1, -0.6) { $0.emissiveIntensity = 1; $0.baseColor = .init(tint: .black) }
                var u = UnlitMaterial(); u.color = .init(tint: .white, texture: .init(t)); let s = ModelEntity(mesh: .generateSphere(radius: 0.4), materials: [u]); s.position = [0, 0.9, -2]; s.orientation = simd_quatf(angle: -1.75, axis: [0, 1, 0]); c.base.addChild(s)
                c.resize(CGSize(width: 600, height: 450), scale: 2); c.place([0, 1.5, 0], simd_quatf(angle: 0, axis: [0, 1, 0]), half: 1.0); c.begin { _ in }; later(5) { exit(0) }
            } catch { say("สร้าง Canvas ไม่ได้ \(error)"); exit(5) }
        case "nonar":
            let v = ARView(frame: NSRect(x: 0, y: 0, width: 600, height: 450)); hold = [v, window(v)]; v.scene.addAnchor(scene()); say("มี ARView แล้ว")
            later(1.5) { say("กำลังตั้ง renderCallbacks"); v.renderCallbacks.postProcess = hook("ARView"); say("ตั้งได้ ไม่ล้ม") }
            later(5) { say("ยังอยู่"); exit(0) }
        case "nonar-early":
            let v = ARView(frame: NSRect(x: 0, y: 0, width: 600, height: 450)); say("กำลังตั้ง renderCallbacks ก่อนเข้าจอ"); v.renderCallbacks.postProcess = hook("ARView"); say("ตั้งได้ ไม่ล้ม"); hold = [v, window(v)]; v.scene.addAnchor(scene()); later(5) { say("ยังอยู่"); exit(0) }
        default: exit(9)
        }
    }
}
@main struct Main {
    @MainActor static func main() {
        let a = NSApplication.shared; a.setActivationPolicy(.accessory); let r = Runner(), m = CommandLine.arguments.dropFirst().first ?? "gpu"
        DispatchQueue.main.async { MainActor.assumeIsolated { r.go(m) } }; withExtendedLifetime(r) { a.run() }
    }
}
