import WebKit
import RealityKit
import UIKit
import Combine

/// หน้าต่างเว็บ: เว็บจริงทำงานอยู่ใต้ภาพ AR แล้วถ่ายภาพมาแปะบนกระจกที่ปักในห้อง
@MainActor final class WebWindow: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let box = CGRect(x: 8, y: 8, width: 844, height: 488) // พื้นที่เว็บบนหน้าต่าง
    private static let zoom: CGFloat = 1.3 // ขยายให้อ่านง่ายจากระยะไกล
    static var pageSize: CGSize { CGSize(width: box.width / zoom, height: box.height / zoom) }

    let web: WKWebView
    let screen = ModelEntity()
    /// ช่องพิมพ์ที่ถูกแตะ: ข้อความเดิม และเป็นรหัสผ่านไหม (nil = ช่องที่ต้องใช้จอมือถือ)
    struct Field { let text: String, secret: Bool }
    var say: ((String) -> Void)?, changed: (() -> Void)?, wantsTyping: ((Field?) -> Void)?
    // วิดีโอ: ระบบไม่ให้ถ่ายภาพส่วนวิดีโอ จึงดึงเฟรมจากในหน้าเว็บมาวาดทับตำแหน่งเดิม
    let film = ModelEntity()
    private var filmTexture: TextureResource?, filmRect = CGRect.zero, page: CGImage?, grabbing = false, lastGrab = 0.0, hasVideo = false
    private(set) var playing = false, blocked = false, frames = 0
    private var filmScroll: CGFloat = 0, filmFixed = false, filmShown = SIMD3<Float>(-1, -1, -1)
    private var bag: Set<AnyCancellable> = []
    private var busyUntil = 0.0, lastShot = 0.0, shooting = false
    private(set) var shots = 0
    // การเลื่อน: ตั้งตำแหน่งให้เว็บ → ถ่ายภาพตอนเว็บอยู่นิ่ง → วางภาพให้ตรงกับเส้นทางที่มือลากทุกเฟรม
    private struct Shot { let texture: TextureResource, y: CGFloat, width: Int; var t: Double }
    private var now: Shot?, before: Shot?, pool: [Int: [TextureResource]] = [:]
    private var glide = Glide(), path: [(t: Double, y: CGFloat)] = [], area: UIScrollView?, moving = false, movedAt = 0.0, offsetAt = 0.0
    private var ticks = 0, setAt = 0, lag = 0.09, pins = SIMD2<Float>(0, 0), pinsAt = 0.0, painted = SIMD4<Float>(9, 9, 9, 9)
    private(set) var shown: CGFloat = 0, rate = 0.0, cost = 0.0, upload = 0.0
    private var callMs = 0.0
    #if targetEnvironment(simulator)
    var audit: ((CGImage, CGFloat) -> Void)?, trace: ((CGFloat, CGFloat) -> Void)?
    #endif

    override init() {
        let c = WKWebViewConfiguration(); c.allowsInlineMediaPlayback = true; c.allowsPictureInPictureMediaPlayback = false
        // วิดีโอต้องเล่นในหน้าเว็บ ห้ามเด้งไปเต็มจอ ไม่อย่างนั้นจะหลุดจากแว่น
        c.userContentController.addUserScript(WKUserScript(source: WebWindow.inline, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        web = WKWebView(frame: CGRect(origin: .zero, size: WebWindow.pageSize), configuration: c)
        super.init()
        web.navigationDelegate = self; web.uiDelegate = self; web.scrollView.contentInsetAdjustmentBehavior = .never; web.isOpaque = true
        screen.model = ModelComponent(mesh: .generatePlane(width: Float(WebWindow.box.width) * Panel.unit, height: Float(WebWindow.box.height) * Panel.unit, cornerRadius: 0.022), materials: [])
        screen.isEnabled = false; film.isEnabled = false; film.position.z = 0.0012; screen.addChild(film)
        web.publisher(for: \.title).combineLatest(web.publisher(for: \.url), web.publisher(for: \.isLoading), web.publisher(for: \.canGoBack))
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main).sink { [weak self] _ in self?.wake(3); self?.changed?() }.store(in: &bag)
        home()
    }
    var atHome: Bool { (web.url?.scheme ?? "about") == "about" }
    var title: String { atHome ? "เว็บ" : (web.title?.isEmpty == false ? web.title! : web.url?.host ?? "เว็บ") }
    var address: String { atHome ? "ค้นหาหรือพิมพ์ชื่อเว็บ" : (web.url?.host ?? "").replacingOccurrences(of: "www.", with: "") }

    // MARK: ไปที่ไหน
    func home() { web.loadHTMLString(WebWindow.start, baseURL: nil); wake(3) }
    func go(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        var u: URL?
        if t.contains("."), !t.contains(" ") { u = URL(string: t.lowercased().hasPrefix("http") ? t : "https://" + t) }
        if u?.host == nil { var c = URLComponents(string: "https://www.google.com/search"); c?.queryItems = [URLQueryItem(name: "q", value: t)]; u = c?.url }
        if let u { web.load(URLRequest(url: u, timeoutInterval: 20)); wake(6) }
    }
    func back() { if web.canGoBack { web.goBack() } else { home() }; wake(4) }
    func forward() { web.goForward(); wake(4) }
    func reload() { atHome ? home() : { web.reload() }(); wake(5) }
    func close() { web.stopLoading(); web.navigationDelegate = nil; web.uiDelegate = nil; bag.removeAll(); web.removeFromSuperview() }

    // MARK: แตะและเลื่อน (p = จุดบนหน้าต่าง)
    func tap(_ p: CGPoint) {
        let x = (p.x - WebWindow.box.minX) / WebWindow.zoom, y = (p.y - WebWindow.box.minY) / WebWindow.zoom
        glide.stop(); wake(5)
        web.evaluateJavaScript("(\(WebWindow.press))(\(x),\(y))") { [weak self] r, _ in
            guard let d = r as? [String: Any], let t = d["t"] as? String else { return }
            if t == "type" { self?.wantsTyping?(Field(text: d["v"] as? String ?? "", secret: d["s"] as? Bool ?? false)) } else if t == "other" { self?.wantsTyping?(nil) }
            else if t == "ok" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.askFocus() } }
        }
    }
    /// ปุ่มอย่างรูปแว่นขยายมักเปิดช่องพิมพ์ใหม่ขึ้นมาเอง ถ้ามีก็เปิดแป้นลอยให้เลย
    private func askFocus() {
        web.evaluateJavaScript("(\(WebWindow.focused))()") { [weak self] r, _ in
            guard let d = r as? [String: Any], let v = d["v"] as? String else { return }
            self?.wantsTyping?(Field(text: v, secret: d["s"] as? Bool ?? false))
        }
    }
    // MARK: พิมพ์จากแป้นลอย
    func insert(_ s: String, done: @escaping (String?) -> Void) { edit(s, false, done) }
    func delete(done: @escaping (String?) -> Void) { edit("", true, done) }
    func submit() {
        web.evaluateJavaScript("(function(){const e=window.__ark&&window.__ark.isConnected?window.__ark:document.activeElement;if(!e)return;const k={key:'Enter',code:'Enter',keyCode:13,which:13,bubbles:true,cancelable:true};const go=e.dispatchEvent(new KeyboardEvent('keydown',k));e.dispatchEvent(new KeyboardEvent('keypress',k));e.dispatchEvent(new KeyboardEvent('keyup',k));if(go&&e.form&&e.tagName!='TEXTAREA'){e.form.requestSubmit?e.form.requestSubmit():e.form.submit()}e.blur()})()")
        wake(6)
    }
    private func edit(_ s: String, _ remove: Bool, _ done: @escaping (String?) -> Void) {
        wake(1)
        web.callAsyncJavaScript(WebWindow.typing, arguments: ["s": s, "remove": remove], in: nil, in: .page) { r in done((try? r.get()) as? String) }
    }

    // MARK: เฟรมวิดีโอ
    private func grab() {
        grabbing = true; lastGrab = CACurrentMediaTime()
        web.evaluateJavaScript("(\(WebWindow.film))(720)") { [weak self] r, _ in
            guard let self else { return }
            grabbing = false
            guard let d = r as? [String: Any], let x = d["x"] as? Double, let y = d["y"] as? Double, let w = d["w"] as? Double, let h = d["h"] as? Double, w > 20, h > 20 else { hasVideo = false; playing = false; blocked = false; film.isEnabled = false; return }
            hasVideo = true; playing = !(d["p"] as? Bool ?? true); let time = d["t"] as? Double ?? 0
            guard let s = d["d"] as? String else { blocked = true; film.isEnabled = false; return }
            blocked = false; let scale = web.scrollView.zoomScale, scroll = CGFloat(d["s"] as? Double ?? 0) * scale, fixed = d["f"] as? Bool ?? false
            guard playing || time > 0.1, let data = Data(base64Encoded: s) else { film.isEnabled = false; return }
            let full = CGRect(x: x * scale, y: y * scale, width: w * scale, height: h * scale), view = CGRect(origin: .zero, size: web.bounds.size), seen = full.intersection(view), page = page
            guard seen.width > 20, seen.height > 20 else { film.isEnabled = false; return }
            Task.detached(priority: .userInitiated) {
                guard let out = WebWindow.compose(data, full: full, seen: seen, page: page, view: view.size) else { return }
                await MainActor.run { self.filmScroll = scroll; self.filmFixed = fixed; self.show(out, seen) }
            }
        }
    }
    /// ปุ่มควบคุมของเว็บอยู่บนพื้นดำในภาพหน้าเว็บ จึงผสมแบบสว่างทับลงบนเฟรมวิดีโอ
    nonisolated private static func compose(_ data: Data, full: CGRect, seen: CGRect, page: CGImage?, view: CGSize) -> CGImage? {
        guard let v = UIImage(data: data)?.cgImage else { return nil }
        let k = CGFloat(v.width) / full.width, W = Int((seen.width * k).rounded()), H = Int((seen.height * k).rounded())
        guard W > 8, H > 8, let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .low
        c.draw(v, in: CGRect(x: (full.minX - seen.minX) * k, y: CGFloat(H) - (full.maxY - seen.minY) * k, width: full.width * k, height: full.height * k))
        if let page {
            let q = CGFloat(page.width) / view.width
            if let cut = page.cropping(to: CGRect(x: seen.minX * q, y: seen.minY * q, width: seen.width * q, height: seen.height * q)), dark(cut) { c.setBlendMode(.screen); c.draw(cut, in: CGRect(x: 0, y: 0, width: W, height: H)) }
        }
        return c.makeImage()
    }
    nonisolated private static func dark(_ i: CGImage) -> Bool {
        var p = [UInt8](repeating: 0, count: 4 * 64)
        guard let c = CGContext(data: &p, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        c.interpolationQuality = .medium; c.draw(i, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        var sum = 0; for i in 0..<64 { for k in 0..<3 { sum += Int(p[i * 4 + k]) } }
        return sum < 64 * 3 * 70
    }
    private func show(_ i: CGImage, _ r: CGRect) {
        frames += 1
        if let t = filmTexture, t.width == i.width, t.height == i.height { try? t.replace(withImage: i, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)) }
        else if let t = Kit.texture(i) { filmTexture = t; film.model = ModelComponent(mesh: film.model?.mesh ?? .generatePlane(width: 0.1, height: 0.1), materials: []); filmRect = .zero }
        let old = filmRect, x: CGFloat = abs(r.minX - old.minX), y: CGFloat = abs(r.minY - old.minY), w: CGFloat = abs(r.width - old.width), h: CGFloat = abs(r.height - old.height)
        if x + y + w + h > 1 {
            filmRect = r; let z = Float(WebWindow.zoom) * Panel.unit
            film.model?.mesh = .generatePlane(width: Float(r.width) * z, height: Float(r.height) * z)
        }
        filmShown = SIMD3(-1, -1, -1); placeFilm()
    }
    /// วิดีโอเลื่อนไปพร้อมหน้าเว็บ ส่วนที่พ้นขอบถูกตัดออก
    private func placeFilm() {
        guard let t = filmTexture, hasVideo, !blocked, filmRect.height > 1 else { return }
        let r = filmRect, dy = filmFixed ? 0 : shown - filmScroll, z = Float(WebWindow.zoom) * Panel.unit, h = web.bounds.height, top = r.minY - dy
        let a = Float(max(0, -top / r.height)), b = Float(min(1, (h - top) / r.height)), key = SIMD3<Float>(a, b, Float(dy))
        film.isEnabled = b - a > 0.02
        guard key != filmShown else { return }
        filmShown = key
        film.position = V3(Float(r.midX - web.bounds.width / 2) * z, Float(h / 2 - r.midY + dy) * z, 0.0012)
        film.model?.materials = [Kit.shared.film(t, from: a - 0.001, to: b + 0.001)]
    }

    // MARK: เลื่อน
    /// เริ่มจับ p = จุดบนหน้าต่างที่จับ บางเว็บมีกล่องเลื่อนซ้อนอยู่ข้างใน จึงต้องหาว่าจับโดนกล่องไหน
    func grab(at p: CGPoint, slip: CGFloat = 0) {
        let s = scroller(at: CGPoint(x: (p.x - WebWindow.box.minX) / WebWindow.zoom, y: (p.y - WebWindow.box.minY) / WebWindow.zoom)), t = CACurrentMediaTime()
        if s !== area || !moving { area = s; glide.sync(s.contentOffset.y); path = [(t, glide.pos)]; now?.t = t; before = now }
        glide.grab(); glide.slip(-slip / WebWindow.zoom); moving = true; movedAt = t; findPins()
    }
    /// dy เป็นพอยต์บนหน้าต่าง t = เวลาที่ถ่ายภาพมือ
    func drag(_ dy: CGFloat, _ t: Double) { glide.drag(-dy / WebWindow.zoom, t); wake(2) }
    func release(_ t: Double) { glide.letGo(t) }
    /// หยุดหน้าที่กำลังไหล คืน true ถ้ากำลังไหลอยู่จริง (การแตะครั้งนั้นไม่นับเป็นการกดลิงก์)
    func halt() -> Bool { let f = glide.flinging; if f { glide.stop() }; return f }
    private func scroller(at p: CGPoint) -> UIScrollView {
        var best: UIScrollView = web.scrollView; let least = web.bounds.height * 0.4
        func dig(_ v: UIView, _ n: Int) {
            guard n < 40 else { return }
            for s in v.subviews where !s.isHidden && s.alpha > 0.01 {
                if let k = s as? UIScrollView, k.isScrollEnabled, k.bounds.height > least, k.contentSize.height > k.bounds.height + 4, k.convert(k.bounds, to: web).contains(p) { best = k }
                dig(s, n + 1)
            }
        }
        dig(web.scrollView, 0); return best
    }
    private func findPins() {
        pinsAt = CACurrentMediaTime()
        web.evaluateJavaScript("(\(WebWindow.pinned))()") { [weak self] r, _ in
            guard let a = r as? [Double], a.count == 2 else { return }
            self?.pins = SIMD2(Float(min(0.45, max(0, a[0]))), Float(min(0.45, max(0, a[1]))))
        }
    }
    private func along(_ t: Double) -> CGFloat {
        guard let last = path.last else { return glide.pos }
        guard let i = path.lastIndex(where: { $0.t <= t }) else { return path[0].y }
        guard i + 1 < path.count else { return last.y }
        let a = path[i], b = path[i + 1]; return a.y + (b.y - a.y) * CGFloat((t - a.t) / max(1e-4, b.t - a.t))
    }
    /// ขยับเว็บจริงไปตำแหน่งล่าสุด ทำเฉพาะตอนไม่ได้ถ่ายภาพ ภาพกับตำแหน่งที่จดไว้จึงตรงกันเสมอ
    private func push(_ s: UIScrollView) {
        offsetAt = CACurrentMediaTime()
        guard abs(glide.pos - s.contentOffset.y) > 0.4 else { return }
        s.setContentOffset(CGPoint(x: s.contentOffset.x, y: glide.pos), animated: false); setAt = ticks
    }

    // MARK: ถ่ายภาพหน้าเว็บ ถี่เฉพาะตอนมีอะไรขยับ
    func wake(_ s: Double) { busyUntil = max(busyUntil, CACurrentMediaTime() + s) }
    /// calm = กำลังพิมพ์ ถ่ายห่างลงเพื่อให้แป้นพิมพ์ลื่น live = เว็บจริงวางทับอยู่บนจอ
    func tick(_ dt: Float, visible: Bool, slow: Double, calm: Bool, live: Bool) {
        ticks += 1
        let t = CACurrentMediaTime(), s = area ?? web.scrollView, root = s === web.scrollView
        if moving {
            glide.step(CGFloat(dt), 0, max(0, s.contentSize.height - s.bounds.height))
            path.append((t, glide.pos)); path.removeAll { t - $0.t > 0.8 }
            if glide.moving { movedAt = t }
            if live { push(s) } else if !shooting, setAt < ticks - 1 || now == nil { push(s) }
            if root, !live, let c = now {
                let y0 = before?.y ?? c.y, lo = min(y0, c.y) - 6, hi = max(y0, c.y) + 6, want = along(t - lag)
                shown = max(lo, min(hi, want))
            } else { shown = s.contentOffset.y }
            let y1 = now?.y ?? 0, rested = t - movedAt > lag + 0.05, caught = abs(y1 - web.scrollView.contentOffset.y) < 0.6, placed = !root || live || abs(shown - y1) < 0.6
            if rested && caught && placed || t - movedAt > 1.2 { moving = false; before = now; wake(0.4) }
            else if t - pinsAt > 0.25 { findPins() }
        }
        if !moving { shown = now?.y ?? 0 }
        paint(root); placeFilm()
        #if targetEnvironment(simulator)
        if moving, let c = now { trace?(shown, shown - c.y) }
        #endif
        var filmGap = 0.8, gap = 1.2
        if hasVideo { filmGap = slow * 0.3; if playing, !blocked { filmGap = slow / (moving ? 10 : 24) } } else if moving { filmGap = 9 }
        if visible, !grabbing, !atHome, web.superview != nil, t - lastGrab > filmGap { grab() }
        if moving { gap = 0.042 } else if t < busyUntil { gap = calm ? 0.2 : playing ? 0.125 : 0.07 } else if playing { gap = 0.4 }
        gap *= slow
        // เพิ่งเลื่อนเสร็จ: ถ่ายภาพคมเต็มความละเอียดทันที
        let soft = !moving && now?.width == WebWindow.quick
        guard visible, !shooting, soft || t - lastShot > gap, ticks > setAt, web.superview != nil, web.bounds.width > 10 else { return }
        shoot(t)
    }
    private static let quick = 960, fine = 1300
    private func shoot(_ t: Double) {
        shooting = true; let y = web.scrollView.contentOffset.y, at = offsetAt, wide = moving ? WebWindow.quick : WebWindow.fine, last = lastShot; lastShot = t
        let c = WKSnapshotConfiguration(); c.rect = web.bounds; c.snapshotWidth = NSNumber(value: Double(wide) / Double(UIScreen.main.scale)); c.afterScreenUpdates = shots < 3
        web.takeSnapshot(with: c) { [weak self] img, _ in
            guard let self else { return }
            shooting = false
            guard let cg = img?.cgImage else { return }
            let t1 = CACurrentMediaTime(); shots += 1; page = cg
            #if targetEnvironment(simulator)
            audit?(cg, y)
            #endif
            guard let x = store(cg, wide) else { return }
            let old = now; now = Shot(texture: x, y: y, width: wide, t: at); before = moving ? old ?? now : now
            painted = SIMD4(9, 9, 9, 9); screen.isEnabled = true
            let t2 = CACurrentMediaTime(); cost += (callMs + (t2 - t1) * 1000 - cost) * 0.1; upload += ((t2 - t1) * 1000 - upload) * 0.1
            if moving {
                if let o = old, o.t > 0 { lag += (min(0.25, max(0.03, t2 - o.t)) - lag) * 0.12 }
                rate += (1 / max(0.01, t - last) - rate) * 0.1
                push(area ?? web.scrollView) // ถ่ายเสร็จแล้ว ขยับเว็บไปรอภาพถัดไปได้เลย
            }
        }
        callMs = (CACurrentMediaTime() - t) * 1000
    }
    /// ใช้แผ่นภาพหมุนเวียน ไม่เขียนทับแผ่นที่กำลังแสดงอยู่
    private func store(_ cg: CGImage, _ wide: Int) -> TextureResource? {
        var list = pool[wide] ?? []; let crisp = wide == WebWindow.fine // ภาพช่วงเลื่อนไม่ต้องทำชุดย่อขนาด ประหยัดเวลาไปมาก
        if let t = list.first(where: { $0 !== now?.texture && $0 !== before?.texture && $0.width == cg.width && $0.height == cg.height }) { try? t.replace(withImage: cg, options: .init(semantic: .color, mipmapsMode: crisp ? .allocateAndGenerateAll : .none)); return t }
        guard let t = Kit.texture(cg, mips: crisp) else { return nil }
        list.append(t); if list.count > 3 { list.removeFirst() }; pool[wide] = list; return t
    }
    private func paint(_ root: Bool) {
        guard let c = now else { return }
        let h = max(1, web.bounds.height), o = before ?? c, a = moving && root ? Float((shown - c.y) / h) : 0, b = a == 0 ? 0 : Float((shown - o.y) / h)
        let v = SIMD4<Float>(a, b, a == 0 ? 0 : pins.x, a == 0 ? 0 : pins.y)
        guard v != painted else { return }
        painted = v; screen.model?.materials = [Kit.shared.page(c.texture, o.texture, v)]
    }

    // MARK: ตัวแทนของ WebKit
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let s = a.request.url?.scheme?.lowercased() ?? ""
        if ["https", "http", "about", "data", "blob"].contains(s) { decisionHandler(.allow) } else { decisionHandler(.cancel); say?("ลิงก์นี้เปิดแอปอื่น จึงไม่เปิดในแว่น") }
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if a.request.url != nil { w.load(a.request) }; return nil // ลิงก์ที่ขอแท็บใหม่ เปิดในบานเดิม
    }
    func webView(_ w: WKWebView, didCommit n: WKNavigation!) { glide.stop(); moving = false; area = nil; pins = SIMD2(0, 0); film.isEnabled = false; wake(4) }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { wake(4) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failed(e) }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { failed(e) }
    private func failed(_ e: Error) { let c = (e as NSError).code; if c != NSURLErrorCancelled, c != 102 { say?("เปิดหน้านี้ไม่ได้ เช็กเน็ตหรือชื่อเว็บ") } }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { reload() }
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) { say?(String(m.prefix(120))); completionHandler() }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { say?("เว็บถามว่า: " + String(m.prefix(100)) + " (ตอบว่าไม่)"); completionHandler(false) }
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    /// กดสิ่งที่อยู่ตรงจุดนั้น ถ้าเป็นช่องพิมพ์ให้แจ้งกลับมา
    private static let press = """
    function(x,y){const v=window.visualViewport;if(v){x=x/v.scale+v.offsetLeft;y=y/v.scale+v.offsetTop}
    const e=document.elementFromPoint(x,y);if(!e)return{t:'none'};
    const f=e.closest('input,textarea,select,[contenteditable=""],[contenteditable=true]')||(e.closest('label')||{}).control;
    if(f&&/^(select-one|select-multiple|date|time|month|week|datetime-local|file|color)$/i.test(f.type||''))return{t:'other'};
    if(f&&!/^(button|submit|checkbox|radio|image|reset|range)$/i.test(f.type||'')){f.inputMode='none';window.__ark=f;window.__arn={n:f.name,t:f.type};f.focus();const s=f.type=='password';return{t:'type',s:s,v:s?'•'.repeat((f.value||'').length):(f.value!==undefined?f.value:f.innerText)||''}}
    window.__arb=document.activeElement;const h=e.closest('a,button,[role=button],summary,label')||e,o=h.style.outline;h.style.outline='3px solid #8e6cff';setTimeout(()=>h.style.outline=o,260);
    const q={bubbles:true,cancelable:true,composed:true,view:window,clientX:x,clientY:y,button:0};
    e.dispatchEvent(new PointerEvent('pointerdown',{...q,isPrimary:true,pointerType:'touch'}));e.dispatchEvent(new MouseEvent('mousedown',q));
    e.dispatchEvent(new PointerEvent('pointerup',{...q,isPrimary:true,pointerType:'touch'}));e.dispatchEvent(new MouseEvent('mouseup',q));
    if(e.click)e.click();else e.dispatchEvent(new MouseEvent('click',q));return{t:'ok'}}
    """
    /// ช่องพิมพ์ที่เพิ่งได้โฟกัสหลังกดปุ่ม
    private static let focused = """
    function(){const f=document.activeElement;if(!f||window.__arb===undefined||f===window.__arb||!f.matches('input,textarea,[contenteditable=""],[contenteditable=true]')||/^(button|submit|checkbox|radio|image|reset|range|file|color|date|time|month|week|datetime-local)$/i.test(f.type||''))return null;
    f.inputMode='none';window.__ark=f;window.__arn={n:f.name,t:f.type};const s=f.type=='password';return{s:s,v:s?'•'.repeat((f.value||'').length):(f.value!==undefined?f.value:f.innerText)||''}}
    """
    /// แถบที่ตรึงอยู่บนหรือล่างของหน้า เช่นเมนูเว็บ ต้องไม่เลื่อนไปกับเนื้อหา
    private static let pinned = """
    function(){const H=window.visualViewport?visualViewport.height:innerHeight,f=y=>{let e=document.elementFromPoint(innerWidth/2,y);for(;e&&e!==document.documentElement;e=e.parentElement){const p=getComputedStyle(e).position;if(p=='fixed'||p=='sticky'||p=='-webkit-sticky'){const r=e.getBoundingClientRect();if(r.width>innerWidth*.6&&r.height<H*.45)return r}}return null};
    const a=f(3),b=f(H-3);return[a&&a.top<=4?a.bottom/H:0,b&&b.bottom>=H-4?(H-b.top)/H:0]}
    """
    private static let inline = """
    (()=>{const P=HTMLVideoElement.prototype,f=v=>{v.playsInline=true;v.setAttribute('playsinline','');v.setAttribute('webkit-playsinline','')};
    for(const k of['webkitEnterFullscreen','webkitEnterFullScreen','requestFullscreen','webkitRequestFullscreen'])try{P[k]=function(){return Promise.resolve()}}catch(e){}
    const play=P.play;P.play=function(){f(this);return play.apply(this,arguments)};
    const all=()=>document.querySelectorAll('video').forEach(v=>{if(!v.hasAttribute('playsinline'))f(v)});new MutationObserver(all).observe(document,{childList:true,subtree:true});all()})()
    """
    /// ใส่หรือลบตัวอักษรในช่องที่แตะไว้ แล้วคืนข้อความล่าสุด (ลบทีละตัว สระกับวรรณยุกต์แยกกัน)
    private static let typing = """
    const ok=x=>x&&x.matches&&x.matches('input,textarea,[contenteditable=""],[contenteditable=true]');let e=window.__ark;
    if(!e||!e.isConnected){const a=document.activeElement,n=window.__arn;e=ok(a)?a:n?[...document.querySelectorAll('input,textarea')].find(x=>x.name===n.n&&x.type===n.t&&x.getBoundingClientRect().width>0):null;if(e)window.__ark=e}
    if(!e)return null;
    if(e.value===undefined){e.focus();document.execCommand(remove?'delete':'insertText',false,remove?null:s);return e.innerText}
    const v=remove?[...e.value].slice(0,-1).join(''):e.value+s,p=e.tagName=='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(p,'value').set.call(e,v);
    e.dispatchEvent(new InputEvent('input',{bubbles:true,composed:true,data:remove?null:s,inputType:remove?'deleteContentBackward':'insertText'}));
    e.dispatchEvent(new KeyboardEvent('keyup',{bubbles:true,key:remove?'Backspace':s}));return e.value
    """
    /// หาวิดีโอที่ใหญ่สุดบนจอ แล้วส่งเฟรมปัจจุบันกลับมา (เว็บที่ป้องกันไว้จะไม่มีภาพส่งมา)
    private static let film = """
    function(W){let b=null,a=4000;for(const v of document.querySelectorAll('video')){if(v.readyState<2||!v.videoWidth)continue;const r=v.getBoundingClientRect(),A=Math.max(0,Math.min(r.right,innerWidth)-Math.max(r.left,0))*Math.max(0,Math.min(r.bottom,innerHeight)-Math.max(r.top,0));if(A>a){a=A;b=v}}
    if(!b)return null;const r=b.getBoundingClientRect(),vw=b.videoWidth,vh=b.videoHeight,fit=getComputedStyle(b).objectFit,s=fit=='cover'||fit=='fill'?0:Math.min(r.width/vw,r.height/vh),w=s?vw*s:r.width,h=s?vh*s:r.height;
    const o={x:r.left+(r.width-w)/2,y:r.top+(r.height-h)/2,w:w,h:h,p:b.paused,t:b.currentTime,s:window.scrollY,f:false};for(let e=b;e&&e!==document.documentElement;e=e.parentElement){if(/fixed|sticky/.test(getComputedStyle(e).position)){o.f=true;break}}
    try{const c=window.__arc||(window.__arc=document.createElement('canvas')),k=Math.min(1,W/vw);c.width=Math.round(vw*k);c.height=Math.round(vh*k);c.getContext('2d',{alpha:false}).drawImage(b,0,0,c.width,c.height);o.d=c.toDataURL('image/jpeg',.7).split(',')[1]}catch(e){}
    return o}
    """
    private static let start: String = {
        let links = [("Google", "https://www.google.com", "#4c8df6", "G"), ("วิกิพีเดีย", "https://th.m.wikipedia.org", "#6c7290", "W"), ("YouTube", "https://m.youtube.com", "#e5484d", "▶"), ("Thai PBS", "https://www.thaipbs.or.th", "#f08a3c", "T"), ("NASA", "https://www.nasa.gov", "#3b5bdb", "N"), ("กรมอุตุฯ", "https://www.tmd.go.th", "#2aa198", "☁")]
        return """
        <!doctype html><html lang="th"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>เว็บ</title><style>
        *{box-sizing:border-box}body{margin:0;height:100vh;padding:26px 30px;font:17px -apple-system,sans-serif;color:#fff;background:#101217;display:flex;flex-direction:column;gap:20px}
        label{display:block;background:rgba(255,255,255,.16);border:1px solid rgba(255,255,255,.35);border-radius:30px;padding:15px 24px;font-size:18px;color:rgba(255,255,255,.8)}input{display:none}
        div{flex:1;display:grid;grid-template-columns:repeat(3,1fr);gap:14px}a{display:flex;align-items:center;gap:14px;padding:0 18px;border-radius:24px;background:rgba(255,255,255,.12);border:1px solid rgba(255,255,255,.22);color:#fff;text-decoration:none;font-weight:600;font-size:19px}
        i{flex:none;width:46px;height:46px;border-radius:15px;display:grid;place-items:center;font-style:normal;font-weight:700;font-size:21px}</style>
        <label>ค้นหาหรือพิมพ์ชื่อเว็บ<input type="text"></label><div>\(links.map { "<a href=\"\($0.1)\"><i style=\"background:\($0.2)\">\($0.3)</i>\($0.0)</a>" }.joined())</div></html>
        """
    }()
}
