import Vision
import ARKit
import UIKit

/// หามือในภาพกล้องด้วย Vision ของ Apple ทำงานนอกเธรดหลัก
final class HandFinder {
    typealias Raw = HandRaw
    private var q = DispatchQueue(label: "hand.finder", qos: .userInteractive)
    private static func make() -> VNDetectHumanHandPoseRequest { let r = VNDetectHumanHandPoseRequest(); r.maximumHandCount = 4 /* เผื่อมือคนอื่นในภาพ แล้วค่อยคัดเหลือมือเรา */; return r }
    private var request = HandFinder.make(), busy = false, sentAt = 0.0, turn = 0
    /// จำนวนครั้งที่ตัวหามือค้างแล้วต้องเริ่มใหม่ และจำนวนครั้งที่ระบบแจ้งว่าหาไม่สำเร็จติดกัน
    private(set) var restarts = 0, failures = 0
    private static let names: [VNHumanHandPoseObservation.JointName] = [.wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip, .indexMCP, .indexPIP, .indexDIP, .indexTip, .middleMCP, .middlePIP, .middleDIP, .middleTip, .ringMCP, .ringPIP, .ringDIP, .ringTip, .littleMCP, .littlePIP, .littleDIP, .littleTip]
    var onHand: (([Raw], Double) -> Void)?

