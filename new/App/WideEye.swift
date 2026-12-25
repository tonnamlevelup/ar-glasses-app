import AVFoundation
import UIKit
import simd

/// กล้องอัลตร้าไวด์ด้านหลัง ใช้ในโหมดแว่นแทนกล้องของ ARKit ซึ่งเปิดกล้องตัวนี้ไม่ได้
/// ภาพกว้างราว 107 องศา เกือบเต็มเลนส์ของแว่น และกว้าง 1920 จุด พอดีกับความละเอียดของจอเมื่อมองผ่านเลนส์
final class WideEye: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// lens = ระยะโฟกัสและจุดกลางของเลนส์ (จุดภาพ), hd = สีแบบ BT.709
    struct Shot { let pixel: CVPixelBuffer, time: Double, lens: Lens, hd: Bool }
    private let session = AVCaptureSession(), queue = DispatchQueue(label: "wide.eye", qos: .userInteractive), lock = NSLock()
    /// ระบบไม่ยอมให้ตั้งกล้องนี้ ไม่ต้องลองอีกจนกว่าจะเปิดแอปใหม่
    private(set) var dead = false
    private var built = false, first = true, shot: Shot?, fps = 0.0, before = 0.0, onShot: ((Shot) -> Void)?
    /// เรียกบนเธรดของกล้องทันทีที่ได้ภาพ (nil = เลิกฟัง)
    func listen(_ f: ((Shot) -> Void)?) { lock.lock(); onShot = f; lock.unlock() }
    static var device: AVCaptureDevice? { AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) }

    func start() {
        queue.async { [self] in
            guard !dead else { return }
            let bad = ARCatch {
                if !built { built = build() }
                lock.lock(); shot = nil; fps = 0; before = 0; lock.unlock(); Trace.mark("กว้าง: ตั้งกล้องแล้ว \(built)")
                if built, !session.isRunning { session.startRunning() }
            }
            // ระบบไม่ยอมให้ตั้งกล้องแบบนี้: เลิกใช้กล้องนี้จนกว่าจะเปิดแอปใหม่ แล้วแอปจะกลับไปกล้องปกติเอง
            if let bad { dead = true; Trace.mark("กว้าง: ระบบไม่ยอม " + bad) } else { Trace.mark("กว้าง: สั่งเปิดกล้องแล้ว \(session.isRunning)") }
        }
    }
    /// เปิดใหม่อีกครั้ง ใช้ตอนกล้องเงียบ เช่น ARKit ยังไม่ทันคืนกล้องให้
    func again() { queue.async { [self] in guard !dead else { return }; session.stopRunning(); if !built { built = build() }; if built { session.startRunning() } } }
    func stop() { queue.async { [self] in if session.isRunning { session.stopRunning() }; lock.lock(); shot = nil; lock.unlock() } }
    /// ภาพล่าสุด ถ้าใหม่กว่าเวลานี้
    func take(after t: Double) -> Shot? { lock.lock(); defer { lock.unlock() }; guard let s = shot, s.time > t else { return nil }; return s }
    var rate: Double { lock.lock(); defer { lock.unlock() }; return fps }

    private func build() -> Bool {
        guard let d = WideEye.device, let input = try? AVCaptureDeviceInput(device: d) else { return false }
        Trace.mark("กว้าง: พบกล้อง"); session.beginConfiguration(); defer { session.commitConfiguration() }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority } // ใช้รูปแบบภาพที่เลือกเองข้างล่าง
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        out.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(out) else { return false }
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
            Trace.mark("กว้าง: รูปแบบ \(Int(top(f))) ภาพ \(Int(f.videoFieldOfView)) องศา จาก \(fits.count)"); d.activeFormat = f
            let t = CMTime(value: 1, timescale: CMTimeScale(min(60, top(f))))
            d.activeVideoMinFrameDuration = t; d.activeVideoMaxFrameDuration = t
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration()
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
        if first { first = false; Trace.mark("กว้าง: ได้ภาพแรก \(Int(w))x\(Int(h)) fx \(Int(lens.fx))") }
        lock.lock(); shot = s; if before > 0, t > before { fps += (1 / (t - before) - fps) * 0.08 }; before = t; let tell = onShot; lock.unlock()
        tell?(s)
    }
}
