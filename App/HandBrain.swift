import ARKit
import CoreML
import UIKit
import Vision

/// ค่าระยะที่ iPhone วัดจากภาพ อ่านทีละจุด
final class DepthMap {
    private let d: CVPixelBuffer, base: UnsafeMutableRawPointer, w: Int, h: Int, row: Int
    private var isOpen = true
    init?(_ d: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(d) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(d, .readOnly)
        guard let b = CVPixelBufferGetBaseAddress(d) else { CVPixelBufferUnlockBaseAddress(d, .readOnly); return nil }
        self.d = d; base = b; w = CVPixelBufferGetWidth(d); h = CVPixelBufferGetHeight(d); row = CVPixelBufferGetBytesPerRow(d)
    }
    func close() { if isOpen { isOpen = false; CVPixelBufferUnlockBaseAddress(d, .readOnly) } }
    deinit { close() }
    private func at(_ x: Int, _ y: Int) -> Float { base.advanced(by: y * row + x * 4).assumingMemoryBound(to: Float.self).pointee }
    /// ระยะกลางๆ ของหลายจุด (nil = มีจุดที่วัดได้ไม่พอ)
    func middle(_ p: [CGPoint], _ least: Int) -> Float? {
        var v: [Float] = []
        for q in p { let x = Int(q.x * CGFloat(w)), y = Int(q.y * CGFloat(h)); guard x >= 0, y >= 0, x < w, y < h else { continue }; let z = at(x, y); if z > 0.08, z < 12 { v.append(z) } }
        guard v.count >= least else { return nil }
        v.sort(); return v[v.count / 2]
    }
}

/// ตัวจับมือใหม่: โมเดลหาฝ่ามือกับโมเดล 21 จุด (MediaPipe ของ Google แปลงเป็น Core ML) ทำงานบน Neural Engine ในเครื่อง
/// ใช้เวลาไม่กี่มิลลิวินาทีต่อมือ จึงตามมือได้ถึง 60 ครั้งต่อวินาที
final class HandBrain: HandNets {
    struct Frame {
        let pixel: CVPixelBuffer, depth: CVPixelBuffer?, time: TimeInterval, lens: Lens
        /// กล้องถูกถือกลับหัว (จอหันไปอีกด้าน)
        let flipped: Bool, display: CGAffineTransform, view: CGSize, pose: Pose
        /// ภาพกล้องถูกขยายกี่เท่าก่อนขึ้นจอ
        var zoom: CGFloat = 1
        func onScreen(_ p: CGPoint) -> CGPoint { let s = p.applying(display); return CGPoint(x: s.x * view.width, y: s.y * view.height) }
    }
    /// ข้อมูลไว้บอกผู้ใช้ว่าทำไมจับมือไม่ได้
    struct Report { var strangers = 0, close = false, edge = false, faint = false }
    enum Phase { case off, loading, ready, failed }

    private let q = DispatchQueue(label: "hand.brain", qos: .userInteractive), tracker = HandTracker(), cropper = Cropper()
    private var marksNet: MLModel?, palmNet: MLModel?, marksIn: MLFeatureProvider?, palmIn: MLFeatureProvider?, marksImage: CVPixelBuffer?, palmImage: CVPixelBuffer?
    private var planes: CameraPlanes?, depth: DepthMap?, frame: Frame?
    private let second: VNDetectHumanHandPoseRequest = { let r = VNDetectHumanHandPoseRequest(); r.maximumHandCount = 2; return r }()
    // ใช้บนเธรดหลักเท่านั้น
    private(set) var phase = Phase.off
    private var busySince = 0.0, busy = false
    var onHands: (([HandRaw], Double, Report) -> Void)?
    /// ขนาดมือที่เรียนรู้ไว้ และการผ่อนแรงตอนเครื่องร้อน
    func set(scale: Float? = nil, ease: Double? = nil) { q.async { [self] in if let s = scale { tracker.scale = s }; if let e = ease { tracker.ease = e } } }
    private(set) var scale: Float = 1

