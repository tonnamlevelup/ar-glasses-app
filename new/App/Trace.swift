import Darwin
import Foundation

/// จดขั้นที่กำลังทำลงไฟล์ในเครื่อง ถ้าแอปล้ม เปิดใหม่จะบอกได้ว่าล้มตรงไหน ผู้ใช้กดคัดลอกแล้วส่งให้คนแก้ได้เลย ไม่ส่งออกไปไหนเอง
enum Trace {
    nonisolated(unsafe) private static var fd: Int32 = -1
    nonisolated(unsafe) private static let stack = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 48)
    /// รายงานของครั้งก่อน มีเฉพาะเมื่อแอปล้มกลางคัน
    nonisolated(unsafe) private(set) static var past: String?
    private static let done = "จบปกติ", file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("trace.txt")
    /// ครั้งก่อนล้มตอนใช้กล้องอัลตร้าไวด์ไหม
    static var wideFell: Bool { past?.contains("กว้าง:") == true && past?.contains("กว้าง: ใช้ได้") != true }

    static func start() {
        guard fd < 0 else { return }
        if let s = try? String(contentsOf: file, encoding: .utf8), s.contains("SIG") || s.contains("EXC") || (!s.isEmpty && !s.hasSuffix(done + "\n")) { past = String(s.prefix(6000)) }
        fd = open(file.path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o644); _ = stack
        let i = Bundle.main.infoDictionary, o = ProcessInfo.processInfo.operatingSystemVersion
        var u = utsname(); uname(&u); let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        mark("แว่น AR \(i?["CFBundleShortVersionString"] ?? "?") (\(i?["CFBundleVersion"] ?? "?")) \(model) iOS \(o.majorVersion).\(o.minorVersion).\(o.patchVersion)")
        NSSetUncaughtExceptionHandler { e in Trace.mark("EXC " + e.name.rawValue + ": " + (e.reason ?? "-")); Trace.mark(e.callStackSymbols.prefix(20).joined(separator: "\n")) }
        for s in [SIGABRT, SIGILL, SIGTRAP, SIGSEGV, SIGBUS, SIGFPE] { signal(s) { n in Trace.fell(n) } }
    }
    /// เรียกได้จากทุกเธรด เขียนลงไฟล์ทันที
    static func mark(_ s: String) {
        guard fd >= 0 else { return }
        let line = String(format: "%.2f ", ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1000)) + s + "\n"
        _ = line.withCString { write(fd, $0, strlen($0)) }
    }
    /// แอปถูกพักตามปกติ ถ้าโดนปิดหลังจากนี้ไม่นับว่าล้ม
    static func rest() { mark(done) }
    private static func fell(_ n: Int32) {
        var c: [UInt8] = [83, 73, 71, 32, UInt8(48 + n / 10), UInt8(48 + n % 10), 10]
        write(fd, &c, 7); backtrace_symbols_fd(stack, backtrace(stack, 48), fd); signal(n, SIG_DFL); raise(n)
    }
}
