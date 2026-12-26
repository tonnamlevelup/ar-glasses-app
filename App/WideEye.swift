import AVFoundation
import UIKit
import simd

/// กล้องอัลตร้าไวด์ด้านหลัง ใช้ในโหมดแว่นแทนกล้องของ ARKit ซึ่งเปิดกล้องตัวนี้ไม่ได้
/// ภาพกว้างราว 107 องศา เกือบเต็มเลนส์ของแว่น และกว้าง 1920 จุด พอดีกับความละเอียดของจอเมื่อมองผ่านเลนส์
///
/// เปิดกล้องต่อจาก ARKit ในแอปเดียวกันเป็นจุดที่ระบบโยนข้อผิดพลาดได้ง่าย โดยเฉพาะ iPhone 17 กับ iOS 26 ขึ้นไป จึงระวังสามอย่าง
/// 1. รอให้ ARKit คืนกล้องก่อน แล้วลองได้ห้าครั้ง ครั้งหลังๆ ตั้งค่าน้อยลงเรื่อยๆ
/// 2. เลือกรูปแบบสีหลังเลือกรูปแบบภาพ และต้องอยู่ในรายการที่เครื่องรับ
/// 3. ไม่ทิ้ง AVCaptureSession ที่เคยสร้าง เพราะระบบอาจสั่งปิดแอปตอนเก็บกวาดชุดที่ยังต่อสายอยู่
final class WideEye: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// lens = ระยะโฟกัสและจุดกลางของเลนส์ (จุดภาพ), hd = สีแบบ BT.709
    struct Shot { let pixel: CVPixelBuffer, time: Double, lens: Lens, hd: Bool }
    static let tries = 5
    /// work = สั่งเปิดปิดกล้อง, queue = รับภาพ แยกกันเพราะตอนสั่งเปิดต้องรอระบบ
    private let work = DispatchQueue(label: "wide.work", qos: .userInitiated), queue = DispatchQueue(label: "wide.eye", qos: .userInteractive), lock = NSLock()
    // ใช้บนคิว work เท่านั้น
    private var session: AVCaptureSession?, kept: [AVCaptureSession] = [], held: AVCaptureDevice?, listed = false
    // ใช้หลังล็อกเท่านั้น
    private var round = 0, way = 1, good = 1, first = true, shot: Shot?, fps = 0.0, before = 0.0, onShot: ((Shot) -> Void)?, gone = false, why = ""
    private func safe<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    /// ลองครบทุกครั้งแล้วยังเปิดไม่ได้ ไม่ต้องลองอีกจนกว่าจะเปิดแอปใหม่
    var dead: Bool { safe { gone } }
    /// สาเหตุล่าสุดที่กล้องยังไม่ส่งภาพ (ว่าง = ปกติ)
    var note: String { safe { why } }
    /// เรียกบนเธรดของกล้องทันทีที่ได้ภาพ (nil = เลิกฟัง)
    func listen(_ f: ((Shot) -> Void)?) { safe { onShot = f } }
    static var device: AVCaptureDevice? { AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) }

    /// เปิดกล้องหลังรอกี่วินาที
    func start(after wait: Double) {
        let r = safe { () -> Int in round += 1; shot = nil; fps = 0; before = 0; return round }
        work.asyncAfter(deadline: .now() + wait) { [self] in open(r, 1) }
    }
    /// ปิดกล้อง done = ทำต่อบนเธรดหลักเมื่อปิดสนิทแล้ว ARKit จะได้เปิดกล้องของมันได้
    func stop(_ done: @escaping @Sendable () -> Void) {
        safe { round += 1; shot = nil }
        work.async { [self] in halt(); DispatchQueue.main.async(execute: done) }
    }
    #if targetEnvironment(simulator)
    /// ภาพจากกล้องจำลอง เข้าทางเดียวกับภาพจริง
    func fake(_ s: Shot) { lock.lock(); shot = s; let tell = onShot; lock.unlock(); tell?(s) }
    #endif
    /// ภาพล่าสุด ถ้าใหม่กว่าเวลานี้
    func take(after t: Double) -> Shot? { safe { shot.flatMap { $0.time > t ? $0 : nil } } }
    var rate: Double { safe { fps } }

    // MARK: ลำดับการเปิด
    /// หยุดกล้องแต่เก็บชุดไว้ใช้ต่อ
    private func halt() {
        if let s = session, let bad = ARCatch({ s.stopRunning() }) { Trace.mark("กว้าง: ปิดกล้องไม่เรียบร้อย " + bad) }
        safe { shot = nil } // ภาพที่มาถึงระหว่างรอปิด
    }
    private func open(_ r: Int, _ n: Int) {
        guard safe({ round == r && !gone }) else { return } // เลิกใช้หรือสั่งเปิดใหม่ไปแล้ว
        halt(); let w = safe { () -> Int in first = true; way = min(WideEye.tries, good + n - 1); return way }
        // ชุดที่เคยได้ภาพใช้ต่อได้เลย แค่ตั้งรูปแบบภาพใหม่ เพราะ ARKit อาจเปลี่ยนไว้ระหว่างนั้น
        let used = session != nil, s = session ?? AVCaptureSession(); if !used { kept.append(s); hear(s) }
        var ok = false; let bad = ARCatch { ok = used ? reset(s, w) : build(s, w); if ok { s.startRunning() } }
        if let d = held { held = nil; _ = ARCatch { d.unlockForConfiguration() } }
        guard bad == nil, ok else { session = nil; retry(r, n, bad ?? note); return }
        session = s; Trace.mark("กว้าง: สั่งเปิดกล้องแล้ว ครั้งที่ \(n) วิธีที่ \(w) เปิดอยู่ \(s.isRunning) ถูกขัด \(s.isInterrupted)"); watch(r, n)
    }
    /// สั่งเปิดแล้วต้องได้ภาพใน 1.3 วินาที ไม่อย่างนั้นถือว่าไม่สำเร็จ ถ้าถูกขัดจังหวะอยู่ (สายเข้า หรือแอปอื่นใช้กล้อง) ระบบจะเปิดต่อให้เอง
    private func watch(_ r: Int, _ n: Int) {
        work.asyncAfter(deadline: .now() + 1.3) { [self] in
            guard safe({ round == r && first }), let s = session else { return }
            if s.isInterrupted { watch(r, n) } else { let text = "ไม่มีภาพ เปิดอยู่ \(s.isRunning)"; halt(); session = nil; retry(r, n, text) }
        }
    }
    private func retry(_ r: Int, _ n: Int, _ text: String) {
        Trace.mark("กว้าง: ครั้งที่ \(n) ไม่ได้ " + text); safe { why = text }
        if n < WideEye.tries { work.asyncAfter(deadline: .now() + 0.4) { [self] in open(r, n + 1) } } else { safe { if round == r { gone = true } } }
    }
    private func hear(_ s: AVCaptureSession) {
        for (name, key) in [("AVCaptureSessionRuntimeErrorNotification", "AVCaptureSessionErrorKey"), ("AVCaptureSessionWasInterruptedNotification", "AVCaptureSessionInterruptionReasonKey")] {
            NotificationCenter.default.addObserver(forName: Notification.Name(name), object: s, queue: nil) { [weak self] m in
                let v = m.userInfo?[key], text = (v as? NSError).map { "\($0.domain) \($0.code)" } ?? "ถูกขัด \(v.map { "\($0)" } ?? "-")"
                Trace.mark("กว้าง: กล้องแจ้งว่า " + text); if let self { self.safe { self.why = text } }
            }
        }
    }

    // MARK: ตั้งกล้อง
    private func fail(_ text: String) -> Bool { safe { why = text }; return false }
    private func build(_ s: AVCaptureSession, _ way: Int) -> Bool {
        guard let d = WideEye.device else { return fail("ไม่พบกล้อง") }
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: d) } catch { let e = error as NSError; return fail("\(e.domain) \(e.code)") }
        s.beginConfiguration(); defer { s.commitConfiguration() }
        s.automaticallyConfiguresCaptureDeviceForWideColor = false
        guard s.canAddInput(input) else { return fail("ต่อกล้องไม่ได้") }
        s.addInput(input)
        let out = AVCaptureVideoDataOutput(); out.alwaysDiscardsLateVideoFrames = true
        guard s.canAddOutput(out) else { return fail("รับภาพไม่ได้") }
        s.addOutput(out); Trace.mark("กว้าง: ต่อสายแล้ว")
        guard shape(s, d, way) else { return false }
        // รูปแบบสีขึ้นกับรูปแบบภาพที่เลือก ขอแบบที่เครื่องไม่รับแล้วระบบจะโยนข้อผิดพลาด (เจอบ่อยบน iPhone 17)
        let color = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard out.availableVideoPixelFormatTypes.contains(color) else { return fail("ไม่มีสีแบบ 420f") }
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: color]; out.setSampleBufferDelegate(self, queue: queue)
        if way < 4, let c = out.connection(with: .video) {
            if c.isVideoStabilizationSupported, c.preferredVideoStabilizationMode != .off { c.preferredVideoStabilizationMode = .off } // กันสั่นจะเลื่อนภาพเอง ทำให้ห้องไม่ตรงกับทิศหัว
            if c.isCameraIntrinsicMatrixDeliverySupported { c.isCameraIntrinsicMatrixDeliveryEnabled = true } // ขอได้เมื่อปิดกันสั่นแล้ว
        }
        Trace.mark("กว้าง: ตั้งกล้องแล้ว"); return true
    }
    private func reset(_ s: AVCaptureSession, _ way: Int) -> Bool {
        guard let d = WideEye.device else { return fail("ไม่พบกล้อง") }
        s.beginConfiguration(); defer { s.commitConfiguration() }; return shape(s, d, way)
    }
    /// เลือกรูปแบบภาพ วิธีที่ 1-2 = 4:3 กว้าง 1920 ที่ 60 ภาพ/วิ · 3 = แบบเดียวกันแต่ให้กล้องเลือกความเร็วเอง · 4-5 = แบบสำเร็จรูปของระบบ ไม่แตะตัวกล้องเลย
    private func shape(_ s: AVCaptureSession, _ d: AVCaptureDevice, _ way: Int) -> Bool {
        if way >= 4 {
            let p: AVCaptureSession.Preset = way == 4 ? .hd1920x1080 : .high
            guard s.canSetSessionPreset(p) else { return fail("ไม่มีแบบสำเร็จรูป") }
            s.sessionPreset = p; return true
        }
        func top(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0 }
        func code(_ f: AVCaptureDevice.Format) -> UInt32 { CMFormatDescriptionGetMediaSubType(f.formatDescription) }
        func name(_ f: AVCaptureDevice.Format) -> String { let c = code(f), b = [24, 16, 8, 0].map { (n: UInt32) -> UInt8 in UInt8(truncatingIfNeeded: c >> n) }; return String(decoding: b, as: UTF8.self) + "/\(Int(top(f)))/\(Int(f.videoFieldOfView))" }
        let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, tight = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let wide = d.formats.filter { f in let z = CMVideoFormatDescriptionGetDimensions(f.formatDescription); return z.width == 1920 && z.height == 1440 }
        if !listed { listed = true; Trace.mark("กว้าง: กล้องมี \(d.formats.count) แบบ ที่ 1920x1440 คือ " + wide.map(name).joined(separator: " ")) }
        // ได้ 60 ภาพ/วิ ก่อน แล้วมุมกว้างที่สุด แล้วสีเต็มช่วง
        func rank(_ f: AVCaptureDevice.Format) -> (Double, Float, Int) { (min(60, top(f)), f.videoFieldOfView, code(f) == full ? 1 : 0) }
        let fits = wide.filter { (code($0) == full || code($0) == tight) && top($0) >= 1 }
        guard let f = fits.max(by: { rank($0) < rank($1) }) else { return fail("ไม่มีแบบ 1920x1440") }
        do { try d.lockForConfiguration() } catch { return fail("ล็อกกล้องไม่ได้ \((error as NSError).code)") }
        held = d; if s.canSetSessionPreset(.inputPriority) { s.sessionPreset = .inputPriority } // ใช้รูปแบบภาพที่เลือกเอง
        d.activeFormat = f
        if way < 3 { let t = CMTime(value: 1, timescale: CMTimeScale(min(60, top(f)))); d.activeVideoMinFrameDuration = t; d.activeVideoMaxFrameDuration = t }
        if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
        d.unlockForConfiguration(); held = nil; return true
    }

    // MARK: รับภาพ
    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let p = CMSampleBufferGetImageBuffer(buffer), CVPixelBufferGetPlaneCount(p) >= 2 else { return }
        let w = Float(CVPixelBufferGetWidth(p)), h = Float(CVPixelBufferGetHeight(p)), t = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        guard t.isFinite, w > 64, h > 64 else { return }
        var lens = Lens(fx: w / 2.66, fy: w / 2.66, cx: w / 2, cy: h / 2) // 107 องศา ใช้ถ้าเครื่องไม่บอกค่าเลนส์
        if let d = CMGetAttachment(buffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? NSData, d.length >= MemoryLayout<matrix_float3x3>.size {
            var m = matrix_float3x3(); d.getBytes(&m, length: MemoryLayout<matrix_float3x3>.size)
            if m.columns.0.x > w * 0.2, m.columns.0.x < w * 2, m.columns.1.y > h * 0.2 { lens = Lens(fx: m.columns.0.x, fy: m.columns.1.y, cx: m.columns.2.x, cy: m.columns.2.y) }
        }
        let matrix = CVBufferCopyAttachment(p, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let s = Shot(pixel: p, time: t, lens: lens, hd: matrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String))
        lock.lock(); let new = first; if new { first = false; good = way; why = "" }
        shot = s; if before > 0, t > before { fps += (1 / (t - before) - fps) * 0.08 }; before = t; let tell = onShot; lock.unlock()
        if new { Trace.mark("กว้าง: ได้ภาพแรก \(Int(w))x\(Int(h)) fx \(Int(lens.fx))") }
        tell?(s)
    }
}