    // MARK: โหลดโมเดล
    func load(_ done: @escaping (Bool) -> Void) {
        guard phase == .off || phase == .failed else { return }
        phase = .loading
        q.async { [self] in
            let ok = open()
            DispatchQueue.main.async { [self] in phase = ok ? .ready : .failed; done(ok) }
        }
    }
    private func open() -> Bool {
        func image(_ n: Int) -> CVPixelBuffer? {
            var b: CVPixelBuffer?; CVPixelBufferCreate(kCFAllocatorDefault, n, n, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferMetalCompatibilityKey: true] as [CFString: Any] as CFDictionary, &b); return b
        }
        guard let x = image(HandGeo.input), let y = image(HandGeo.grid) else { return false }
        marksImage = x; palmImage = y
        marksIn = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: x)]); palmIn = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: y)])
        // ชิปที่เร็วสุดก่อน (เว้น GPU ไว้ให้ภาพ AR) ถ้าคำตอบไม่ตรงกับภาพอ้างอิงค่อยลองชิปถัดไป
        #if targetEnvironment(simulator)
        let list: [MLComputeUnits] = [.cpuOnly]
        #else
        let list: [MLComputeUnits] = [.cpuAndNeuralEngine, .cpuAndGPU, .cpuOnly]
        #endif
        for u in list {
            let c = MLModelConfiguration(); c.computeUnits = u
            func net(_ n: String) -> MLModel? { Bundle.main.url(forResource: n, withExtension: "mlmodelc").flatMap { try? MLModel(contentsOf: $0, configuration: c) } }
            marksNet = net("HandMarks"); palmNet = net("PalmFinder")
            if proof() { return true }
        }
        return false
    }
    /// ค่าคลาดเคลื่อนจากคำตอบอ้างอิงตอนเปิดแอป (พิกเซลในภาพ 224)
    private(set) var drift: Float = -1
    /// คำตอบของโมเดลต้นฉบับกับภาพ check_hand.png
    private static let answer: [Float] = [104.1, 179.2, 139.0, 160.4, 155.0, 137.0, 165.9, 115.7, 175.0, 92.8, 129.1, 100.2, 137.1, 70.6, 142.8, 49.5, 146.0, 34.8, 105.3, 102.1, 100.7, 67.0, 98.8, 43.6, 96.6, 23.9, 83.6, 108.2, 78.1, 79.2, 76.0, 58.1, 73.5, 40.8, 64.0, 116.1, 58.3, 96.3, 53.6, 83.2, 49.5, 70.7]
    /// ให้โมเดลดูภาพมืออ้างอิงบนเครื่องนี้จริง แล้วเทียบกับคำตอบที่ถูก
    private func proof() -> Bool {
        guard let a = marksNet, let b = palmNet, let i = marksIn, let j = palmIn, paint("check_hand", marksImage), paint("check_palm", palmImage),
              let m = try? a.prediction(from: i), let v = HandBrain.floats(m, "marks"), v.count == 63, HandBrain.floats(m, "world")?.count == 63, let sure = HandBrain.floats(m, "presence")?.first, sure > 0.6 else { return false }
        var e: Float = 0; for k in 0..<21 { e += hypot(v[k * 3] - HandBrain.answer[k * 2], v[k * 3 + 1] - HandBrain.answer[k * 2 + 1]) / 21 }
        drift = e
        let n = Float(HandGeo.grid)
        guard e < 5, let p = try? b.prediction(from: j), let best = boxes(p, 0.4, Roi(x: n / 2, y: n / 2, size: n, turn: 0)).first else { return false }
        return abs((best.box.x + best.box.z) / 2 - 90.7) < 8 && abs((best.box.y + best.box.w) / 2 - 115.1) < 8
    }
    private func paint(_ name: String, _ to: CVPixelBuffer?) -> Bool {
        guard let to, let u = Bundle.main.url(forResource: name, withExtension: "png"), let d = try? Data(contentsOf: u), let cg = UIImage(data: d)?.cgImage else { return false }
        CVPixelBufferLockBaseAddress(to, []); defer { CVPixelBufferUnlockBaseAddress(to, []) }
        let w = CVPixelBufferGetWidth(to), h = CVPixelBufferGetHeight(to)
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(to), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(to), space: cg.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
    }

    // MARK: ทุกเฟรม
    /// ส่งภาพหนึ่งเฟรม คืน false ถ้ายังทำเฟรมก่อนไม่เสร็จ
    func feed(_ f: Frame) -> Bool {
        guard phase == .ready, !busy else { return false }
        busy = true; busySince = CACurrentMediaTime()
        q.async { [self] in
            let t0 = CACurrentMediaTime(); var note = Report(); let raw = autoreleasepool { look(f, &note) }, ms = (CACurrentMediaTime() - t0) * 1000, k = tracker.scale, report = note
            DispatchQueue.main.async { [self] in busy = false; scale = k; if phase == .ready { onHands?(raw, ms, report) } }
        }
        return true
    }
    /// พร้อมใช้และไม่ค้าง ถ้าค้างเกินหนึ่งวินาทีครึ่งให้ตัวสำรองทำแทนจนกว่าจะกลับมา
    var usable: Bool { phase == .ready && !(busy && CACurrentMediaTime() - busySince > 1.5) }
    /// เริ่มนับใหม่หลังแอปถูกพักหรือเปลี่ยนตัวจับมือ
    func forget() { busySince = CACurrentMediaTime(); q.async { [self] in tracker.reset() } }
    /// ทำงานหนึ่งเฟรมจนเสร็จ (เรียกบนคิวของตัวเอง หรือจากชุดทดสอบ)
    func look(_ f: Frame, _ report: inout Report) -> [HandRaw] {
        CVPixelBufferLockBaseAddress(f.pixel, .readOnly); defer { CVPixelBufferUnlockBaseAddress(f.pixel, .readOnly) }
        guard CVPixelBufferGetPlaneCount(f.pixel) >= 2, let y = CVPixelBufferGetBaseAddressOfPlane(f.pixel, 0), let c = CVPixelBufferGetBaseAddressOfPlane(f.pixel, 1) else { return [] }
        let W = CVPixelBufferGetWidth(f.pixel), H = CVPixelBufferGetHeight(f.pixel)
        planes = CameraPlanes(y: UnsafePointer(y.assumingMemoryBound(to: UInt8.self)), yRow: CVPixelBufferGetBytesPerRowOfPlane(f.pixel, 0), c: UnsafePointer(c.assumingMemoryBound(to: UInt8.self)), cRow: CVPixelBufferGetBytesPerRowOfPlane(f.pixel, 1), width: W, height: H, full: CVPixelBufferGetPixelFormatType(f.pixel) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        depth = f.depth.flatMap { DepthMap($0) }; frame = f
        defer { planes = nil; depth?.close(); depth = nil; frame = nil }
        let found = tracker.step(self, time: f.time, lens: f.lens, up: SIMD2<Float>(0, f.flipped ? 1 : -1))
        report.strangers = tracker.strangers; report.faint = found.isEmpty && !tracker.tracks.isEmpty
        return found.map { h in
            var out = 0; let pts = h.marks.pts.map { p -> CGPoint in
                if p.x < 0 || p.y < 0 || p.x > Float(W) || p.y > Float(H) { out += 1 }
                return f.onScreen(CGPoint(x: CGFloat(p.x) / CGFloat(W), y: CGFloat(p.y) / CGFloat(H)))
            }
            if out > 5 { report.edge = true }; if h.far < 0.17 { report.close = true }
            let w = h.marks.world, b = max(0.01, HandSpace.bone(w)), deep = simd_distance(w[4], w[8]) / b
            // กางมือแค่ไหน วัดในสามมิติ มือเอียงก็ยังรู้ว่ากาง (ฝ่ามือกางจริงวัดได้ 2.4–2.9 กำมือไม่เกิน 1.6)
            let spread = min(simd_distance(w[8], w[0]) / 2.2, simd_distance(w[12], w[0]) / 2.25, simd_distance(w[16], w[0]) / 2.0) / b
            return HandRaw(points: pts, right: abs(h.right - 0.5) < 0.08 ? nil : h.right > 0.5, time: f.time, pose: f.pose, far: h.far, id: h.id, deep: CGFloat(deep), spread: CGFloat(spread), scale: tracker.scale, zoom: f.zoom,
                           elbow: f.depth == nil ? forearm(h.marks, h.id).map { f.onScreen(CGPoint(x: CGFloat($0.x) / CGFloat(W), y: CGFloat($0.y) / CGFloat(H))) } : nil)
        }
    }
    private var bends: [Int: Float] = [:]
    /// ท่อนแขนทอดไปทางไหนในภาพ: ลอง 19 มุมรอบข้อมือ เลือกทางที่สีเหมือนข้อมือต่อเนื่องไป งอข้อมือแล้วรูปแขนที่เจาะหน้าต่างจะไม่ผิดทาง คืนจุดที่เลยข้อมือไปหนึ่งฝ่ามือ
    private func forearm(_ m: Marks, _ id: Int) -> SIMD2<Float>? {
        guard let s = planes else { return nil }
        let w = m.at(0), v = w - m.at(9), z = m.size, l = max(simd_length(v), z * 0.8), u0 = v / max(1, simd_length(v))
        func look(_ p: SIMD2<Float>) -> V3? {
            let x = Int(p.x), y = Int(p.y); guard x >= 2, y >= 2, x < s.width - 2, y < s.height - 2 else { return nil }
            let e = s.c + (y / 2) * s.cRow + (x / 2) * 2, a = Int(s.y[y * s.yRow + x]) + Int(s.y[(y - 2) * s.yRow + x]) + Int(s.y[(y + 2) * s.yRow + x]) + Int(s.y[y * s.yRow + x - 2]) + Int(s.y[y * s.yRow + x + 2])
            return V3(Float(a) / 1275, Float(e[0]) / 255, Float(e[1]) / 255)
        }
        func mid(_ a: [Float]) -> Float { a.sorted()[a.count / 2] }
        var skin: [V3] = []; let n0 = SIMD2<Float>(-u0.y, u0.x)
        for r: Float in [0.02, -0.1, -0.22, -0.36] { for o: Float in [-0.1, 0, 0.1] { if let q = look(w + u0 * (r * l) + n0 * (o * z)) { skin.append(q) } } }
        guard skin.count >= 6 else { return nil }
        let c = V3(mid(skin.map { $0.x }), mid(skin.map { $0.y }), mid(skin.map { $0.z })), wide = 0.016 + 1.5 * mid(skin.map { hypot($0.y - c.y, $0.z - c.z) }), last = bends[id]
        var best: Float = -9, turn: Float = 0
        for k in -9...9 {
            let a = Float(k) * 0.157, u = SIMD2<Float>(u0.x * cos(a) - u0.y * sin(a), u0.x * sin(a) + u0.y * cos(a)), n = SIMD2<Float>(-u.y, u.x); var sum: Float = 0, count: Float = 0
            for r: Float in [0.5, 0.8, 1.15, 1.55, 2.0] { for o: Float in [-0.16, 0, 0.16] {
                guard let q = look(w + u * (r * l) + n * (o * z)) else { continue }
                let e = hypot(q.y - c.y, q.z - c.z) / wide, d = (q.x - c.x) / 0.3; sum += exp(-e * e - d * d); count += 1
            } }
            guard count >= 5 else { continue }
            var score = sum / count - abs(a) * 0.115; if let t = last { score -= abs(a - t) * 0.08 }
            if score > best { best = score; turn = a }
        }
        if best < 0 { turn = 0 }
        let t = last.map { $0 + (turn - $0) * 0.35 } ?? turn; if bends.count > 6 { bends = [:] }; bends[id] = t
        return w + SIMD2<Float>(u0.x * cos(t) - u0.y * sin(t), u0.x * sin(t) + u0.y * cos(t)) * l
    }

    // MARK: สิ่งที่ตัวติดตามเรียกใช้
    private func cut(_ r: Roi, _ n: Int, _ to: CVPixelBuffer?) -> Bool {
        guard let planes, let to, r.x.isFinite, r.y.isFinite, r.turn.isFinite, r.size > 12, r.size < 12000 else { return false }
        CVPixelBufferLockBaseAddress(to, []); defer { CVPixelBufferUnlockBaseAddress(to, []) }
        guard let b = CVPixelBufferGetBaseAddress(to) else { return false }
        cropper.cut(planes, r, n, b.assumingMemoryBound(to: UInt8.self), row: CVPixelBufferGetBytesPerRow(to)); return true
    }
    private static func floats(_ o: MLFeatureProvider, _ n: String) -> [Float]? {
        guard let a = o.featureValue(for: n)?.multiArrayValue else { return nil }
        if a.dataType == .float32, a.strides.last == 1 { let p = a.dataPointer.assumingMemoryBound(to: Float.self); return (0..<a.count).map { p[$0] } }
        return (0..<a.count).map { a[$0].floatValue }
    }
    func marks(_ r: Roi) -> Marks? {
        guard cut(r, HandGeo.input, marksImage), let net = marksNet, let i = marksIn, let o = try? net.prediction(from: i),
              let m = HandBrain.floats(o, "marks"), let w = HandBrain.floats(o, "world"), let s = HandBrain.floats(o, "presence")?.first, let e = HandBrain.floats(o, "side")?.first, m.count == 63, w.count == 63, s.isFinite, m.allSatisfy({ $0.isFinite }), w.allSatisfy({ $0.isFinite }) else { return nil }
        return HandGeo.marks(m, w, sure: s, right: e.isFinite ? e : 0.5, r)
    }
    func palms(_ least: Float) -> [Roi] {
        guard let p = planes, let net = palmNet, let i = palmIn else { return [] }
        let flip = frame?.flipped == true, full = Float(max(p.width, p.height)), size = min(full, (frame?.lens.fx ?? full) * 1.7), low = (full - size) * 0.1 // กล้องกว้าง: ดูช่วงกลางค่อนลงล่าง ที่มือมักอยู่
        let r = Roi(x: Float(p.width) / 2, y: Float(p.height) / 2 + (flip ? -low : low), size: size, turn: flip ? .pi : 0)
        guard cut(r, HandGeo.grid, palmImage), let o = try? net.prediction(from: i) else { return [] }
        return boxes(o, least, r).map { $0.roi }
    }
    private func boxes(_ o: MLFeatureProvider, _ least: Float, _ r: Roi) -> [PalmBox] {
        guard let s = o.featureValue(for: "scores")?.multiArrayValue, let b = o.featureValue(for: "boxes")?.multiArrayValue, s.dataType == .float32, b.dataType == .float32, s.strides.count == 3, b.strides.count == 3 else { return [] }
        let sp = s.dataPointer.assumingMemoryBound(to: Float.self), bp = b.dataPointer.assumingMemoryBound(to: Float.self), s1 = s.strides[1].intValue, b1 = b.strides[1].intValue, b2 = b.strides[2].intValue
        return HandGeo.palms(least, frame: r, score: { sp[$0 * s1] }, box: { bp[$0 * b1 + $1 * b2] })
    }
    func spare() -> [Roi] {
        guard let f = frame, let p = planes else { return [] }
        let h = VNImageRequestHandler(cvPixelBuffer: f.pixel, orientation: f.flipped ? .down : .up, options: [:])
        guard (try? h.perform([second])) != nil else { return [] }
        return (second.results ?? []).compactMap { HandFinder.spots($0, flipped: f.flipped) }.map { s in HandGeo.roi { SIMD2<Float>(Float(s[$0].x) * Float(p.width), Float(s[$0].y) * Float(p.height)) } }
    }
    func far(_ at: [SIMD2<Float>], least: Int) -> Float? {
        guard let d = depth, let p = planes else { return nil }
        return d.middle(at.map { CGPoint(x: CGFloat($0.x) / CGFloat(p.width), y: CGFloat($0.y) / CGFloat(p.height)) }, least)
    }
}
