import RealityKit
import UIKit
import simd

/// รอยนิ้วบนหน้าต่าง: วงแหวนหดเข้าหานิ้วกับเงานิ้วที่เข้มขึ้นเมื่อใกล้แผ่น บอกความลึกแทนความรู้สึกที่ปลายนิ้ว
/// ตอนแตะวงแหวนหนาขึ้นและมีคลื่นกระจายออกหนึ่งที
@MainActor final class Halo {
    /// กว้างจริงบนแผ่น (เมตร) ต้องเท่ากับใน haloSurface
    static let width: Float = 0.2
    private let quad = ModelEntity(mesh: .generatePlane(width: Halo.width, height: Halo.width), materials: [])
    private var shown = SIMD4<Float>(9, 9, 9, 9), wave: Float = 1, push: Float = 0
    /// นิ้วเพิ่งแตะแผ่น
    func hit() { wave = 0 }
    func hide() { quad.isEnabled = false; quad.removeFromParent(); wave = 1; push = 0 }
    /// at = จุดบนหน้าต่าง turn = ทิศจากปลายนิ้วไปหามือบนหน้าต่าง (เรเดียน แกน y ขึ้น หน้าแอปไม่มีแผ่นรับเงา จึงไม่มีเงานิ้ว) gap = ระยะนิ้วถึงแผ่น (เมตร)
    func show(_ p: Panel, _ at: CGPoint, turn: Float, gap: Float, down: Bool, _ dt: Float) {
        if quad.parent !== p.body { p.body.addChild(quad) }
        wave = min(1, wave + dt / 0.32); push += ((down ? 1 : 0) - push) * (1 - exp(-dt * (down ? 50 : 14)))
        quad.position = p.local(at, z: p.bare ? 0.018 - 0.012 * push : 0.0042); quad.scale = V3(repeating: 1 / max(0.05, p.scale)); quad.isEnabled = true
        let v = SIMD4<Float>((max(0, gap) * 500).rounded() / 500, (push * 20).rounded() / 20, p.bare ? 99 : (turn * 20).rounded() / 20, (wave * 24).rounded() / 24)
        guard v != shown || quad.model?.materials.isEmpty != false, let m = Kit.shared.halo(v) else { return }
        shown = v; quad.model?.materials = [m]
    }
}
