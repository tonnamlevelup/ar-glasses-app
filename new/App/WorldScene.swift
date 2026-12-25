import RealityKit
import UIKit

/// ข้อมูลฉากที่เตรียมไว้นอกเธรดหลัก จอจะได้ไม่ค้างตอนเปลี่ยนฉาก
struct WorldRaw: @unchecked Sendable {
    let index: Int, positions: [V3], uvs: [SIMD2<Float>], indices: [UInt32], colors: CGImage, sky: CGImage

    static func load(_ i: Int) async -> WorldRaw? {
        await Task.detached(priority: .userInitiated) {
            guard let u = Bundle.main.url(forResource: "world\(i)", withExtension: "mesh"), let data = try? Data(contentsOf: u), let m = mesh(data),
                  let c = image("world\(i)_color", "png"), let s = image("world\(i)_sky", "jpg") else { return nil }
            return WorldRaw(index: i, positions: m.0, uvs: m.1, indices: m.2, colors: c, sky: s)
        }.value
    }
    private static func image(_ n: String, _ e: String) -> CGImage? {
        guard let u = Bundle.main.url(forResource: n, withExtension: e), let d = try? Data(contentsOf: u), let i = UIImage(data: d) else { return nil }
        return i.preparingForDisplay()?.cgImage ?? i.cgImage
    }
    private static func mesh(_ data: Data) -> ([V3], [SIMD2<Float>], [UInt32])? {
        guard data.count > 8 else { return nil }
        return data.withUnsafeBytes { raw in
            let n = Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)), s = raw.loadUnaligned(fromByteOffset: 4, as: Float.self)
            guard data.count >= 8 + n * 18 else { return nil }
            var pos = [V3](), uv = [SIMD2<Float>](); pos.reserveCapacity(n * 3); uv.reserveCapacity(n * 3)
            for t in 0..<n {
                let c = SIMD2<Float>((Float(t % 256) + 0.5) / 256, 1 - (Float(t / 256) + 0.5) / 256)
                for k in 0..<3 {
                    let o = 8 + (t * 9 + k * 3) * 2
                    pos.append(V3(Float(raw.loadUnaligned(fromByteOffset: o, as: Int16.self)) * s, Float(raw.loadUnaligned(fromByteOffset: o + 2, as: Int16.self)) * s, Float(raw.loadUnaligned(fromByteOffset: o + 4, as: Int16.self)) * s))
                    uv.append(c)
                }
            }
            return (pos, uv, Array(0..<UInt32(n * 3)))
        }
    }
}

/// บรรยากาศเสมือน 360 องศา: ท้องฟ้าเป็นภาพรอบตัว พื้นกับต้นไม้เป็นโมเดลจริง เดินแล้วมุมมองเปลี่ยน
@MainActor final class WorldScene {
    struct Info { let name: String; let colors: [UInt32]; let ground: UInt32; let fog: UInt32; let startZ: Double }
    static let all = [
        Info(name: "ภูเขายามเช้า", colors: [0x3F6BA8, 0xE59B86, 0xFFD3A1], ground: 0x5E7F45, fog: 0xFFD3A1, startZ: 0),
        Info(name: "ชายหาดพลบค่ำ", colors: [0x2B3A78, 0xE0647A, 0xFFB36B], ground: 0xC99A6C, fog: 0xFFB36B, startZ: 9),
        Info(name: "หิมะแสงเหนือ", colors: [0x081233, 0x1E8F80, 0x3C6F8F], ground: 0x7F9CC8, fog: 0x3C6F8F, startZ: 0),
        Info(name: "ดาวสีชมพู", colors: [0x1B0F3F, 0x6F2F7C, 0xE87F9A], ground: 0x8A3F6A, fog: 0xE87F9A, startZ: 0)]
    let index: Int
    let root = Entity()
    let ground = Entity()
    let sky = ModelEntity()
    let yaw: Float
    private let start: V3
    private let floorY: Float
    private let h0: Double
    private var lift: Float = 0