    /// จุดในภาพกล้อง (0–1) มุมซ้ายบนเป็น 0 ใช้ช่วยตัวจับมือ AI เวลาหามือไม่เจอ
    static func spots(_ r: VNHumanHandPoseObservation, flipped: Bool) -> [CGPoint]? {
        guard let all = try? r.recognizedPoints(.all) else { return nil }
        var pts: [CGPoint] = [], sum: Float = 0
        for n in names { guard let p = all[n] else { return nil }; sum += p.confidence; let u = p.location.x, v = 1 - p.location.y; pts.append(flipped ? CGPoint(x: 1 - u, y: 1 - v) : CGPoint(x: u, y: v)) }
        return sum / 21 > 0.35 ? pts : nil
    }
    /// display = แปลงพิกัดภาพกล้อง (0–1) เป็นพิกัดจอ (0–1)
    @discardableResult
    func feed(_ pixel: CVPixelBuffer, depth: CVPixelBuffer?, time: TimeInterval, orientation: UIInterfaceOrientation, display: CGAffineTransform, view: CGSize) -> Bool {
        let now = CACurrentMediaTime()
        // ตัวหามือค้าง (เกิดได้ตอนเครื่องร้อนหรือเพิ่งกลับเข้าแอป): ทิ้งคิวเดิมแล้วเริ่มใหม่ ไม่ต้องปิดแอป
        if busy, now - sentAt > 2 { busy = false; restarts += 1; q = DispatchQueue(label: "hand.finder.\(restarts)", qos: .userInteractive); request = HandFinder.make() }
        guard !busy else { return false }
        busy = true; sentAt = now; turn += 1; let mine = turn, work = request
        q.async { [self] in
            let t0 = CACurrentMediaTime(), raw = autoreleasepool { find(work, pixel, depth, time, orientation, display, view) }, ms = (CACurrentMediaTime() - t0) * 1000
            DispatchQueue.main.async { [self] in
                guard mine == turn else { return } // ผลจากคิวที่ถูกทิ้งไปแล้ว
                busy = false; failures = raw == nil ? failures + 1 : 0; onHand?(raw ?? [], ms)
            }
        }
        return true
    }
    /// nil = ระบบหามือไม่สำเร็จ (ไม่ใช่ไม่มีมือ)
    private func find(_ request: VNDetectHumanHandPoseRequest, _ pixel: CVPixelBuffer, _ depth: CVPixelBuffer?, _ time: TimeInterval, _ o: UIInterfaceOrientation, _ display: CGAffineTransform, _ view: CGSize) -> [Raw]? {
        let e: CGImagePropertyOrientation = o == .landscapeLeft ? .down : o == .portrait ? .right : o == .portraitUpsideDown ? .left : .up
        let h = VNImageRequestHandler(cvPixelBuffer: pixel, orientation: e, options: [:])
        do { try h.perform([request]) } catch { return nil }
        var out: [Raw] = []
        for r in request.results ?? [] {
            guard let x = read(r, depth, time, e, display, view) else { continue }
            // บางครั้งระบบเห็นมือเดียวเป็นสองมือซ้อนกัน เก็บไว้แค่มือเดียว
            let twin = out.contains { o in
                var d: CGFloat = 0; for i in 0..<21 { d += hypot(o.points[i].x - x.points[i].x, o.points[i].y - x.points[i].y) / 21 }
                return d < hypot(o.points[9].x - o.points[0].x, o.points[9].y - o.points[0].y) * 0.45
            }
            if !twin { out.append(x) }
        }
        return out
    }
    private func read(_ r: VNHumanHandPoseObservation, _ depth: CVPixelBuffer?, _ time: TimeInterval, _ e: CGImagePropertyOrientation, _ display: CGAffineTransform, _ view: CGSize) -> Raw? {
        guard let all = try? r.recognizedPoints(.all) else { return nil }
        var pts: [CGPoint] = [], cam: [CGPoint] = [], sure: [Float] = [], tip = CGPoint.zero, joint = CGPoint.zero
        for n in HandFinder.names {
            guard let p = all[n] else { return nil }
            sure.append(p.confidence)
            let u = p.location.x, v = 1 - p.location.y // พิกัดในภาพที่ตั้งตรงแล้ว มุมซ้ายบนเป็น 0
            let raw: CGPoint
            switch e {
            case .down: raw = CGPoint(x: 1 - u, y: 1 - v)
            case .right: raw = CGPoint(x: v, y: 1 - u)
            case .left: raw = CGPoint(x: 1 - v, y: u)
            default: raw = CGPoint(x: u, y: v)
            }
            if n == .indexTip { tip = raw } else if n == .indexDIP { joint = raw }
            cam.append(raw); let s = raw.applying(display)
            pts.append(CGPoint(x: s.x * view.width, y: s.y * view.height))
        }
        // ต้องเห็นฝ่ามือชัดพอ ส่วนปลายนิ้วที่ถูกบังยังรับไว้ได้ (ตอนจีบปลายนิ้วมักหลบหลังนิ้วอื่น)
        guard sure.reduce(0, +) / 21 > 0.25, [0, 5, 9, 13, 17].map({ sure[$0] }).min() ?? 0 > 0.12 else { return nil }
        let right: Bool? = r.chirality == .right ? true : r.chirality == .left ? false : nil
        // ท่อนแขน = ต่อจากข้อมือออกไปทางตรงข้ามกับนิ้ว
        let a = cam[0], m = cam[9], arm = [0.7, 0.9, 1.1].map { k in CGPoint(x: a.x + (a.x - m.x) * k, y: a.y + (a.y - m.y) * k) }
        var out = Raw(points: pts, right: right, time: time, tipDepth: sure[8] < 0.1 ? nil : depth.flatMap { HandFinder.sample($0, CGPoint(x: tip.x + (joint.x - tip.x) * 0.35, y: tip.y + (joint.y - tip.y) * 0.35)) }) // วัดถัดจากปลายนิ้วเข้ามานิด ตรงปลายสุดมักโดนฉากหลัง
        out.sure = sure
        if let depth { out.far = HandFinder.middle(depth, [0, 1, 5, 9, 13, 17].map { cam[$0] }, 3); out.arm = HandFinder.middle(depth, arm, 2) }
        return out
    }
    /// ระยะกลางๆ ของหลายจุด (nil = มีจุดที่วัดได้ไม่พอ)
    private static func middle(_ d: CVPixelBuffer, _ at: [CGPoint], _ least: Int) -> Float? {
        guard CVPixelBufferGetPixelFormatType(d) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(d, .readOnly); defer { CVPixelBufferUnlockBaseAddress(d, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(d) else { return nil }
        let w = CVPixelBufferGetWidth(d), h = CVPixelBufferGetHeight(d), row = CVPixelBufferGetBytesPerRow(d); var v: [Float] = []
        for p in at {
            let x = Int(p.x * CGFloat(w)), y = Int(p.y * CGFloat(h)); guard x >= 0, y >= 0, x < w, y < h else { continue }
            let z = base.advanced(by: y * row + x * 4).assumingMemoryBound(to: Float.self).pointee; if z > 0.08, z < 12 { v.append(z) }
        }
        guard v.count >= least else { return nil }
        v.sort(); return v[v.count / 2]
    }
    /// ระยะ (เมตร) ของคนในภาพตรงจุดนั้น เอาค่าใกล้สุดในบริเวณเล็กๆ เพราะขอบนิ้วมักปนกับฉากหลัง
    private static func sample(_ d: CVPixelBuffer, _ p: CGPoint) -> Float? {
        guard CVPixelBufferGetPixelFormatType(d) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(d, .readOnly); defer { CVPixelBufferUnlockBaseAddress(d, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(d) else { return nil }
        let w = CVPixelBufferGetWidth(d), h = CVPixelBufferGetHeight(d), row = CVPixelBufferGetBytesPerRow(d), x = Int(p.x * CGFloat(w)), y = Int(p.y * CGFloat(h))
        var v: [Float] = []
        for j in (y - 3)...(y + 3) where j >= 0 && j < h { for i in (x - 3)...(x + 3) where i >= 0 && i < w {
            let z = base.advanced(by: j * row + i * 4).assumingMemoryBound(to: Float.self).pointee; if z > 0.08, z < 1.5 { v.append(z) }
        } }
        guard v.count >= 5 else { return nil }
        v.sort(); return v[v.count / 5]
    }
}
