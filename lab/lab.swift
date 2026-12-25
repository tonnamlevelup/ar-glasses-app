import SwiftUI
import RealityKit
import Metal
import Combine
// แอปทดลอง: ลองตั้ง renderCallbacks หลายจังหวะ และลองวิธีวาดแบบไม่ใช้ ARView (RealityRenderer)
@main struct Lab: App { var body: some SwiftUI.Scene { WindowGroup { Host().ignoresSafeArea() } } }
struct Host: UIViewRepresentable {
    func makeUIView(context: Context) -> Box { Box(frame: .zero) }
    func updateUIView(_ v: Box, context: Context) {}
}
func say(_ s: String) { print("LAB " + s); fflush(stdout) }
@MainActor func thing() -> AnchorEntity {
    let a = AnchorEntity(world: .zero)
    let b = ModelEntity(mesh: .generateBox(size: 0.4), materials: [UnlitMaterial(color: .red)]); b.position = [0, 0, -2]; a.addChild(b)
    let c = PerspectiveCamera(); c.camera.fieldOfViewInDegrees = 60; a.addChild(c); return a
}
final class Count: @unchecked Sendable { var n = 0; let name: String; init(_ s: String) { name = s }
    func hit(_ x: ARView.PostProcessContext) {
        n += 1; if n == 1 || n == 30 { say("\(name) ภาพที่ \(n) color \(x.sourceColorTexture.pixelFormat.rawValue) \(x.sourceColorTexture.width)x\(x.sourceColorTexture.height) depth \(x.sourceDepthTexture.pixelFormat.rawValue)") }
        if let e = x.commandBuffer.makeBlitCommandEncoder() { e.copy(from: x.sourceColorTexture, to: x.targetColorTexture); e.endEncoding() }
    }
}
nonisolated func hook(_ c: Count) -> (ARView.PostProcessContext) -> Void { { @Sendable x in c.hit(x) } }
final class Box: UIView {
    let a = ARView(frame: CGRect(x: 0, y: 0, width: 300, height: 400)); var b: ARView?, off: Offscreen?
    let mode = ProcessInfo.processInfo.environment["LAB"] ?? "late"
    override init(frame: CGRect) {
        super.init(frame: frame); addSubview(a); a.scene.addAnchor(thing()); say("เริ่ม \(mode) \(UIDevice.current.systemVersion)")
        switch mode {
        case "early": a.renderCallbacks.postProcess = hook(Count("a")); say("ตั้งก่อนเข้าหน้าจอ ผ่าน")
        case "late": later(1) { self.a.renderCallbacks.postProcess = hook(Count("a")); say("ตั้งหลังวาดไปแล้ว ผ่าน") }
        case "second": later(1) { self.swap(); self.b!.renderCallbacks.postProcess = hook(Count("b")); say("ตั้งบนชุดที่สองทันที ผ่าน") }
        case "secondlate": later(1) { self.swap(); self.later(0.5) { self.b!.renderCallbacks.postProcess = hook(Count("b")); say("ตั้งบนชุดที่สองทีหลัง ผ่าน") } }
        case "offwindow": later(1) { let v = ARView(frame: self.a.frame); v.renderCallbacks.postProcess = hook(Count("b")); say("ตั้งก่อนใส่จอ ผ่าน"); self.b = v; self.a.removeFromSuperview(); self.addSubview(v); v.scene.addAnchor(thing()) }
        case "used": a.renderCallbacks.postProcess = hook(Count("a")); later(1) { self.a.renderCallbacks.postProcess = nil; self.swap(); self.b!.renderCallbacks.postProcess = hook(Count("b")); say("ชุดแรกเคยใช้แล้ว ตั้งชุดสองทันที ผ่าน") }
        default: later(1) { do { self.off = try Offscreen(); self.off!.go() } catch { say("RealityRenderer สร้างไม่ได้ \(error)") } }
        }
        later(5) { say("ยังอยู่ครบ 5 วิ") }
    }
    required init?(coder: NSCoder) { nil }
    func later(_ s: Double, _ f: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } } }
    func swap() { let v = ARView(frame: a.frame); b = v; a.removeFromSuperview(); addSubview(v); v.scene.addAnchor(thing()) }
}
/// วาดฉากลงภาพของเราเองโดยไม่มี ARView แล้วอ่านสีกลับมาดู
@MainActor final class Offscreen {
    let r = try! RealityRenderer(), dev = MTLCreateSystemDefaultDevice()!, tex: MTLTexture; var n = 0, link: CADisplayLink?, t0 = CACurrentMediaTime()
    init() throws {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 640, height: 480, mipmapped: false); d.usage = [.renderTarget, .shaderRead, .shaderWrite]; d.storageMode = .shared
        tex = dev.makeTexture(descriptor: d)!
        let a = thing(); r.entities.append(a); r.activeCamera = a.children.first { $0 is PerspectiveCamera }
        r.cameraSettings.colorBackground = .color(CGColor(red: 0, green: 0, blue: 0, alpha: 0)); say("RealityRenderer สร้างแล้ว")
    }
    func go() { let l = CADisplayLink(target: self, selector: #selector(step)); l.add(to: .main, forMode: .common); link = l }
    @objc func step() {
        do {
            let o = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: tex)); let k = n; n += 1
            try r.updateAndRender(deltaTime: 1.0 / 60, cameraOutput: o, onComplete: { [weak self] _ in guard k == 5 || k == 90 else { return }; Task { @MainActor in self?.look(k) } })
        } catch { say("วาดไม่ได้ \(error)"); link?.invalidate() }
    }
    func look(_ k: Int) {
        var px = [UInt8](repeating: 0, count: 4), edge = px
        tex.getBytes(&px, bytesPerRow: 2560, from: MTLRegionMake2D(320, 240, 1, 1), mipmapLevel: 0); tex.getBytes(&edge, bytesPerRow: 2560, from: MTLRegionMake2D(5, 5, 1, 1), mipmapLevel: 0)
        say("RealityRenderer ภาพที่ \(k) กลาง \(px) ขอบ \(edge) เวลาเฉลี่ย \(Int((CACurrentMediaTime() - t0) / Double(max(1, n)) * 1000)) ms")
    }
}
