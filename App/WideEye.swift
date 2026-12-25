import AVFoundation
import UIKit
import simd

/// กล้องอัลตร้าไวด์ด้านหลัง ใช้ในโหมดแว่นแทนกล้องของ ARKit ซึ่งเปิดกล้องตัวนี้ไม่ได้
/// ภาพกว้างราว 107 องศา เกือบเต็มเลนส์ของแว่น และกว้าง 1920 จุด พอดีกับความละเอียดของจอเมื่อมองผ่านเลนส์
final class WideEye: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// lens = ระยะโฟกัสและจุดกลางของเลนส์ (จุดภาพ), hd = สีแบบ BT.709
    struct Shot { let pixel: CVPixelBuffer, time: Double, lens: Lens, hd: Bool }
    /// work = สั่งเปิดปิดกล้อง, queue = รับภาพ แยกกันเพราะตอนสั่งเปิดต้องรอระบบ
    private let work = DispatchQueue(label: "wide.work", qos: .userInitiated), queue = DispatchQueue(label: "wide.eye", qos: .userInteractive), lock = NSLock()
    private var session: AVCaptureSession?, held: AVCaptureDevice?, ears: [NSObjectProtocol] = [] // ใช้บนคิว work เท่านั้น
    private var round = 0, first = true, shot: Shot?, fps = 0.0, before = 0.0, onShot: ((Shot) -> Void)?, gone = false, why = ""
    private func safe<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    /// ลองครบทุกครั้งแล้วยังเปิดไม่ได้ ไม่ต้องลองอีกจนกว่าจะเปิดแอปใหม่
    var dead: Bool { safe { gone } }
    /// สาเหตุล่าสุดที่กล้องยังไม่ส่งภาพ (ว่าง = ปกติ)
    var note: String { safe { why } }
    /// เรียกบนเธรดของกล้องทันทีที่ได้ภาพ (nil = เลิกฟัง)
    func listen(_ f: ((Shot) -> Void)?) { safe { onShot = f } }
    static var device: AVCaptureDevice? { AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) }

    /// เปิดกล้องหลังรอกี่วินาที: ARKit ใช้เวลาคืนกล้องหลังสั่งพัก ถ้าเข้าไปตั้งกล้องตอนนั้นระบบจะโยนข้อผิดพลาดจนแอปล้ม
    /// ถ้ายังไม่ได้ จะรื้อแล้วลองใหม่ทั้งชุดอีกสี่ครั้ง
    func start(after wait: Double) {
        let r = safe { () -> Int in round += 1; shot = nil; fps = 0; before = 0; return round }
        work.asyncAfter(deadline: .now() + wait) { [self] in open(r, 1) }
    }
    /// ปิดกล้อง done = ทำต่อบนเธรดหลักเมื่อปิดสนิทแล้ว ARKit จะได้เปิดกล้องของมันได้
    func stop(_ done: @escaping @Sendable () -> Void) {
        safe { round += 1; shot = nil }
        work.async { [self] in close(); DispatchQueue.main.async(execute: done) }
    }
    /// ภาพล่าสุด ถ้าใหม่กว่าเวลานี้
    func take(after t: Double) -> Shot? { safe { shot.flatMap { $0.time > t ? $0 : nil } } }
    var rate: Double { safe { fps } }

    private func close() {
        ears.forEach { NotificationCenter.default.removeObserver($0) }; ears = []
        if let s = session { session = nil; if let bad = ARCatch({ if s.isRunning { s.stopRunning() } }) { Trace.mark("กว้าง: ปิดกล้องไม่เรียบร้อย " + bad) } }
        safe { shot = nil } // ภาพที่มาถึงระหว่างรอปิด
    }
    private func open(_ r: Int, _ n: Int) {
        guard safe({ round == r && !gone }) else { return } // เลิกใช้หรือสั่งเปิดใหม่ไปแล้ว
        close(); let s = AVCaptureSession(); var ok = false; safe { first = true }
        let bad = ARCatch { ok = build(s); if ok { s.startRunning() } }
        if let d = held { held = nil; _ = ARCatch { d.unlockForConfiguration() } }
        guard bad == nil, ok else { retry(r, n, bad ?? note); return }
        session = s; listenTo(s); Trace.mark("กว้าง: สั่งเปิดกล้องแล้ว ครั้งที่ \(n) เปิดอยู่ \(s.isRunning) ถูกขัด \(s.isInterrupted)")
        watch(r, n)
    }
    /// สั่งเปิดแล้วต้องได้ภาพใน 1.5 วินาที ไม่อย่างนั้นถือว่าไม่สำเร็จ ถ้าถูกขัดจังหวะอยู่ (สายเข้า หรือแอปอื่นใช้กล้อง) ระบบจะเปิดต่อให้เอง
    private func watch(_ r: Int, _ n: Int) {
        work.asyncAfter(deadline: .now() + 1.5) { [self] in
            guard safe({ round == r && first }), let s = session else { return }
            if s.isInterrupted { watch(r, n) } else { retry(r, n, "ไม่มีภาพ เปิดอยู่ \(s.isRunning)") }
        }
    }
    private func retry(_ r: Int, _ n: Int, _ text: String) {
        Trace.mark("กว้าง: ครั้งที่ \(n) ไม่ได้ " + text); safe { why = text }
        if n < 5 { work.asyncAfter(deadline: .now() + 0.5) { [self] in open(r, n + 1) } } else { close(); safe { if round == r { gone = true } } }
    }
    private func listenTo(_ s: AVCaptureSession) {
        ears = [("AVCaptureSessionRuntimeErrorNotification", "AVCaptureSessionErrorKey"), ("AVCaptureSessionWasInterruptedNotification", "AVCaptureSessionInterruptionReasonKey")].map { name, key in
            NotificationCenter.default.addObserver(forName: Notification.Name(name), object: s, queue: nil) { [weak self] m in
                let v = m.userInfo?[key], text = (v as? NSError).map { "\($0.domain) \($0.code)" } ?? "ถูกขัด \(v.map { "\($0)" } ?? "-")"
                Trace.mark("กว้าง: กล้องแจ้งว่า " + text); if let self { self.safe { self.why = text } }
            }
        }
    }

    private func build(_ session: AVCaptureSession) -> Bool {
        guard let d = WideEye.device else { safe { why = "ไม่พบกล้อง" }; return false }
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: d) } catch { let e = error as NSError; safe { why = "\(e.domain) \(e.code)" }; return false }
        Trace.mark("กว้าง: พบกล้อง"); session.beginConfiguration(); defer { session.commitConfiguration() }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority } // ใช้รูปแบบภาพที่เลือกเองข้างล่าง
        guard session.canAddInput(input) else { safe { why = "ต่อกล้องไม่ได้" }; return false }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        out.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(out) else { safe { why = "รับภาพไม่ได้" }; return false }
        session.addOutput(out)
        // ภาพ 4:3 กว้าง 1920 ที่ได้ 60 ภาพ/วิ และมุมกว้างที่สุด
        func top(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0 }
        Trace.mark("กว้าง: ต่อสายแล้ว")
        let fits = d.formats.filter { f in
            let s = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return s.width == 1920 && s.height == 1440 && CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        let best = fits.max { a, b in
            let x = min(60, top(a)), y = min(60, top(b)); return x == y ? a.videoFieldOfView < b.videoFieldOfView : x < y
        }
        if let f = best, (try? d.lockForConfiguration()) != nil {
            held = d; Trace.mark("กว้าง: รูปแบบ \(Int(top(f))) ภาพ \(Int(f.videoFieldOfView)) องศา จาก \(fits.count)"); d.activeFormat = f
            let t = CMTime(value: 1, timescale: CMTimeScale(min(60, top(f))))
            d.activeVideoMinFrameDuration = t; d.activeVideoMaxFrameDuration = t
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration(); held = nil
        }
        Trace.mark("กว้าง: ตั้งรูปแบบแล้ว")
        if let c = out.connection(with: .video) {
            if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off } // กันสั่นจะเลื่อนภาพเอง ทำให้ห้องไม่ตรงกับทิศหัว
            if c.isCameraIntrinsicMatrixDeliverySupported { c.isCameraIntrinsicMatrixDeliveryEnabled = true } // ขอได้เมื่อปิดกันสั่นแล้ว
        }
        return true
    }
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
        lock.lock(); let new = first; first = false; why = ""; shot = s; if before > 0, t > before { fps += (1 / (t - before) - fps) * 0.08 }; before = t; let tell = onShot; lock.unlock()
        if new { Trace.mark("กว้าง: ได้ภาพแรก \(Int(w))x\(Int(h)) fx \(Int(lens.fx))") }
        tell?(s)
    }
}