    init?(raw: WorldRaw, eye: V3, yaw: Float, floorY: Float) {
        index = raw.index; self.yaw = yaw; self.start = eye; self.floorY = floorY
        h0 = WorldScene.height(raw.index, 0, WorldScene.all[raw.index].startZ)
        guard let ct = Kit.texture(raw.colors, mips: false), let st = Kit.texture(raw.sky, mips: false), let sm = WorldScene.domeMesh else { return nil }
        var d = MeshDescriptor(name: "ground"); d.positions = MeshBuffers.Positions(raw.positions); d.textureCoordinates = MeshBuffers.TextureCoordinates(raw.uvs); d.primitives = .triangles(raw.indices)
        guard let gm = try? MeshResource.generate(from: [d]) else { return nil }
        var g = UnlitMaterial(); g.color = .init(tint: .white, texture: .init(ct))
        var s = UnlitMaterial(); s.color = .init(tint: .white, texture: .init(st))
        ground.addChild(ModelEntity(mesh: gm, materials: [g]))
        sky.model = ModelComponent(mesh: sm, materials: [s])
        root.addChild(ground); root.addChild(sky)
        let q = simd_quatf(angle: -yaw, axis: V3(0, 1, 0)); ground.orientation = q; sky.orientation = q
        update(eye: eye, stride: 1, dt: 1)
    }
    private static let domeMesh = dome()
    /// ให้พื้นตามเท้า: เดินขึ้นเนินแล้วสูงขึ้นจริง
    func update(eye: V3, stride: Float, dt: Float) {
        let d = V3(eye.x - start.x, 0, eye.z - start.z), v = simd_quatf(angle: yaw, axis: V3(0, 1, 0)).act(d) * stride
        let h = Float(WorldScene.height(index, Double(v.x), Double(v.z) + WorldScene.all[index].startZ) - h0)
        lift += (h - lift) * (1 - exp(-dt * 5))
        let off = simd_quatf(angle: -yaw, axis: V3(0, 1, 0)).act(v)
        ground.position = V3(eye.x - off.x, floorY - lift, eye.z - off.z)
        sky.position = eye
    }
    static func image(_ n: String, _ e: String) -> CGImage? {
        guard let u = Bundle.main.url(forResource: n, withExtension: e), let d = try? Data(contentsOf: u) else { return nil }
        return UIImage(data: d)?.cgImage
    }
    /// โดมฟ้า มองจากด้านใน
    private static func dome(_ r: Float = 220) -> MeshResource? {
        let U = 64, W = 32; var pos = [V3](), uv = [SIMD2<Float>](), ix = [UInt32]()
        for j in 0...W { for i in 0...U {
            let u = Float(i) / Float(U), v = Float(j) / Float(W), a = (u - 0.5) * 2 * .pi, b = (v - 0.5) * .pi
            pos.append(V3(sin(a) * cos(b), sin(b), -cos(a) * cos(b)) * r); uv.append(SIMD2(u, v))
        } }
        for j in 0..<W { for i in 0..<U {
            let a = UInt32(j * (U + 1) + i), b = a + 1, c = a + UInt32(U + 1), d = c + 1
            ix += [a, b, d, a, d, c]
        } }
        var m = MeshDescriptor(name: "dome"); m.positions = MeshBuffers.Positions(pos); m.textureCoordinates = MeshBuffers.TextureCoordinates(uv); m.primitives = .triangles(ix)
        return try? MeshResource.generate(from: [m])
    }
    // MARK: ความสูงพื้น (สูตรเดียวกับตอนสร้างโมเดล)
    private static func hash(_ x: Double, _ y: Double) -> Double { let s = sin(x * 127.1 + y * 311.7) * 43758.5453; return s - floor(s) }
    private static func noise(_ x: Double, _ y: Double) -> Double {
        let i = floor(x), j = floor(y), f = x - i, g = y - j, u = f * f * (3 - 2 * f), v = g * g * (3 - 2 * g)
        let a = hash(i, j), b = hash(i + 1, j), c = hash(i, j + 1), d = hash(i + 1, j + 1)
        let top = a + (b - a) * u, side = (c - a) * v, mix = (a - b - c + d) * u * v
        return (top + side + mix) * 2 - 1
    }
    static func height(_ i: Int, _ x: Double, _ z: Double) -> Double {
        switch i {
        case 0: return 3.2 * noise(x / 26, z / 26) + 0.7 * noise(x / 7, z / 7)
        case 1: return z > 0 ? min(2.6, z * 0.075) + 0.35 * noise(x / 6, z / 6) * min(1, z / 8) : max(-0.6, z * 0.12)
        case 2: return 2.6 * noise(x / 24, z / 24) + 0.4 * noise(x / 6, z / 6)
        default: return 4.2 * abs(noise(x / 30, z / 18)) + 0.6 * noise(x / 8, z / 8)
        }
    }
}
