#!/bin/bash
# แปลงสำเนาของแอปให้รันบน Mac (Catalyst) ใช้เฉพาะตอนตรวจ ไม่ใช่ตัวที่ส่งให้ผู้ใช้: probe/patch.sh <โฟลเดอร์แอป>
cd "$1" || exit 1
for f in $(grep -rl "targetEnvironment(simulator)" App); do
  perl -0pi -e 's/!targetEnvironment\(simulator\)/!(targetEnvironment(simulator) || targetEnvironment(macCatalyst))/g; s/#if targetEnvironment\(simulator\)/#if targetEnvironment(simulator) || targetEnvironment(macCatalyst)/g' "$f"
done
perl -pi -e 's/window\?\.screen\.nativeScale \?\? UIScreen\.main\.nativeScale/Dump.scale/; s/UIScreen\.main\.nativeScale/Dump.scale/g' App/Engine.swift App/AppMain.swift App/StereoView.swift
perl -pi -e 's/^(\s*)b\.present\(out\)$/$1Dump.take(b, out.texture, color, "\\(p) LIST \\(list)"); b.present(out)/; s/(e\.setBytes\(&r, length: MemoryLayout<RoomParams>\.stride, index: 2\))/$1; Dump.room = "\\(r)"/' App/StereoView.swift
perl -pi -e 's/init\(\) \{ Trace\.start\(\) \}/init() { Trace.start(); Dump.start() }/' App/AppMain.swift
perl -pi -e 's/TARGETED_DEVICE_FAMILY: "1"/TARGETED_DEVICE_FAMILY: "1,2"\n    SUPPORTS_MACCATALYST: "YES"\n    DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER: "NO"/; s/UIRequiredDeviceCapabilities: \[arm64\]/UIRequiredDeviceCapabilities: []/' project.yml
cp probe/heap.m App/Heap.m
cat > App/Dump.swift <<'S'
import Metal
import UIKit
/// เก็บภาพสองตาที่วาดจริงลงไฟล์ (ใช้เฉพาะตอนตรวจบน Mac)
enum Dump {
    nonisolated(unsafe) static var n = 0, t0 = 0.0
    static let dir = ProcessInfo.processInfo.environment["DUMP"]
    static let every = Int(ProcessInfo.processInfo.environment["EVERY"] ?? "0") ?? 0
    static let scale = CGFloat(Double(ProcessInfo.processInfo.environment["SCALE"] ?? "1.5") ?? 1.5)
    @MainActor static func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(ProcessInfo.processInfo.environment["LIMIT"] ?? "40") ?? 40)) { print("DUMP ครบเวลา"); exit(0) }
        NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { x in
            MainActor.assumeIsolated { guard let s = x.object as? UIWindowScene else { return }; let z = CGSize(width: 874, height: 402 + 28); s.sizeRestrictions?.minimumSize = z; s.sizeRestrictions?.maximumSize = z; print("DUMP หน้าต่าง \(s.coordinateSpace.bounds)") }
        }
    }
    nonisolated(unsafe) static var room = "-"
    static func take(_ b: any MTLCommandBuffer, _ t: any MTLTexture, _ mono: any MTLTexture, _ what: String) {
        if dir != nil, n + 1 == 90 { print("DUMP P \(what)"); print("DUMP R \(room)"); keep(b, mono, "mono-90", true) }
        if dir != nil, let w = Shot.want { Shot.want = nil; keep(b, t, w, false) } // ฉากทดสอบขอภาพตรงจังหวะนี้
        guard dir != nil else { return }; n += 1; let k = n; if k == 1 { t0 = CACurrentMediaTime() }
        if k % 300 == 0 { print("DUMP ภาพที่ \(k) เฉลี่ย \(Int(Double(k) / (CACurrentMediaTime() - t0))) เฟรม/วิ") }
        guard every > 0 ? k > 80 && k % every == 0 && k < 80 + every * 24 : [1, 20, 90, 240, 480, 900].contains(k) else { return }
        keep(b, t, "\(k)", false)
    }
    static func keep(_ b: any MTLCommandBuffer, _ t: any MTLTexture, _ name: String, _ clear: Bool) {
        guard let dir else { return }; let w = t.width, h = t.height
        guard let s = t.device.makeBuffer(length: w * h * 4, options: .storageModeShared), let e = b.makeBlitCommandEncoder() else { return }
        e.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1), to: s, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4); e.endEncoding()
        b.addCompletedHandler { _ in
            // ภาพดิบเก็บสีกับความโปร่งใสแยกเป็นสองไฟล์ ค่าจะได้ไม่เพี้ยนจากการหารความโปร่งใส
            func png(_ info: UInt32, _ end: String) { if let c = CGContext(data: s.contents(), width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info), let i = c.makeImage() { try? UIImage(cgImage: i).pngData()?.write(to: URL(fileURLWithPath: dir + "-" + name + end + ".png")) } }
            png(CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue, ""); print("DUMP บันทึกภาพ \(name) \(w)x\(h)")
            if clear { let p = s.contents().assumingMemoryBound(to: UInt8.self); for i in 0..<(w * h) { let a = p[i * 4 + 3]; p[i * 4] = a; p[i * 4 + 1] = a; p[i * 4 + 2] = a }; png(CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue, "-alpha") }
        }
    }
}
S
grep -c "macCatalyst" App/Engine.swift; grep -n "Dump\." App/*.swift | cut -c1-120
