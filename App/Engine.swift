import SwiftUI
import RealityKit
import ARKit
import AVFoundation
import AudioToolbox
import CoreMotion
import Combine

/// หัวใจของแอป: วางหน้าต่างในห้องจริง รับคำสั่งจากมือ สายตา และการแตะจอ
@MainActor final class Engine: NSObject, ObservableObject {
    @Published var message = "ขยับมือถือช้าๆ ให้กล้องเห็นพื้นห้อง"
    @Published var hudHidden = false { didSet { if !hudHidden { hudAt = CACurrentMediaTime() } } }
    private var hudAt = 0.0
    @Published var wantPicker = false
    @Published var wantEditor = false
    @Published var wantAddress = false
    @Published var wantTyping = false
    private(set) var web: WebWindow?
    @Published var ready = false
    @Published private(set) var vr = false

    let view = ARView(frame: .zero)
    /// ของทุกอย่างที่ไม่ได้ปักกับหมุดของ ARKit อยู่ใต้ stand ปกติวางบน ground ใน view ตอนใช้กล้องอัลตร้าไวด์จะยกไปวาดที่ easel ทั้งชุด
    private let stand = Entity(), ground = AnchorEntity(world: .zero)
    private var easel: Easel?, easelBad = false
    let glove = GloveView(frame: .zero)
    let stereo = StereoView(frame: .zero)
    private(set) lazy var stage = Stage(ar: view, stereo: stereo)
    private let kit = Kit.shared, prefs = Prefs.shared
    /// ตัวจับมือ AI (หลัก) กับตัวของ Apple (สำรอง ใช้ตอนตัวหลักยังไม่พร้อมหรือค้าง)
    private let brain = HandBrain(), finder = HandFinder(), hands = [HandLogic(), HandLogic()], palm = PalmMenu(), launcher = Launcher()
    /// มือที่กำลังเป็นตัวชี้ (0 ซ้าย, 1 ขวา)
    private var active = 1
    private var logic: HandLogic { hands[active] }
    private var panels: [Panel] = []
    private var sub: Cancellable?
    private var cursor = ModelEntity()
    private var world: WorldScene?
    private var outside = false
    private let buzz = UIImpactFeedbackGenerator(style: .light)

    // กล้องของเฟรมนี้
    private var eye = V3(0, 1.5, 0), fwd = V3(0, 0, -1), fx: CGFloat = 800, axes = Gaze(V3(0, 0, -1), last: 0), heading: Float = 0
    private var floorY: Float = 0, haveFloor = false
    // เป้าและการลาก
    private var aim: Panel.Hit?, held: Panel.Hit?, carrying: Panel?, carryHeld = false
    private var carryDist: Float = 1, carryDir = SIMD2<Float>(0, 0), handStart = CGPoint.zero, handDepth: Float = 0.4, dirStart = SIMD2<Float>(0, 0), distStart: Float = 1
    private var lastDrag = CGPoint.zero
    private var handRate = 0.0, handMs = 0.0, handAt = 0.0
    private var messageUntil = 0.0, lastSecond = -1, frameTime: TimeInterval = 0

    // สถานะของแอปย่อย
    private var scriptText: ModelEntity?, scriptTex: TextureResource?, scriptH: CGFloat = 1, scriptPos: CGFloat = -40, playing = false
    private var timerRun = false, timerStart = 0.0, timerAcc = 0.0
    private var weather: Weather?
    private var worldIndex = -1
    // ฝึกใช้มือ จำหน้าต่าง และการกู้ตัวเอง
    private var coach: Coach?, coachBeat = 0, coachAt = 0.0
    private var previous: [SavedWindow] = []
    private var lostAt = 0.0, retries = 0, regather = false, awayT: Float = 0
    private var light: CGFloat = 1000, darkFor = 0.0, watchAt = 0.0, void = 0, voidAt = 0.0, tipAt: [String: Double] = [:], closeFor = 0.0, edgeFor = 0.0
    private var sharp = 0, sharpAt = 0.0

    override init() {
        super.init()
        setup()
    }

    // MARK: เริ่มระบบ
    private func setup() {
        view.environment.lighting.intensityExponent = 0.6; view.contentScaleFactor = min(2.5, UIScreen.main.nativeScale) // ภาพสูงกว่าจอ จึงลดความละเอียดลงนิดหนึ่งให้ลื่น
        stereo.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(vrTap)))
        #if !targetEnvironment(simulator)
        view.automaticallyConfigureSession = false
        view.renderOptions = [.disableMotionBlur, .disableCameraGrain, .disableDepthOfField, .disableHDR, .disableGroundingShadows, .disableFaceMesh, .disableAREnvironmentLighting]
        view.session.delegate = self
        #endif
        glove.frame = view.bounds; glove.autoresizingMask = [.flexibleWidth, .flexibleHeight]; view.addSubview(glove)
        ground.addChild(stand); view.scene.addAnchor(ground)
        if let (cg, _) = Board.render(size: CGSize(width: 64, height: 64), scale: 3, radius: 32, baked: false, rim: false, { b in
            b.fill(CGRect(x: 7, y: 7, width: 50, height: 50), 25, UIColor(white: 0, alpha: 0.4)) // ขอบเข้มให้เห็นบนหน้าเว็บสีขาว
            b.fill(CGRect(x: 14, y: 14, width: 36, height: 36), 18, UIColor(white: 1, alpha: 0.96))
        }), let t = Kit.texture(cg) { cursor = ModelEntity(mesh: .generatePlane(width: 0.03, height: 0.03), materials: [Kit.picture(t)]) }
        stand.addChild(cursor); cursor.isEnabled = false
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        view.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(resize(_:))))
        finder.onHand = { [weak self] raw, ms in self?.handResult(raw, ms, nil) }
        brain.onHands = { [weak self] raw, ms, r in self?.handResult(raw, ms, r) }
        for (i, h) in hands.enumerated() {
            h.onDown = { [weak self] in self?.down(i) }
            h.onDrag = { [weak self] in guard let self, i == self.active, self.zoomer == nil || self.carrying != nil else { return }; self.pinchDrag() }
            h.onUp = { [weak self] m in self?.up(i, m) }
            h.onMenu = { [weak self] in guard let self, self.fit == nil else { return }; self.click(true); self.openMenu() }
        }
        launcher.onClosed = { [weak self] in guard let self else { return }; self.close(self.launcher.panel) }
        listen()
        Task { weather = await Weather.load(); redraw(.weather) }
        HandLogic.personal = CGFloat(prefs.personal)
        #if !targetEnvironment(simulator)
        previous = SavedWindow.load()
        #endif
        UIDevice.current.isBatteryMonitoringEnabled = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers]) // วิดีโอมีเสียงแม้เปิดโหมดเงียบ
        let c = NotificationCenter.default
        c.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in Trace.mark("ระบบเตือนว่าหน่วยความจำใกล้เต็ม"); Task { @MainActor in self?.slim() } }
        c.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.prefs.brainTries = 0 } } // ผู้ใช้ออกจากแอปเอง ไม่ใช่แอปดับ
        c.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in Trace.rest(); Task { @MainActor in self?.pause() } }
        c.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in Trace.mark("เปิดอยู่"); Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = true; self?.wideSince = CACurrentMediaTime() } }
        // รุ่นก่อน 2.3.4 ล้มตอนเข้าโหมดนี้แล้วปิดไว้ให้เอง รุ่นนี้วาดคนละวิธี จึงเปิดกลับให้หนึ่งครั้ง ถ้ารุ่นนี้ล้มเองค่อยปิด จะได้ไม่ล้มซ้ำ
        if prefs.wideTry < 4 { prefs.wideTry = 4; prefs.look.wide = true } else if Trace.wideFell { prefs.look.wide = false }
        if Trace.pairFell { prefs.pair = false }
        run(reset: false); wakeBrain()
    }
    /// เดินเฟรมตามจังหวะของ ARView (ตอนใช้กล้องอัลตร้าไวด์ easel เดินให้แทน)
    private func listen() { sub = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] e in self?.update(Float(e.deltaTime)) } }
    func run(reset: Bool) {
        guard !wideOn else { return } // กล้องอัลตร้าไวด์ใช้อยู่ ARKit ต้องพัก
        #if !targetEnvironment(simulator)
        guard ARWorldTrackingConfiguration.isSupported else { say("เครื่องนี้ใช้ ARKit ไม่ได้", 99); return }
        let c = ARWorldTrackingConfiguration()
        c.planeDetection = planes ? [.horizontal] : []; c.environmentTexturing = .none
        if prefs.occlusion, ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) { c.frameSemantics.insert(.personSegmentationWithDepth) }
        view.session.run(c, options: reset ? [.resetTracking, .removeExistingAnchors] : [])
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
    }
    func say(_ s: String, _ seconds: Double = 5) { if fit != nil { return }; message = s; messageUntil = CACurrentMediaTime() + seconds }
    private func click(_ strong: Bool = false) { AudioServicesPlaySystemSound(strong ? 1105 : 1104); buzz.impactOccurred(intensity: strong ? 1 : 0.6) }

    // MARK: ทุกเฟรม
    private func update(_ dt: Float) {
        let b = view.bounds; guard b.width > 10 else { return }
        let mid = CGPoint(x: b.midX, y: b.midY)
        if wideOn { poseWide() } else if let r = view.ray(through: mid), let s = view.ray(through: CGPoint(x: mid.x + 100, y: mid.y)), r.origin.ok, r.direction.ok, simd_length(r.direction) > 0.001 { // ค่าเพี้ยนจากกล้องเฟรมเดียวต้องไม่ทำให้หน้าต่างหาย
            eye = r.origin; fwd = simd_normalize(r.direction); axes = Gaze(fwd, last: heading); heading = axes.heading
            let c = max(-1, min(1, simd_dot(fwd, simd_normalize(s.direction)))); if c < 0.99999 { fx = 100 / CGFloat(tan(acos(c))) }
        }
        feedCamera()
        if !haveFloor { floorY = eye.y - 1.35 }
        if let c = carrying { carry(c, dt) }
        look()
        holdDelete()
        for p in panels { p.hover = nil; p.hover2 = nil; p.pressed = false; p.pressed2 = false; p.heat = 1; p.heat2 = 1 }
        if let a = held ?? aim, let s = a.spot, carrying == nil { a.panel.hover = s.id; a.panel.pressed = held != nil }
        lightFingers(dt); recess()
        launcher.step(dt); followMenu(dt)
        let home = launcher.isOpen; for p in panels { p.away = home && !p.bare && p.kind != .keys && p !== carrying; p.animate(dt) }
        scrollScript(dt)
        if let w = web, let p = panel(.web), !wantTyping {
            let d = p.root.position(relativeTo: nil) - eye, front = simd_dot(p.root.orientation(relativeTo: nil).act(V3(0, 0, 1)), d) < 0
            w.tick(dt, visible: front && !p.away && simd_dot(simd_normalize(d), fwd) > 0.55, slow: Double(heat + 1), calm: keys != nil, live: live)
        }
        placeLive()
        stepWorld(dt); stepShade()
        let b2 = stage.bounds.height, seen = vr || b2 < 10 ? CGRect.zero : CGRect(x: 0, y: (b.height - b2) / 2, width: b.width, height: b2)
        hands.forEach { $0.visible = seen }
        if vr { stepVR(dt) }
        if dt > 0.001 { fps += (1 / dt - fps) * 0.04 }
        let sec = Int(Date().timeIntervalSince1970)
        if sec != lastSecond { lastSecond = sec; if sec % 60 == 0 { redraw(.clock); if launcher.isOpen { launcher.panel.redraw() } }; if timerRun { redraw(.timer) }; if sec % 2 == 0 { redraw(.settings); redraw(.vr) }; if sec % 20 == 0 { remember() }; if sec % 1800 == 0 { Task { if let w = await Weather.load() { weather = w; redraw(.weather) } } }; govern() }
        else if timerRun, let p = panel(.timer) { timerTick(p) }
        if !hudHidden, !panels.isEmpty, !isDemo, CACurrentMediaTime() - hudAt > 6 { hudHidden = true } // ไม่บังหน้าต่างค้างไว้
        if messageUntil > 0, CACurrentMediaTime() > messageUntil { messageUntil = 0; message = "" }
    }
    /// ผ่อนงานเมื่อเครื่องร้อน จะได้ไม่กระตุกหรือดับกลางคัน
    private var fps: Float = 60, heat = 0, planes = true, readyAt = 0.0, lastFind = 0.0
    private func govern() {
        let t = ProcessInfo.processInfo.thermalState, h = t == .critical ? 2 : t == .serious ? 1 : 0
        if h != heat { heat = h; brain.set(ease: [1, 1.8, 3][h]); if vr { tuneVR() }; if wideOn { easel?.resize(view.bounds.size, scale: wideScale) }; if h == 2 { say("เครื่องร้อนมาก พักสักครู่เพื่อไม่ให้ดับ", 8) } }
        // เจอพื้นแล้วไม่ต้องหาระนาบต่อ
        let now = CACurrentMediaTime()
        if planes, haveFloor, readyAt > 0, now - readyAt > 25, lostAt == 0 { planes = false; run(reset: false) }
        // กลับมาแล้วหาห้องเดิมไม่เจอนานเกินไป: เริ่มห้องใหม่ให้เอง แล้วเรียงหน้าต่างไว้ตรงหน้า
        if lostAt > 0, now - lostAt > 9 { say("หาห้องเดิมไม่เจอ เริ่มห้องใหม่ให้แล้ว", 5); restartRoom() }
        sharpen(); pairUp(now)
    }
    /// วาดหน้าต่างแยกให้ตาแต่ละข้าง เริ่มหลังกล้องเดินนิ่งแล้ว ถ้าเครื่องร้อนหรือวาดไม่ทันจะกลับไปวาดภาพเดียวเอง
    private var pairAt = 0.0, pairSlow = 0, pairFine = false
    private func pairUp(_ now: Double) {
        guard wideOn, let e = easel else { pairAt = 0; pairSlow = 0; return }
        let want = wideFine && prefs.pair && prefs.look.deep && heat == 0 && pairSlow < 4
        if want != e.pair { if want, pairAt == 0 { Trace.mark("สองตา: เริ่ม") }; e.pair = want; pairAt = want ? now : 0; return }
        guard e.pair else { return }
        if !pairFine, now - pairAt > 5 { pairFine = true; Trace.mark("สองตา: ใช้ได้") }
        if !isDemo, now - pairAt > 3 { pairSlow = fps < 44 ? pairSlow + 1 : 0; if pairSlow == 4 { Trace.mark("สองตา: วาดไม่ทัน \(Int(fps))/วิ") } }
    }
    private func feedCamera() {
        if wideOn { feedWide(); return }
        #if !targetEnvironment(simulator)
        guard let f = view.session.currentFrame, f.timestamp != frameTime else { return }
        frameTime = f.timestamp
        let now = CACurrentMediaTime()
        let find = wantHands(now)
        let o = view.window?.windowScene?.interfaceOrientation ?? .landscapeRight
        if vr { if (o == .landscapeLeft) != flipped { feel(true) }; stereo.renderer.spin.frame(f.timestamp, simd_quatf(f.camera.viewMatrix(for: o).inverse)) }
        if find {
            let size = view.bounds.size, p = pose(f.camera, o), d = f.displayTransform(for: o, viewportSize: size)
            if smart {
                let k = f.camera.intrinsics, lens = Lens(fx: k.columns.0.x, fy: k.columns.1.y, cx: k.columns.2.x, cy: k.columns.2.y)
                if brain.feed(HandBrain.Frame(pixel: f.capturedImage, depth: f.estimatedDepthData, time: f.timestamp, lens: lens, flipped: o == .landscapeLeft, display: d, view: size, pose: p)) { lastFind = now }
            } else if finder.feed(f.capturedImage, depth: f.estimatedDepthData, time: f.timestamp, orientation: o, display: d, view: size) { lastFind = now; sentPose = p; sentZoom = 1 }
        }
        if !ready, case .normal = f.camera.trackingState { ready = true; readyAt = now; begin() }
        watch(f)
        #endif
    }
    /// ถึงเวลาหามืออีกครั้งหรือยัง: ยังไม่เห็นมือ 20 ครั้ง/วิ เห็นมือ 30 กำลังจีบ จิ้ม หรือขยับ 60 ถ้าเครื่องไม่ร้อนและทำทัน
    private func wantHands(_ now: Double) -> Bool {
        let idle = now - max(lastHand, lastSeen) > 2, quick = !idle && heat == 0 && handMs < 13 && (smart || active60)
        let calm: [Double] = idle ? [21, 16, 11] : [32, 26, 16], rate: Double = quick ? 62 : calm[heat]
        return prefs.hands && now - lastFind > 1 / rate
    }
    /// ใช้ตัวจับมือ AI อยู่ไหม (พร้อมแล้วและไม่ค้าง)
    private var smart: Bool { prefs.brain && brain.usable }
    /// เปิดตัวจับมือ AI ถ้าเปิดแล้วแอปดับติดกันสองครั้ง จะไม่ลองอีกและใช้ของ Apple แทน
    private func wakeBrain() {
        if isDemo { prefs.brainTries = 0 }
        guard prefs.brain, brain.phase == .off || brain.phase == .failed else { return }
        guard prefs.brainTries < 2 else { prefs.brainTries = 0; prefs.brain = false; say("ตัวจับมือ AI ใช้กับเครื่องนี้ไม่ได้ จึงใช้ของ Apple แทน", 8); return }
        prefs.brainTries += 1; brain.set(scale: Float(prefs.handScale))
        brain.load { [weak self] ok in if ok { self?.brainAt = CACurrentMediaTime() } else { self?.prefs.brainTries = 0 }; self?.redraw(.settings) }
    }
    private func swapHands() {
        if !prefs.hands { prefs.hands = true; prefs.brain = true; prefs.brainTries = 0; wakeBrain() } else if prefs.brain { prefs.brain = false } else { prefs.hands = false }
        hands.forEach { $0.reset() }; own = OwnHands(); brain.forget(); palm.reset(); dropFingers(); drawHands(); if !prefs.hands { panels.filter { $0.close }.forEach { send($0) } }; panels.forEach { dress($0) }
    }
    private var handSystem: String { !prefs.hands ? "ปิด" : !prefs.brain ? "ของ Apple" : brain.phase == .ready ? "AI ใหม่" : brain.phase == .loading ? "กำลังเตรียม" : "ของ Apple" }
    /// มือกำลังทำอะไรที่ต้องไว
    private var active60: Bool { keys != nil || palm.host != nil || zoomer != nil || panels.contains { $0.close } || hands.contains { h in h.pinching || h.state.map { $0.near > 0.3 || $0.pointing || $0.speed > 110 } ?? false } }
    private func begin() {
        if prefs.coached { say("พร้อมแล้ว หงายฝ่ามือเข้าหาตัวเพื่อเรียกปุ่ม จีบเพื่อกด จีบค้างแล้วลากเพื่อเลื่อน", 9); openMenu() } else { startCoach() }
    }
    private var sentPose: Pose?, sentZoom: CGFloat = 1
    /// ท่ากล้องของเฟรมที่ส่งไปหามือ
    private func pose(_ c: ARCamera, _ o: UIInterfaceOrientation) -> Pose {
        let s = view.bounds.size, m = c.viewMatrix(for: o).inverse, p = c.projectionMatrix(for: o, viewportSize: s, zNear: 0.02, zFar: 100)
        func axis(_ v: SIMD4<Float>) -> V3 { V3(v.x, v.y, v.z) }
        let mid = CGPoint(x: s.width / 2 * CGFloat(1 - p.columns.2.x), y: s.height / 2 * CGFloat(1 + p.columns.2.y))
        return Pose(eye: m.position, right: axis(m.columns.0), up: axis(m.columns.1), fwd: -axis(m.columns.2), fx: CGFloat(p.columns.0.x) * s.width / 2, mid: mid)
    }
    private var own = OwnHands(), lastSeen = 0.0, strangers = 0, brainAt = 0.0, learned = 0.0
    /// report = มีเมื่อมาจากตัวจับมือ AI ซึ่งคัดมือคนอื่นออกให้แล้ว
    private func handResult(_ found: [HandRaw], _ ms: Double, _ report: HandBrain.Report?) {
        let now = CACurrentMediaTime(); if handAt > 0 { handRate += (1 / max(0.005, now - handAt) - handRate) * 0.08 }; handAt = now; handMs += (ms - handMs) * 0.08
        if !found.isEmpty { lastSeen = now }
        if report != nil, prefs.brainTries > 0, brainAt > 0, now - brainAt > 6 { prefs.brainTries = 0 } // ใช้ได้จริงแล้ว
        var raws = found
        if let report { strangers = report.strangers; learned = Double(brain.scale) } else { raws = own.pick(found, fx: sentPose?.fx ?? fx).map { r in var r = r; r.pose = sentPose; r.zoom = sentZoom; return r }; strangers = own.ignored }
        var pair = HandPair.assign(raws, to: hands.map { $0.state }); for i in 0..<2 { if var r = pair[i] { seat(&r, i); pair[i] = r } else if hands[i].state == nil { seats[i] = Seat() } }
        for i in 0..<2 { hands[i].feed(pair[i], now: now, view: view.bounds.size, sens: CGFloat(prefs.sens)) }
        let states = hands.map { $0.state }
        if states.contains(where: { $0 != nil }) { lastHand = now }
        if fit == nil, let b = palm.step(states, now: now, canHold: !launcher.isOpen && held == nil && carrying == nil && keys == nil) { palmPress(b) }
        chooseHand()
        for i in 0..<2 { touchFinger(i, fresh: pair[i] != nil, now) }
        stepZoom(); drawHands(false); stepCoach(now); handHints(now, report)
    }
    /// มือจริงในแว่น own: 0 = ติดไปกับภาพห้อง 1 = ลึกตามจริง ค่อยๆ เปลี่ยนเมื่อนิ้วเข้าใกล้หน้าต่าง
    private struct Seat { var own: Float = 0, tip = Smooth(), palm = Smooth(), sheet = Sheet(tip: .zero, 1, palm: .zero, 1), at = 0.0 }
    private var seats = [Seat(), Seat()]
    /// ภาพห้องมาจากกล้องตัวเดียวจึงแบน แต่มือรู้ระยะ: วางภาพมือไว้ที่ความลึกจริง ตาสองข้างจะเห็นนิ้วลอยเข้าหาแผ่น แล้วแตะตรงกันพอดี
    /// เลนส์กล้องเยื้องจากตาห้าเซนติเมตร มือที่อยู่ใกล้จึงต้องเลื่อนกลับมาตรงที่ตาควรเห็นด้วย
    private func seat(_ r: inout HandRaw, _ i: Int) {
        guard wideOn, let p = r.pose, let z = r.reach() else { seats[i] = Seat(); return }; r.gauge = z // อ่านระยะจากรูปมือก่อนเลื่อนจุด
        if r.time - seats[i].at > 0.4 { seats[i] = Seat() }
        let dt = CGFloat(min(0.1, max(0.004, r.time - seats[i].at))), t = tips[i].touch; seats[i].at = r.time
        seats[i].tip.step(CGFloat(1 / max(0.12, z.tip)), dt, 2.2, 1.5); seats[i].palm.step(CGFloat(1 / max(0.12, z.palm)), dt, 2.2, 1.5)
        let near = prefs.look.solid && prefs.look.deep && palm.host == nil && world == nil && t.gap.on && tips[i].panel != nil ? max(0, min(1, (0.27 - t.gap.x) / 0.09)) : 0
        seats[i].own += (near - seats[i].own) * Float(min(1, dt * 8)); let w = seats[i].own; guard w > 0.02 else { seats[i].own = 0; return }
        // นิ้วที่แตะแล้วไม่ทะลุแผ่น ถึงในความจริงจะเลยไป: ให้อยู่บนแผ่นพอดี เหมือนโดนกระจกกั้น
        var a = Float(seats[i].tip.v), b = Float(seats[i].palm.v); if let h = tips[i].hit { let wall = 1 / max(0.15, simd_dot(h.world - p.eye, p.fwd)); a = t.down ? wall : max(a, wall); b = max(b, wall) }
        a = p.back + (a - p.back) * w; b = p.back + (b - p.back) * w
        func cam(_ q: CGPoint) -> SIMD2<Float> { SIMD2(Float((q.x - p.mid.x) / p.fx), Float((q.y - p.mid.y) / p.fx)) + p.off * p.back }
        let m = (cam(r.points[0]) + cam(r.points[9])) / 2, sheet = Sheet(tip: cam(r.points[8]), a, palm: m, b)
        func move(_ q: CGPoint) -> CGPoint { let u = sheet.seen(cam(q), p.off); return CGPoint(x: p.mid.x + CGFloat(u.x) * p.fx, y: p.mid.y + CGFloat(u.y) * p.fx) }
        r.points = r.points.map(move); r.elbow = r.elbow.map(move); seats[i].sheet = sheet.eyed(p.off)
    }
    /// มือไหนเป็นตัวชี้: อยู่กับมือเดิม เว้นแต่อีกมือกำลังจีบหรือชี้ชัดกว่า
    private func chooseHand() {
        guard held == nil, !(carrying != nil && carryHeld), !logic.pinching, let b = hands[1 - active].state, !b.palm, palm.host != 1 - active else { return }
        if tips[1 - active].touch.near > tips[active].touch.near + 0.15 { active = 1 - active; return } // นิ้วที่อยู่ใกล้หน้าต่างกว่าเป็นตัวหลัก
        guard let a = logic.state, !a.palm, palm.host != active else { active = 1 - active; return }
        if b.near > 0.4 && a.near < 0.2 || b.pointing && !a.pointing && a.near < 0.2 { active = 1 - active }
    }
    /// ปุ่มบนฝ่ามือ
    private func palmPress(_ id: String) {
        click(true)
        if coach?.step == .palm { coach?.pressedPalm(CACurrentMediaTime()); redraw(.coach); return }
        switch id {
        case "apps": toggleMenu()
        case "windows": gather()
        default: panel(.settings) == nil ? open(.settings) : close(panel(.settings)!)
        }
    }
    private var drewAt = 0.0
    /// วาดเส้นมือไม่เกินราว 35 ครั้ง/วิ แม้จะหามือ 60 ครั้ง/วิ เครื่องจะได้ไม่ร้อน
    private func drawHands(_ now: Bool = true) {
        guard fit == nil else { return } // แผ่นใสกำลังแสดงคำแนะนำอยู่
        let t = CACurrentMediaTime(), deep = wideOn && seats.contains { $0.own > 0 }; guard now || t - drewAt > (deep ? 0.012 : 0.026) else { return }; drewAt = t // มือที่ตัดมาวางตามความลึกต้องตามทุกภาพ
        var a = HandArt(); a.solid = wideOn ? world != nil && !outside : !realHand; a.real = wideOn && !a.solid
        if let d = demoHands { a.hands = d } else { for i in 0..<2 { if var s = hands[i].state {
            // ตัดภาพมือตามจุดที่เห็นจริงในภาพนั้น ไม่ใช่จุดที่เดาล่วงหน้า
            if a.real, seats[i].own > 0 { s.points = s.raw; a.seats.append((seats[i].sheet, s.flow)) } else { a.seats.append(nil) }
            a.hands.append((s, hands[i].pinching))
        } } }
        a.buttons = palm.buttons; a.alpha = palm.alpha
        if demoHands == nil, !prefs.gaze, let h = logic.state, h.near > 0.55, finger == nil, cursor.isEnabled, let c = cursorAt, let p = project(c) { a.beam = (h.pinch, p, h.size) }
        if vr { stereo.renderer.setHands(a, view: view.bounds.size, distance: a.hands.first.map { depth($0.state) } ?? 0.5, seen: wideOn ? (demoHands != nil ? t : hands.compactMap { $0.state?.stamp }.max() ?? t) : nil); glove.show(HandArt()) } else { glove.show(a) }
    }

    // MARK: หาเป้า
    private func pick(_ o: V3, _ d: V3, slop: CGFloat, keep: Panel.Hit? = nil) -> Panel.Hit? {
        var best: Panel.Hit?; let old = keep ?? aim
        for p in panels where p !== carrying { if let h = p.hit(o, d, slop: slop, keep: old?.panel === p ? old?.spot?.id : nil), best == nil || h.distance < best!.distance { best = h } }
        return best
    }
    /// จุดบนภาพ -> เส้นที่มองออกไป และจุดในห้อง -> จุดบนภาพ ตอนใช้กล้องอัลตร้าไวด์คิดจากท่าหัวเอง
    private func ray(_ p: CGPoint) -> (V3, V3)? {
        guard wideOn else { return view.ray(through: p).map { ($0.origin, simd_normalize($0.direction)) } }
        let b = view.bounds, x = Float((p.x - b.midX) / fx), y = Float((p.y - b.midY) / fx); return (eye, simd_normalize(fwd + wideSide * x - simd_cross(wideSide, fwd) * y))
    }
    private func project(_ w: V3) -> CGPoint? {
        guard wideOn else { return view.project(w) }
        let d = w - eye, z = simd_dot(d, fwd), b = view.bounds; guard z > 0.05 else { return nil }
        return CGPoint(x: b.midX + fx * CGFloat(simd_dot(d, wideSide) / z), y: b.midY - fx * CGFloat(simd_dot(d, simd_cross(wideSide, fwd)) / z))
    }
    private func look() {
        if fit != nil { aim = nil; cursorAt = nil; cursor.isEnabled = false; return }
        if held != nil && carrying == nil { placeCursor(held); return }
        guard carrying == nil else { cursor.isEnabled = false; aim = nil; return }
        // กำลังใช้ปุ่มบนฝ่ามือ หรือไม่มีมือให้ชี้ (นอกแว่น) ไม่ต้องมีจุดเล็ง
        if palm.host != nil || !vr && !prefs.gaze && logic.state == nil { aim = nil; cursorAt = nil; cursor.isEnabled = false; return }
        if let f = finger { aim = f; cursorAt = nil; cursor.isEnabled = false; return } // นิ้วมีวงแหวนของตัวเองบนหน้าต่าง
        if !prefs.gaze, let h = logic.state, !h.palm { aim = pick(h.pose.eye, h.aim, slop: 22) }
        else { aim = pick(eye, fwd, slop: 16) }
        var name = ""; if let a = aim, let s = a.spot { name = a.panel.id.uuidString + "|" + s.id }
        trail.add(CACurrentMediaTime(), name, aim?.point ?? .zero, near: logic.state?.near ?? 0)
        placeCursor(aim)
    }
    private var cursorAt: V3?, trail = AimTrail()
    /// ปุ่มที่เล็งไว้ก่อนนิ้วเริ่มหุบ
    private func target(_ key: String, _ at: CGPoint) -> Panel.Hit? {
        guard let i = key.firstIndex(of: "|") else { return nil }
        let id = String(key[..<i]), name = String(key[key.index(after: i)...])
        guard let p = panels.first(where: { $0.id.uuidString == id }), p.anchor != nil, let s = p.spots.first(where: { $0.id == name }) else { return nil }
        let w = p.body.convert(position: p.local(at), to: nil); return Panel.Hit(panel: p, point: at, distance: simd_distance(w, eye), world: w, spot: s)
    }
    private func placeCursor(_ h: Panel.Hit?) {
        guard ready || isDemo, !outside else { cursor.isEnabled = false; return }
        cursor.isEnabled = !(playing && h?.spot?.id == "scroll")
        let near = Float(logic.state?.near ?? 0), pin: Float = logic.pinching ? 0.55 : 1 - near * 0.35
        if let h {
            let q = h.panel.root.orientation(relativeTo: nil) * simd_quatf(angle: h.back ? .pi : 0, axis: V3(0, 1, 0)), n = q.act(V3(0, 0, 1))
            var at = h.world + n * (h.panel.bare && h.spot != nil ? 0.022 : 0.012)
            if !prefs.gaze, let c = cursorAt, simd_distance(c, at) < 0.15 { at = c + (at - c) * (handRate > 42 ? 0.6 : 0.42) } // มือมา 30 ครั้ง/วิ จอ 60 จึงเกลี่ยให้ลื่น
            cursorAt = at; cursor.setPosition(at, relativeTo: nil); cursor.setOrientation(q, relativeTo: nil)
            cursor.scale = V3(repeating: max(0.3, h.distance) * 0.62 * pin)
        } else {
            cursorAt = nil
            var o = eye, d = fwd; if !prefs.gaze, let s = logic.state { o = s.pose.eye; d = s.aim }
            let p = o + d * 1.4; cursor.setPosition(p, relativeTo: nil); cursor.setOrientation(facing(p, eye: eye, tilt: 1), relativeTo: nil); cursor.scale = V3(repeating: 0.7 * pin)
        }
    }
    /// ระยะฝ่ามือจากกล้อง คิดจากขนาดมือในภาพ แก้ตามมุมที่มือเอียงแล้ว
    private func depth(_ h: HandLogic.State) -> Float { min(1, max(0.12, h.far)) }
    // MARK: แตะด้วยนิ้ว
    /// นิ้วชี้หนึ่งข้างกับหน้าต่างที่อยู่ใต้นิ้ว
    private struct Tip {
        enum Drag { case none, scroll, move, size, off }
        var hit: Panel.Hit?, panel: Panel?, touch = Touch(), trail = Poke(), drag = Drag.none
        /// ปุ่มที่แตะลงไป (spent = แตะเพื่อหยุดหน้าที่กำลังไหล ไม่นับเป็นการกด)
        var spot: Spot?, spent = false, last = CGPoint.zero, ray = V3(0, 0, -1), base: Float = 1
        /// ทิศนิ้วบนหน้าต่าง จุดที่วาดวงแหวน เวลาที่ชี้หน้าต่างไกลค้างไว้ และเวลาที่นิ้วอยู่นอกระยะสบาย
        var turn: Float = -1.2, shown = CGPoint.zero, point = 0.0, off = 0.0, flee = false, at = 0.0, lastKey = 0.0, lastBy = 0
    }
    /// คำสั่งที่กำลังทำมาจากนิ้วแตะ ไม่ใช่จีบ
    private var byFinger = false
    private var tips = [Tip(), Tip()], halos = [Halo(), Halo()], resume: Panel?
    private var finger: Panel.Hit? { tips[active].hit }
    private func dropFingers() { dropFinger(0); dropFinger(1) }
    private func dropFinger(_ i: Int) {
        if tips[i].touch.down { touched(.cancel, i, CACurrentMediaTime()) }
        guard tips[i].panel != nil || tips[i].hit != nil else { return }
        var t = Tip(); t.lastKey = tips[i].lastKey; t.lastBy = tips[i].lastBy; t.at = tips[i].at; tips[i] = t; halos[i].hide()
    }
    /// ยื่นนิ้วชี้ไปแตะหน้าต่างได้เลย เรียกหนึ่งครั้งต่อภาพมือหนึ่งภาพ สองมือแตะพร้อมกันได้
    private func touchFinger(_ i: Int, fresh: Bool, _ now: Double) {
        guard fit == nil, let h = hands[i].state, !h.palm, palm.host != i, palm.busy != i, carrying == nil, zoomer == nil else { dropFinger(i); return }
        guard fresh else { if let e = tips[i].touch.lose(now) { touched(e, i, now) }; if tips[i].panel != nil, !tips[i].touch.gap.on { dropFinger(i) }; return }
        let o = h.pose.eye, d = h.tipRay, dt = min(0.1, max(0.004, h.stamp - tips[i].at)); tips[i].at = h.stamp
        // แตะค้างอยู่ก็อยู่กับบานเดิม แม้นิ้วจะเลยขอบ ไม่อย่างนั้นเป็นบานที่ใกล้ที่สุดใต้นิ้ว
        guard let x = tips[i].touch.down ? tips[i].panel?.flat(o, d) : pick(o, d, slop: 14, keep: tips[i].hit), !x.back else { dropFinger(i); return }
        if tips[i].panel !== x.panel { dropFinger(i); tips[i].panel = x.panel; tips[i].at = h.stamp; tips[i].shown = x.point }
        beckon(i, x, h, dt)
        guard x.distance < 0.95 else { tips[i].hit = nil; halos[i].hide(); return }
        let z = h.tipZ / max(0.5, simd_dot(d, h.pose.fwd)), deep = Float(prefs.look.press) / 100
        let e = tips[i].touch.feed(h.stamp, x.point, gap: x.distance - z + deep, unit: x.panel.scale * Panel.unit, rough: h.rough, ready: h.reaching && h.near < 0.8 && !hands[i].pinching && held == nil)
        comfort(i, x, h, dt)
        guard tips[i].touch.near > 0 else { if tips[i].hit != nil { tips[i].hit = nil; halos[i].hide() }; return }
        if tips[i].hit == nil { tips[i].shown = x.point }
        tips[i].hit = x; tips[i].trail.add(h.stamp, x.point, near: h.near)
        if let b = x.panel.flat(o, h.pose.dir(h.raw[6])) { let v = CGPoint(x: b.point.x - x.point.x, y: x.point.y - b.point.y); if hypot(v.x, v.y) > 4 { tips[i].turn = Float(atan2(v.y, v.x)) } }
        if let e { touched(e, i, h.stamp) }
    }
    /// แตะ ลาก ยก: ปุ่มจมตอนนิ้วโดนแผ่น ทำงานตอนยกนิ้ว ลากแล้วเนื้อหาติดไปกับนิ้ว เหมือนจอมือถือ
    private func touched(_ e: Touch.Event, _ i: Int, _ time: Double) {
        guard let p = tips[i].panel else { return }
        let t = tips[i].touch, id = tips[i].spot?.id ?? ""
        switch e {
        case .down:
            let s = p.spot(at: t.start, slop: 14, keep: tips[i].hit?.spot?.id); tips[i].spot = s; tips[i].drag = .none; tips[i].spent = false; halos[i].hit(); dwellFrom = fwd
            if p.kind == .keys { press(t.start, by: 1, i); return }
            if s?.id == "web" { tips[i].spent = web?.halt() == true } else if p.bare, launcher.moving { launcher.grab(); tips[i].spent = true }
            if let s, !["web", "scroll", "video"].contains(s.id) { click() } else { buzz.impactOccurred(intensity: 0.45) }
        case .drag:
            guard p.kind != .keys else { return }
            if tips[i].drag == .none { grab(i, p, id) }
            slide(i, p, time)
        case .tap: if !tips[i].spent, p.kind != .keys, let s = tips[i].spot { if ["web", "scroll", "video"].contains(s.id) { click() }; letGo(i, time); byFinger = true; activate(p, s.id, t.start); byFinger = false } else { letGo(i, time) }
        case .lift: let s = tips[i].drag == .off && !tips[i].spent ? tips[i].spot : nil; letGo(i, time); if let s { byFinger = true; activate(p, s.id, t.start); byFinger = false }
        case .cancel: letGo(i, time)
        }
    }
    private func grab(_ i: Int, _ p: Panel, _ id: String) {
        tips[i].last = tips[i].touch.at; tips[i].ray = hands[i].state?.tipRay ?? fwd; tips[i].base = p.scale
        if tips[1 - i].drag != .none { tips[i].drag = .off; tips[i].spot = nil; return } // อีกมือลากอยู่
        let t = tips[i].touch, dx = t.at.x - t.start.x, dy = t.at.y - t.start.y // นิ้วไถลมาเท่านี้แล้วกว่าจะรู้ว่าเป็นการลาก
        if p.bare { tips[i].drag = .scroll; launcher.grab(slip: -dx) }
        else if id == "web" { tips[i].drag = .scroll; web?.grab(at: t.start, slip: dy) }
        else if id == "scroll" { tips[i].drag = .scroll; script.sync(scriptPos); script.grab(); script.slip(-dy) }
        else { tips[i].drag = id == "move" ? .move : id == "size" ? .size : .off }
    }
    private func slide(_ i: Int, _ p: Panel, _ time: Double) {
        let at = tips[i].touch.at, dx = at.x - tips[i].last.x, dy = at.y - tips[i].last.y; tips[i].last = at
        switch tips[i].drag {
        case .none: break
        case .scroll: if p.bare { launcher.drag(-dx, time) } else if tips[i].spot?.id == "web" { web?.drag(dy, time) } else { script.drag(-dy, time) }
        case .move: // หน้าต่างติดไปกับนิ้ว อยู่ห่างตาเท่าเดิม
            guard let d = hands[i].state?.tipRay else { return }
            let q = simd_quatf(from: tips[i].ray, to: d), at = eye + q.act(p.root.position(relativeTo: nil) - eye); tips[i].ray = d; guard at.ok else { return }
            p.root.setPosition(at, relativeTo: nil); p.root.setOrientation(facing(at, eye: eye, tilt: 1), relativeTo: nil)
        case .size: // ลากมุม ขนาดเปลี่ยนตามระยะจากกลางบาน
            let c = CGPoint(x: p.size.width / 2, y: p.size.height / 2), a = hypot(tips[i].touch.start.x - c.x, tips[i].touch.start.y - c.y), b = hypot(at.x - c.x, at.y - c.y) * CGFloat(p.scale / max(0.01, tips[i].base))
            p.scale = fair(p, tips[i].base * Float(b / max(1, a)))
        case .off: // ไถลออกนอกปุ่มไปไกล = เปลี่ยนใจ ไม่กด
            if let s = tips[i].spot, !s.rect.insetBy(dx: -26, dy: -26).contains(at) { tips[i].spot = nil }
        }
    }
    private func letGo(_ i: Int, _ time: Double) {
        let p = tips[i].panel
        switch tips[i].drag {
        case .scroll: if p?.bare == true { launcher.release(time) } else if tips[i].spot?.id == "web" { web?.release(time) } else { script.letGo(time) }
        case .move: if let p { pin(p, p.root.transformMatrix(relativeTo: nil)); p.home = nil; remember() }
        case .size: remember()
        default: if p?.bare == true, tips[i].spent { launcher.release(time) }
        }
        tips[i].drag = .none; tips[i].spot = nil; tips[i].spent = false
    }
    /// ขนาดหน้าต่างที่ยังใช้งานได้ หน้าต่างใกล้ตัวเล็กกว่าได้ เพราะมองเห็นเท่ากัน
    private func fair(_ p: Panel, _ k: Float) -> Float { let r: Float = p.close ? 0.42 : 1; return min(2.6 * r, max(0.45 * r, k)) }
    /// ปุ่มใต้นิ้วสว่างขึ้นตามระยะ และวงแหวนตามนิ้ว ทำทุกเฟรมของจอ
    private func lightFingers(_ dt: Float) {
        for i in [1 - active, active] {
            guard let f = tips[i].hit else { continue }
            let t = tips[i].touch, id = t.down ? tips[i].spot?.id : f.spot?.id, on = t.down && !tips[i].spent && tips[i].spot != nil, p = f.panel
            if i == active || tips[active].hit?.panel !== p { p.hover = id; p.heat = t.near; p.pressed = on } else { p.hover2 = id; p.heat2 = t.near; p.pressed2 = on }
            let k = CGFloat(1 - exp(-dt * 38)); tips[i].shown.x += (f.point.x - tips[i].shown.x) * k; tips[i].shown.y += (f.point.y - tips[i].shown.y) * k
            halos[i].show(p, tips[i].shown, turn: tips[i].turn, gap: max(0, t.gap.x), down: t.down, dt)
        }
    }

    // MARK: หน้าต่างในระยะเอื้อม
    /// บานที่มีปุ่มให้กดจะเปิดมาอยู่ในระยะเอื้อมเลย ส่วนบานที่เอาไว้ดูอยู่ไกลตามเดิม ชี้ค้างไว้แล้วจะลอยเข้ามา
    private static let handy: Set<Kind> = [.web, .settings, .vr, .timer, .script, .worlds, .coach]
    /// เปิดการแตะไว้ และมีตัวจับมือให้แตะได้จริง
    private var poking: Bool { prefs.touch && prefs.hands }
    /// ระยะเอื้อม (เมตร): ในแว่น 42 ซม. ตามที่ Meta แนะนำสำหรับการแตะด้วยนิ้ว ตอนถือมือถือใกล้กว่า เพราะแขนต้องอ้อมมือถือไป
    private var arm: Float { armNow ?? Float(prefs.look.reach) / 100 * (vr ? 1 : 0.72) }
    /// ระยะที่เรียนรู้จากแขนคนนี้ในรอบนี้
    private var armNow: Float?
    private func within(_ yaw: Float, _ pitch: Float) -> V3 { let p = pitch - (vr ? 0.12 : 0); return eye + V3(sin(yaw) * cos(p), sin(p), -cos(yaw) * cos(p)) * arm }
    /// เรียกหน้าต่างเข้ามาใกล้มือ ขนาดที่เห็นเท่าเดิม บานใกล้มีได้ทีละบาน บานอื่นถอยไป
    private func bring(_ p: Panel, quiet: Bool = false) {
        guard !p.close, !p.bare, p.kind != .keys, carrying !== p, p.anchor != nil else { return }
        for i in 0..<2 where tips[i].panel === p { dropFinger(i) }
        for q in panels where q.close && q !== p && q.kind != .keys { send(q) }
        let m = p.root.transformMatrix(relativeTo: nil), from = m.position, was = p.scale, v = from - eye, l = max(0.2, simd_length(v)), d = v / l
        let to = l > 0.25 ? eye + d * arm : within(heading, asin(max(-0.5, min(0.35, fwd.y))))
        p.home = (m, was); p.close = true; p.scale = was * arm / l; pin(p, at: to, tilt: 1); p.glide(from: from, was: was); dress(p); if !quiet { click() }
    }
    /// ส่งกลับที่เดิม
    private func send(_ p: Panel) {
        guard p.close else { return }
        for i in 0..<2 where tips[i].panel === p { dropFinger(i) }
        let from = p.root.position(relativeTo: nil), was = p.scale, v = from - eye, l = max(0.2, simd_length(v)), far: Float = 1.15, at = eye + v * (far / l)
        var home = (at: simd_float4x4(at, facing(at, eye: eye)), scale: was * far / l) // ไม่รู้ที่เดิม หรือเดินมาจนที่เดิมไปอยู่ข้างหลังแล้ว: ถอยออกไปตรงๆ
        if let h = p.home { let d = h.at.position - eye, m = max(0.2, simd_length(d)); if simd_dot(d / m, v / l) > 0.5 { home = h } }
        p.close = false; p.home = nil; p.scale = home.scale; pin(p, home.at); p.glide(from: from, was: was); dress(p)
    }
    /// ชี้นิ้วไปที่หน้าต่างไกลค้างไว้ = เรียกเข้ามา (บานที่ผู้ใช้ส่งกลับไปเองไม่เรียก)
    private func beckon(_ i: Int, _ x: Panel.Hit, _ h: HandLogic.State, _ dt: Double) {
        let p = x.panel, on = prefs.touch && x.distance > 0.62 && !p.close && !p.stay && !p.bare && p.kind != .keys && keys == nil && h.pointing && h.near < 0.5 && !hands[i].pinching && held == nil && h.speed < 120
        tips[i].point = on ? tips[i].point + dt : max(0, tips[i].point - dt * 2)
        if tips[i].point > 0.4 { tips[i].point = 0; bring(p) }
    }
    /// หน้าต่างใกล้ปรับระยะให้พอดีแขนเอง: นิ้วเลยแผ่นไปแล้วโดยไม่ได้แตะ หรือยื่นมาชี้แต่ยังห่างเกินเอื้อม แผ่นจะขยับมาอยู่หน้านิ้วพอดี
    /// ขนาดที่เห็นเท่าเดิมตลอด จึงแทบไม่รู้สึก แต่แตะได้โดยไม่ต้องเหยียดแขนสุดหรืองอแขนจนเมื่อย
    private func comfort(_ i: Int, _ x: Panel.Hit, _ h: HandLogic.State, _ dt: Double) {
        let p = x.panel, t = tips[i].touch, mine = p.close || p.kind == .keys || p.bare
        guard prefs.touch, mine, prefs.look.follow, tips.allSatisfy({ !$0.touch.down }) else { tips[i].off = 0; tips[i].flee = false; return }
        if t.gap.x > 0.035 { tips[i].flee = false }
        let over = t.behind || tips[i].flee, short = h.pointing && t.gap.x > 0.13 && t.gap.x < 0.4
        guard h.reaching, h.near < 0.5, h.speed < 150, tips[i].flee || abs(t.gap.v) < 0.16, over || short else { tips[i].off = max(0, tips[i].off - dt * 3); return }
        tips[i].off += dt; guard tips[i].off > 0.22 else { return }
        tips[i].flee = over
        let l = simd_distance(p.root.position(relativeTo: nil), eye), span: ClosedRange<Float> = vr ? 0.30...0.62 : 0.22...0.5
        let to = min(span.upperBound, max(span.lowerBound, l + (over ? 0.35 : -0.25) * Float(dt))); guard abs(to - l) > 1e-4 else { tips[i].flee = false; return }
        shift(p, to / l); armNow = to
    }
    /// เลื่อนหน้าต่างเข้าออกตามแนวสายตา ขนาดที่เห็นเท่าเดิม
    private func shift(_ p: Panel, _ k: Float) {
        let at = p.root.position(relativeTo: nil), to = eye + (at - eye) * k; p.root.setPosition(to, relativeTo: nil); p.scale *= k
        for i in 0..<2 where tips[i].panel === p { tips[i].touch.nudge(simd_distance(to, eye) - simd_distance(at, eye)) }
    }
    /// ตอนใช้กล้องของ ARKit ตัวตัดรูปมือรู้ความลึกแค่คร่าวๆ วาดหน้าต่างใกล้ให้ลึกกว่าจริงนิดหนึ่ง นิ้วจะอยู่หน้าแผ่นเสมอ
    private func recess() {
        let on = !wideOn && realHand
        for p in panels { let l = simd_distance(p.root.position(relativeTo: nil), eye); p.recess = on && (p.close || p.kind == .keys || p.bare) && l < 0.75 ? (eye, (l + 0.13) / l) : nil }
    }

    // MARK: แป้นพิมพ์ลอย
    private(set) var keys: Keyboard?
    func openKeys(_ g: Keyboard.Goal, text: String = "") {
        closeKeys()
        let thai: Bool; if case .address = g { thai = false } else { thai = !(text.unicodeScalars.first.map { $0.isASCII } ?? false) }
        let k = Keyboard(goal: g, text: text, thai: thai); keys = k
        // วางใกล้ตัว ต่ำกว่าสายตา เอียงเข้าหาหน้าเหมือนวางบนโต๊ะ เว็บที่อยู่ใกล้ถอยไปก่อน พิมพ์เสร็จแล้วค่อยกลับมา
        let y = heading, d: Float = poking ? arm * 0.97 : vr ? 0.55 : 0.6, down = tan(max(-0.6, min(0.2, asin(fwd.y))) - (vr ? 0.30 : 0.20)); k.panel.scale = poking ? d * (vr ? 1 : 1.2) : vr ? 0.52 : 0.58
        if let w = panel(.web) { w.chrome = false; if w.close { send(w); resume = w } }
        dwellFrom = fwd; k.panel.rewind(); pin(k.panel, at: V3(eye.x + sin(y) * d, eye.y + down * d, eye.z - cos(y) * d), tilt: 1)
        say("แตะแป้นด้วยนิ้วได้เลย ใช้ได้สองมือ หรือเล็งแล้วจีบ", 4)
    }
    func closeKeys() { if let k = keys { keys = nil; close(k.panel); comeBack() } }
    /// บานที่หลีกทางให้แป้นพิมพ์หรือหน้าแอป กลับมาอยู่ใกล้มือเหมือนเดิม
    private func comeBack() { guard let p = resume else { return }; resume = nil; if poking, p.anchor != nil { bring(p, quiet: true) } }
    private var repeatAt = 0.0, repeatHand = 0, repeatBy = 0
    /// กดปุ่มที่ใกล้จุดนั้นที่สุด by = 1 จิ้ม, 2 จีบ ถ้าท่าเดียวถูกนับทั้งสองแบบจะพิมพ์แค่ครั้งเดียว
    private func press(_ p: CGPoint, by: Int, _ i: Int, keep: String? = nil) {
        let now = CACurrentMediaTime(), t = tips[i]
        guard let k = keys, now - t.lastKey > (by == t.lastBy ? 0.12 : 0.4), let s = k.panel.spot(at: p, slop: 16, keep: keep ?? t.hit?.spot?.id ?? k.panel.hover) else { return }
        if s.id == "close" { click(true); closeKeys(); return }
        guard s.id.hasPrefix("k") else { return }
        tips[i].lastKey = now; tips[i].lastBy = by; if by == 1 { tips[i].spot = s }; click(); if s.id == "k:del" { repeatAt = now + 0.55; repeatHand = i; repeatBy = by }
        key(s.id)
    }
    /// กดลบค้าง = ลบต่อเนื่อง
    private func holdDelete() {
        guard repeatAt > 0 else { return }
        let h = hands[repeatHand], t = tips[repeatHand].touch
        guard keys != nil, h.state != nil, repeatBy == 2 ? h.pinching : t.down else { repeatAt = 0; return }
        if CACurrentMediaTime() > repeatAt { repeatAt = CACurrentMediaTime() + 0.11; buzz.impactOccurred(intensity: 0.4); key("k:del") }
    }
    private func key(_ id: String) {
        guard let k = keys else { return }
        k.panel.flash(id)
        let act = k.press(id)
        if case .close = act { closeKeys(); return }
        switch k.goal {
        case .address:
            switch act {
            case .insert(let s): k.text += s
            case .delete: if !k.text.isEmpty { var u = k.text.unicodeScalars; u.removeLast(); k.text = String(u) } // ลบสระหรือวรรณยุกต์ทีละตัว
            case .go: let t = k.text; closeKeys(); web?.go(t)
            default: break
            }
        case .field(let secret):
            // ขึ้นตัวอักษรทันที แล้วค่อยเทียบกับที่เว็บรับไว้จริงเมื่อตอบกลับครบ
            let show: (String?) -> Void = { [weak self, weak k] v in
                guard let k else { return }
                k.waiting -= 1
                guard let v else { if k.waiting <= 0 { self?.say("ช่องพิมพ์ในเว็บปิดไปแล้ว แตะช่องนั้นอีกครั้ง หรือใช้ปุ่ม \"พิมพ์\" บนหน้าต่างเว็บ") }; return }
                if k.waiting <= 0 { k.text = secret ? String(repeating: "•", count: v.count) : v }
            }
            switch act {
            case .insert(let s): k.text += secret ? String(repeating: "•", count: s.count) : s; k.waiting += 1; web?.insert(s, done: show)
            case .delete:
                if !k.text.isEmpty { var u = k.text.unicodeScalars; u.removeLast(); k.text = String(u) }
                k.waiting += 1; web?.delete(done: show)
            case .go: web?.submit(); closeKeys()
            default: break
            }
        }
    }

    // MARK: เว็บจริงวางทับภาพ AR (ใช้เมื่อเว็บไม่ยอมให้ดึงเฟรมวิดีโอ)
    private var live = false
    private var warned = false
    private func placeLive() {
        if vr, !warned, web?.blocked == true, web?.playing == true { warned = true; say("เว็บนี้ไม่ให้นำภาพวิดีโอเข้าแว่น ได้ยินแต่เสียง ดูภาพได้ในโหมดปกติ", 8) }
        let want = !vr && !wantTyping && web?.blocked == true && web?.playing == true
        guard want, let w = web, let p = panel(.web), let q = liveCorners(p) else { if live { live = false; web?.web.layer.transform = CATransform3DIdentity; stage.dot.isHidden = true; parkWeb() }; return }
        if !live { live = true; w.web.layer.anchorPoint = .zero; w.web.layer.position = .zero; w.web.layer.cornerRadius = 16; w.web.layer.masksToBounds = true; w.web.isUserInteractionEnabled = false; stage.insertSubview(w.web, aboveSubview: view) }
        w.web.layer.position = .zero; w.web.layer.transform = Engine.warp(w.web.bounds.size, q)
        if let a = aim, a.panel === p, let c = project(a.world) { stage.dot.isHidden = false; stage.dot.center = view.convert(c, to: stage) } else { stage.dot.isHidden = true }
    }
    private func liveCorners(_ p: Panel) -> [CGPoint]? {
        let r = WebWindow.box, pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        var out: [CGPoint] = []
        for q in pts { let w = p.body.convert(position: p.local(q), to: nil); guard simd_dot(w - eye, fwd) > 0.1, let s = project(w) else { return nil }; out.append(view.convert(s, to: stage)) }
        let area = (out[2].x - out[0].x) * (out[3].y - out[1].y) - (out[3].x - out[1].x) * (out[2].y - out[0].y)
        return area > 100 ? out : nil // หันหลังให้หรือเอียงเกินไป ไม่ต้องวาง
    }
    /// ดัดสี่เหลี่ยมให้ตรงกับสี่มุมบนจอ (มุมซ้ายบน ขวาบน ขวาล่าง ซ้ายล่าง)
    static func warp(_ s: CGSize, _ q: [CGPoint]) -> CATransform3D {
        let dx1 = q[1].x - q[2].x, dx2 = q[3].x - q[2].x, dy1 = q[1].y - q[2].y, dy2 = q[3].y - q[2].y
        let sx = q[0].x - q[1].x + q[2].x - q[3].x, sy = q[0].y - q[1].y + q[2].y - q[3].y, det = dx1 * dy2 - dx2 * dy1
        guard abs(det) > 1e-6 else { return CATransform3DIdentity }
        let g = (sx * dy2 - dx2 * sy) / det, h = (dx1 * sy - sx * dy1) / det
        var t = CATransform3DIdentity
        t.m11 = (q[1].x - q[0].x + g * q[1].x) / s.width; t.m12 = (q[1].y - q[0].y + g * q[1].y) / s.width; t.m14 = g / s.width
        t.m21 = (q[3].x - q[0].x + h * q[3].x) / s.height; t.m22 = (q[3].y - q[0].y + h * q[3].y) / s.height; t.m24 = h / s.height
        t.m41 = q[0].x; t.m42 = q[0].y
        return t
    }

    // MARK: โหมด VR
    private var dwellFrom: V3?, lastHand = 0.0, dwellID: String?, dwellAmount: Float = 0, lookDown: Float = 0, vrSince = 0.0
    private lazy var dwellDot: ModelEntity = { let e = ModelEntity(mesh: .generatePlane(width: 0.022, height: 0.022, cornerRadius: 0.011), materials: [Kit.flat(UIColor(hex: 0xFFD27A), 0.95)]); e.position.z = 0.001; cursor.addChild(e); return e }()
    func toggleVR() { setVR(!vr) }
    func setVR(_ on: Bool) {
        guard on != vr else { return }
        guard !on || stereo.renderer.usable else { say("เครื่องนี้เปิดโหมด VR ไม่ได้"); return }
        closeKeys(); dropFingers(); let menu = launcher.isOpen, leaving = wideOn && !on; if let p = panels.first(where: { $0.close }) { send(p); resume = p }
        Trace.mark(on ? "เข้าโหมดแว่น" : "ออกจากโหมดแว่น"); vr = on; armNow = nil; hudHidden = on; vrSince = CACurrentMediaTime(); lookDown = 0; dwellAmount = 0; fit = nil; lean = 0; backNow = 1
        rescale(on ? Float(prefs.look.big) : 1 / Float(prefs.look.big))
        stage.stereo.isHidden = !on; tuneVR(); stereo.renderer.setHands(HandArt(), view: .zero, distance: 1); drawHands(); feel(on); if !on { later { $0.closeWide() } }
        if on {
            view.renderCallbacks.postProcess = stereo.renderer.callback(); stereo.renderer.setP3(vivid())
            if prefs.look.wide { later { $0.openWide() } }
            Trace.mark("ในแว่นแล้ว"); say("ใส่มือถือในแว่น หงายฝ่ามือเพื่อเรียกปุ่ม จีบเพื่อกด หรือก้มมองพื้นค้างไว้เพื่อเปิดหน้าแอป", isDemo ? 0.1 : 10)
        } else { view.renderCallbacks.postProcess = nil; dwellDot.isEnabled = false; say("กลับโหมดปกติแล้ว", 3) }
        if poking, !leaving { later { if menu, $0.launcher.isOpen { let r = $0.resume; $0.openMenu(); $0.resume = $0.resume ?? r } else { $0.comeBack() } } } // ออกจากกล้องอัลตร้าไวด์: รอห้องใหม่พร้อมก่อน แล้ว found() จัดให้
        redraw(.vr); redraw(.settings)
    }
    /// ARView วาดด้วยขอบเขตสีของจอ P3 หรือเปล่า ดูจากเลเยอร์ของมันเอง
    private func vivid() -> Bool {
        func find(_ l: CALayer) -> CAMetalLayer? { if let m = l as? CAMetalLayer { return m }; for s in l.sublayers ?? [] { if let m = find(s) { return m } }; return nil }
        let m = find(view.layer), name = m?.colorspace?.name.map { $0 as String } ?? "ไม่ระบุ"; Trace.mark("สีของ ARView \(name) \(m?.pixelFormat.rawValue ?? 0)"); return name.contains("P3")
    }
    /// จอในแว่นมีราว 13 จุดต่อองศา ตัวหนังสือขนาดปกติจึงเล็กไป ขยายหน้าต่างให้ตอนอยู่ในแว่น
    private var bigger: Float { vr ? Float(prefs.look.big) : 1 }
    private func tuneVR() {
        let l = fit?.look ?? prefs.look, step = fit?.step.rawValue ?? 0
        stereo.renderer.change {
            $0.lensMM = Float(l.lens); $0.eyeMM = Float(l.eye); $0.zoom = Float(l.zoom); $0.lift = Float(l.lift); $0.high = Float(l.high); $0.bend = Fit.Look.curve * Float(l.bend)
            $0.tint = l.fringe; $0.crisp = Float(l.crisp); $0.ipd = l.deep ? Float(l.gap / 1000) : 0; $0.test = Int32(step)
        }
        var room = l; room.light *= 1 - prefs.dim; stereo.renderer.tune(room, flipped: flipped, late: late); stereo.quality = min(CGFloat(l.detail), [3, 2.2, 1.6][heat])
    }
    /// ภาพจากกล้องอัลตร้าไวด์เก่ากว่าเวลาที่แจ้งกี่วินาที: วัดเองจากการหันหัว บวกที่ผู้ใช้ปรับ
    private var late: Double { beat.now.lag + prefs.look.lag / 1000 }
    private var flipped = false
    #if !targetEnvironment(simulator)
    private let motion = CMMotionManager(), motionQueue = OperationQueue()
    #endif
    /// อ่านไจโรเฉพาะตอนอยู่ในแว่น
    private func feel(_ on: Bool) {
        #if !targetEnvironment(simulator)
        motion.stopDeviceMotionUpdates(); stereo.renderer.spin.reset(); stereo.renderer.neck.face(heading); stereo.renderer.shot(nil)
        flipped = view.window?.windowScene?.interfaceOrientation == .landscapeLeft
        guard on, motion.isDeviceMotionAvailable else { return }
        let spin = stereo.renderer.spin, neck = stereo.renderer.neck, left = flipped
        motion.deviceMotionUpdateInterval = 0.01; motionQueue.maxConcurrentOperationCount = 1; motionQueue.qualityOfService = .userInteractive
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { @Sendable d, _ in
            guard let d else { return }; let r = d.rotationRate, q = d.attitude.quaternion, g = d.gravity
            neck.add(d.timestamp, simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w)), down: SIMD3<Float>(Float(g.x), Float(g.y), Float(g.z)), left: left)
            spin.add(d.timestamp, Spin.view(SIMD3<Float>(Float(r.x), Float(r.y), Float(r.z)), left: left))
        }
        #endif
    }

    // MARK: กล้องอัลตร้าไวด์
    private let wideEye = WideEye(), beat = Beat()
    private var wideOn = false, waitTold = 0.0, wideAgain = false, wideFine = false, demoWide = false, wideSince = 0.0, wideAt = 0.0, wideTan: Float = 1.33, wideSide = V3(1, 0, 0), pivot = V3(0, 1.4, 0)
    /// พัก ARKit แล้วใช้กล้องอัลตร้าไวด์แทน หน้าต่างอยู่ที่เดิมในห้อง แต่จะรู้แค่ทิศที่หัน ไม่รู้ว่าเดิน
    private func openWide() {
        guard vr, !wideOn else { return }
        func no(_ why: String) { Trace.mark("กว้าง: เปิดไม่ได้ " + why); if !isDemo { say("เปิดกล้องอัลตร้าไวด์ไม่ได้ ใช้กล้องปกติแทน", 6) } }
        guard !wideEye.dead || demoWide, !easelBad, WideEye.device != nil || demoWide, stereo.renderer.usableWide else { no("กล้อง \(!wideEye.dead) ตัววาด \(!easelBad)"); return }
        if easel == nil {
            Trace.mark("กว้าง: สร้างตัววาด")
            guard #available(iOS 18.0, *) else { no("ต้องใช้ iOS 18"); return }
            do { easel = try Canvas(stereo.renderer) } catch { no("\(error)"); return }
        }
        guard let easel else { return }
        if carrying != nil { drop() }
        // ถอดหน้าต่างออกจากหมุดของ ARKit ให้หมดก่อนพัก แล้วค่อยปักใหม่ที่เดิม
        Trace.mark("กว้าง: ถอดหน้าต่าง \(panels.count)")
        let hung = panels.filter { $0.anchor != nil }.map { ($0, $0.root.transformMatrix(relativeTo: nil)) }; for (p, _) in hung { p.remove(from: view) }
        wideOn = true; wideAgain = false; wideFine = false; wideSince = CACurrentMediaTime(); wideAt = 0; lostAt = 0; frameTime = 0
        pivot = eye - simd_quatf(angle: -heading, axis: V3(0, 1, 0)).act(Neck.reach); stereo.renderer.neck.face(heading)
        #if !targetEnvironment(simulator)
        Trace.mark("กว้าง: พัก ARKit"); view.session.pause()
        #endif
        view.renderCallbacks.postProcess = nil; sub?.cancel(); sub = nil
        Trace.mark("กว้าง: ย้ายของ"); easel.base.addChild(stand); easel.resize(view.bounds.size, scale: wideScale); easel.place(eye, simd_quatf(angle: -heading, axis: V3(0, 1, 0)), half: wideTan)
        setBackground(world != nil && !outside ? UIColor(hex: WorldScene.all[max(0, worldIndex)].fog) : nil); for (p, m) in hung { pin(p, m) }
        beat.start(lag: prefs.beat); tuneVR(); wire(); Trace.mark("กว้าง: เริ่มวาดเอง"); easel.begin { [weak self] dt in self?.update(dt) }
        wideEye.start(after: 0.6)
    }
    /// ภาพกว้างขึ้นสองเท่า ตัวหนังสือจึงต้องการจุดภาพมากขึ้น ถ้าเครื่องร้อนค่อยลด
    private var wideScale: CGFloat { min([3, 2.4, 1.9][heat], UIScreen.main.nativeScale) }
    private func wire() {
        let r = stereo.renderer, b = beat, left = flipped
        wideEye.listen { @Sendable s in
            r.setRoom(s)
            // วัดจังหวะกล้องจากการหันหัวไปด้วย ทำบนเธรดของกล้อง ไม่ขวางการวาด
            guard b.wants(s.time), CVPixelBufferLockBaseAddress(s.pixel, .readOnly) == kCVReturnSuccess else { return }
            defer { CVPixelBufferUnlockBaseAddress(s.pixel, .readOnly) }
            guard let y = CVPixelBufferGetBaseAddressOfPlane(s.pixel, 0) else { return }
            b.feed(UnsafePointer(y.assumingMemoryBound(to: UInt8.self)), width: CVPixelBufferGetWidth(s.pixel), height: CVPixelBufferGetHeight(s.pixel), row: CVPixelBufferGetBytesPerRowOfPlane(s.pixel, 0), time: s.time, tan: Float(CVPixelBufferGetWidth(s.pixel)) / 2 / s.lens.fx, flipped: left) { r.neck.turn(from: $0, to: $1) }
        }
    }
    /// กลับไปใช้กล้องของ ARKit เริ่มห้องใหม่แล้วเรียงหน้าต่างไว้ตรงหน้า
    private func closeWide() {
        guard wideOn else { return }
        if beat.now.sure > 3 { prefs.beat = beat.now.lag }
        wideOn = false; wideEye.listen(nil); stereo.renderer.setRoom(nil); easel?.end(); if easelBad { easel = nil }
        ground.addChild(stand); listen(); frameTime = 0
        setBackground(world != nil && !outside ? UIColor(hex: WorldScene.all[max(0, worldIndex)].fog) : nil); feel(vr); tuneVR()
        wideEye.stop { [weak self] in Task { @MainActor in
            guard let self, !self.wideOn else { return }
            self.restartRoom() // กล้องปิดสนิทแล้ว ARKit ถึงจะเปิดกล้องของมันได้
            try? await Task.sleep(nanoseconds: 400_000_000) // ให้ ARKit เดินก่อน ค่อยต่อจอสองตากลับ
            if self.vr, !self.wideOn { self.view.renderCallbacks.postProcess = self.stereo.renderer.callback() }
        } }
    }
    /// ท่าหัวของเฟรมนี้จากเซนเซอร์
    private func poseWide() {
        let now = CACurrentMediaTime(); guard let q = stereo.renderer.neck.at(now) else { return }
        eye = pivot + q.act(Neck.reach); fwd = q.act(V3(0, 0, -1)); wideSide = q.act(V3(1, 0, 0)); axes = Gaze(fwd, last: heading); heading = axes.heading
        fx = view.bounds.width / 2 / CGFloat(wideTan); easel?.place(eye, q, half: wideTan); stereo.renderer.shot(now)
    }
    private func feedWide() {
        let now = CACurrentMediaTime()
        if !easelBad, let bad = easel?.trouble { easelBad = true; giveUp("ตัววาดมีปัญหา " + bad); return }
        guard let s = wideEye.take(after: frameTime) else {
            // กล้องที่เคยได้ภาพแล้วเงียบไป: เปิดใหม่หนึ่งครั้ง ถ้ายังไม่ได้ใช้กล้องเดิม จะได้ไม่มืดอยู่ในแว่น (ตอนเปิดครั้งแรก WideEye ลองซ้ำให้เอง)
            let quiet = now - max(wideSince, wideAt)
            if wideAt > 0, quiet > 2.5, !wideAgain { wideAgain = true; Trace.mark("กว้าง: ภาพหยุด เปิดใหม่"); wideEye.start(after: 0) }
            if quiet > 2.5, now > waitTold { waitTold = now + 4; say("กำลังเปิดกล้อง รอสักครู่", 4) }
            if quiet > 11 || wideEye.dead && !demoWide { giveUp("ไม่มีภาพจากกล้อง") }
            return
        }
        frameTime = s.time; wideAt = now; wideAgain = false; if !wideFine, easel?.live == true, now - wideSince > 6 { wideFine = true; Trace.mark("กว้าง: ใช้ได้") }
        let w = Float(CVPixelBufferGetWidth(s.pixel)), h = Float(CVPixelBufferGetHeight(s.pixel)), t = w / 2 / s.lens.fx
        if abs(t - wideTan) > 0.002 { wideTan = t }
        if !ready { ready = true; readyAt = now }
        tuneVR() // จังหวะกล้องที่วัดได้เปลี่ยนไปเรื่อยๆ จนนิ่ง
        let left = view.window?.windowScene?.interfaceOrientation == .landscapeLeft; if left != flipped { feel(true); wire() } // หมุนมือถือกลับด้านทั้งที่ใส่อยู่
        guard wantHands(now), !demoMute, let (d, p) = wideView(s) else { return }
        let size = view.bounds.size, zoom = CGFloat(prefs.look.span)
        if smart {
            if brain.feed(HandBrain.Frame(pixel: s.pixel, depth: nil, time: s.time, lens: s.lens, flipped: flipped, display: d, view: size, pose: p, zoom: zoom)) { lastFind = now }
        } else if finder.feed(s.pixel, depth: nil, time: s.time, orientation: flipped ? .landscapeLeft : .landscapeRight, display: d, view: size) { lastFind = now; sentPose = p; sentZoom = zoom }
    }
    private var demoMute = false
    /// ตำแหน่งในภาพกล้อง (0–1) -> ตำแหน่งบนจอ (0–1) และท่าหัวตอนถ่าย รวมที่เลนส์กล้องไม่ได้อยู่ตรงตา เส้นขอบกับจุดเล็งจะตรงกับมือที่เห็น
    private func wideView(_ s: WideEye.Shot) -> (CGAffineTransform, Pose)? {
        guard let q = stereo.renderer.neck.at(s.time - late) else { return nil }
        let w = Float(CVPixelBufferGetWidth(s.pixel)), h = Float(CVPixelBufferGetHeight(s.pixel)), t = w / 2 / s.lens.fx
        let size = view.bounds.size, l = prefs.look, sign: Float = flipped ? -1 : 1, k = sign * Float(l.span), back = world != nil && !outside ? 0 : backNow
        let x = 0.5 - k * s.lens.cx / w - sign * Float(l.sideX) / 1000 * back / (2 * t), y = 0.5 - k * s.lens.cy / h - sign * Float(l.sideY) / 1000 * back * s.lens.fy / h
        let d = CGAffineTransform(a: CGFloat(k), b: 0, c: 0, d: CGFloat(k), tx: CGFloat(x), ty: CGFloat(y)), off = SIMD2<Float>(Float(l.sideX), Float(l.sideY)) / 1000 * sign
        return (d, Pose(eye: pivot + q.act(Neck.reach), right: q.act(V3(1, 0, 0)), up: q.act(V3(0, 1, 0)), fwd: q.act(V3(0, 0, -1)), fx: size.width / 2 / CGFloat(t), mid: CGPoint(x: size.width / 2, y: size.height / 2), off: off, back: back))
    }
    private func giveUp(_ why: String) {
        wideSince = CACurrentMediaTime() + 60; Trace.mark("กว้าง: กลับไปกล้องปกติ " + why)
        later { $0.closeWide(); $0.say("เปิดกล้องอัลตร้าไวด์ไม่ได้ ใช้กล้องปกติแทน", 6) }
    }
    /// บรรทัดบอกสภาพ แบบเดียวกับหน้าเว็บลองแว่น
    private var eyesight: String {
        let screen = "จอ \(((min(stereo.quality, UIScreen.main.nativeScale) * 10).rounded()) / 10) เท่า \(Int(fps.rounded()))/วิ"
        guard vr else { return "ยังไม่ได้เข้าแว่น · " + screen }
        let note = easelBad ? "ตัววาดใช้กับเครื่องนี้ไม่ได้" : wideEye.note, stuck = note.isEmpty ? "" : " · อัลตร้าไวด์: " + note.prefix(70)
        guard wideOn else { return "กล้องปกติของ ARKit · " + screen + (stereo.renderer.spin.trust > 0.5 ? " · หมุนตามหัวแล้ว" : "") + stuck }
        if wideEye.rate == 0 { return "กำลังเปิดกล้องอัลตร้าไวด์ · " + screen + stuck }
        let b = beat.now, wide = Int((atan(wideTan * Float(prefs.look.span)) * 360 / .pi).rounded()), ms = Int((late * 1000).rounded())
        return "Back Ultra Wide \(Int(wideEye.rate.rounded()))/วิ · กว้าง \(wide)°\(easel?.pair == true ? " · แยกสองตา" : "") · คลาด \(ms) ms (\(b.sure > 0 ? "วัดแล้ว" : "หันซ้ายขวาเพื่อวัด")) · " + screen
    }

    private func swapEye() { later { $0.prefs.look.wide ? $0.openWide() : $0.closeWide() } }
    /// ทำหลังจบเฟรมนี้ จะได้ไม่สลับชุดภาพกลางการอัปเดตของ RealityKit
    private func later(_ f: @escaping @MainActor (Engine) -> Void) { DispatchQueue.main.async { [weak self] in if let self { f(self) } } }
    private var vrTab = 0
    private func rescale(_ k: Float) { guard k.isFinite, abs(k - 1) > 0.001 else { return }; for q in panels where !q.bare && q.kind != .keys { q.scale = fair(q, q.scale * k); if let h = q.home { q.home = (h.at, min(2.6, max(0.45, h.scale * k))) } } }
    /// ปุ่มลบบวกในหน้าตั้งค่าแว่น เห็นผลทันที
    private func turnKnob(_ id: String, _ p: Panel) {
        var l = prefs.look; let was = l.big; guard l.press(id) else { return }
        let far = prefs.look.reach != l.reach; prefs.look = l; if vr { rescale(Float(l.big / was)) }
        if far { armNow = nil; for q in panels where q.close { shift(q, arm / max(0.1, simd_distance(q.root.position(relativeTo: nil), eye))) } }
        tuneVR(); p.redraw()
    }

    // MARK: ปรับแว่นให้เข้ากับตา
    private var fit: Fit?, lean = 0.0, roll = 0.0, fitNote = "", backNow: Float = 1
    func startFit() {
        setVR(true); guard vr else { return }
        if carrying != nil { drop() }; held = nil; closeMenu(); message = ""; messageUntil = 0
        fit = Fit(prefs.look, now: CACurrentMediaTime(), level: lean); fitNote = ""; tuneVR(); noteFit()
    }
    private func nextFit() {
        guard let e = fit?.next(CACurrentMediaTime()), e != .idle else { return }
        click(true); if e == .done { endFit() } else { tuneVR(); noteFit() }
    }
    private func endFit() {
        guard let f = fit else { return }
        var l = prefs.look; l.lens = f.look.lens; l.lift = f.look.lift; l.bend = f.look.bend; prefs.look = l; fit = nil; tuneVR(); stereo.renderer.setHands(HandArt(), view: .zero, distance: 1); lookDown = 0; dwellFrom = fwd; redraw(.vr)
        say("จำค่าไว้แล้ว เลนส์ \(Fit.mm(f.look.lens)) โค้ง \(Fit.times(f.look.bend))", 6)
    }
    private func noteFit() {
        guard let f = fit else { return }
        let v = f.value + "   จีบหรือกดปุ่มบนแว่นเพื่อไปต่อ"; guard fitNote != f.title + v else { return }
        fitNote = f.title + v; stereo.renderer.setNote(f.title, f.how, v, view: view.bounds.size)
    }
    private func stepFit(_ dt: Float) {
        let e = fit?.feed(roll: roll, pitch: Double(asin(max(-1, min(1, fwd.y)))), now: CACurrentMediaTime(), dt: Double(dt)) ?? Fit.Event.idle
        switch e { case .idle: break; case .changed: tuneVR(); noteFit(); case .next: click(true); tuneVR(); noteFit(); case .done: click(true); endFit() }
    }
    /// ภาพห้องจริงมาจากกล้องตัวเดียว ไม่มีความลึก จึงวางไว้ระยะเดียวกับหน้าต่างที่มองอยู่ ตาจะรวมทั้งห้อง มือ และหน้าต่างเป็นภาพเดียว
    private func followBack(_ dt: Float) {
        var far: Float = 1.1
        if prefs.look.room >= 0.5 { far = Float(prefs.look.room) } else if let a = aim, a.distance.isFinite { far = a.distance } else {
            var best: Float = 0.9
            for p in panels where p.anchor != nil && !p.away { let d = p.root.position(relativeTo: nil) - eye, l = max(0.05, simd_length(d)), c = simd_dot(d / l, fwd); if c > best { best = c; far = l } }
        }
        backNow += (1 / min(4, max(0.5, far)) - backNow) * (1 - exp(-dt * 3))
        let inWorld = world != nil && !outside, back = inWorld ? 0 : backNow, glue: Int32 = inWorld && (wideOn || !realHand) ? 0 : 1
        stereo.renderer.change { $0.back = back; $0.glue = glue }
    }
    /// ส่งตำแหน่งหน้าต่างทุกบานให้ตัววาดสองตา คิดเทียบกับแกนกล้องจริง (รวมการเอียงหัว)
    private func sendPlanes() {
        let b = view.bounds, m = CGPoint(x: b.midX, y: b.midY)
        guard let x = wideOn ? (eye, wideSide) : ray(CGPoint(x: m.x + 100, y: m.y)) else { return }
        let r = simd_normalize(x.1 - fwd * simd_dot(x.1, fwd)), u = simd_cross(r, fwd)
        roll = Double(asin(max(-1, min(1, -r.y))))
        #if !targetEnvironment(simulator)
        if !wideOn { stereo.renderer.shot(stereo.renderer.spin.stamp(simd_quatf(simd_float3x3(r, u, -fwd)))) }
        #endif
        func plane(_ m: simd_float4x4, _ w: Float, _ h: Float, round: Float = 0, solid: Float = 0) -> StereoRenderer.Plane {
            let i = m.inverse
            func d(_ v: V3) -> V3 { let q = i * SIMD4<Float>(v, 0); return V3(q.x, q.y, q.z) }
            let o = i * SIMD4<Float>(eye, 1)
            return .init(origin: SIMD4(o.x, o.y, o.z, w / 2), right: SIMD4(d(r), h / 2), up: SIMD4(d(u), round), forward: SIMD4(d(fwd), solid))
        }
        var list: [StereoRenderer.Plane] = []
        func add(_ m: simd_float4x4, _ w: Float, _ h: Float, round: Float = 0, solid: Float = 0) { list.append(plane(m, w, h, round: round, solid: solid)) }
        for p in panels where p.anchor != nil && p.shown {
            if p.bare { let base = p.frameAt; for x in launcher.planes() { add(base * x.0.transformMatrix(relativeTo: p.body), x.1, x.2) }; continue }
            add(p.frameAt, Float(p.size.width) * Panel.unit, Float(p.size.height) * Panel.unit, round: Float(p.radius) * Panel.unit, solid: p.fade > 0 ? 0 : 1); if p.chrome { add(p.barAt, 0.25, 0.04); add(p.cornerAt, 0.044, 0.044) }
        }
        if cursor.isEnabled, aim == nil, held == nil { add(cursor.transformMatrix(relativeTo: nil), 0.03, 0.03) }
        if let g = panel(.globe) { let c = g.body.convert(position: V3(0, 0.25, 0.06), to: nil); list.append(plane(simd_float4x4(c, facing(c, eye: eye, tilt: 1)), 0.37 * g.scale, 0.37 * g.scale)) } // ใหญ่กว่าลูกโลกนิดหนึ่ง ถ้าเล็กกว่าจะเห็นรอยผ่า
        let floor = world != nil && !outside ? plane(simd_float4x4(V3(eye.x, floorY, eye.z), simd_quatf(angle: -.pi / 2, axis: V3(1, 0, 0))), 80, 80) : nil
        stereo.renderer.setPlanes(list, ground: floor)
        let deep: Int32 = world != nil && !outside || panel(.globe) != nil ? 1 : 0; stereo.renderer.change { $0.scene = deep }
    }
    private func stepVR(_ dt: Float) {
        sendPlanes(); followBack(dt)
        if fit != nil { stepFit(dt); return }
        if abs(roll) < 0.26, abs(fwd.y) < 0.4 { lean += (roll - lean) * Double(min(1, dt / 5)) } // ระดับหัวปกติของคนใส่
        let now = CACurrentMediaTime()
        if !ready, !isDemo, now - vrSince > 4 { ready = true; openMenu() } // กล้องถูกบังก็ยังใช้เมนูได้
        // จ้องค้างเพื่อกด ใช้เมื่อไม่ได้ยกมือ
        let id = aim.flatMap { a in a.spot.map { a.panel.id.uuidString + $0.id } }, s = aim?.spot?.id
        if id != dwellID { dwellID = id; dwellAmount = 0 }
        // หน้าต่างเพิ่งโผล่ตรงที่มองอยู่: ต้องขยับสายตาก่อน 3 องศา ไม่ให้กดเอง
        if let f = dwellFrom, simd_dot(f, fwd) < 0.9986 { dwellFrom = nil }
        let inside = aim.map { a in a.spot?.rect.contains(a.point) ?? false } ?? false
        if prefs.dwell, dwellFrom == nil, inside, carrying == nil, held == nil, let a = aim, let s, s != "scroll", s != "video", s != "web", now - lastHand > 1.5, dwellAmount < 1 {
            dwellAmount += dt / Float(prefs.look.stare) / (a.panel.kind == .keys ? 0.6 : 1)
            if dwellAmount >= 1 { click(true); dwellFrom = fwd; activate(a.panel, s, a.point) }
        }
        dwellDot.isEnabled = dwellAmount > 0.05 && dwellAmount < 1; dwellDot.scale = V3(repeating: max(0.01, dwellAmount))
        // ก้มมองพื้นค้าง 1 วินาที แล้วเงยขึ้น = เปิดเมนูตรงหน้า
        let pitch = asin(max(-1, min(1, fwd.y)))
        if pitch < -0.85 { lookDown += dt; if lookDown > 1, lookDown - dt <= 1 { click(true); say("เงยหน้าขึ้นเพื่อเปิดเมนู", 4) } }
        else if pitch > -0.4 { if lookDown > 1 { openMenu() }; lookDown = 0 }
    }
    /// ปุ่มบนแว่นมักแตะจอให้: กดสิ่งที่มองอยู่ ถ้าไม่ได้มองอะไรให้เปิดเมนู
    @objc private func vrTap() {
        if fit != nil { nextFit(); return }
        if carrying != nil { drop() } else if let a = aim, let s = a.spot { click(true); activate(a.panel, s.id, a.point) } else { openMenu() }
    }

    // MARK: จีบ
    /// จีบสองมือพร้อมกันที่หน้าต่างเดียว = ย่อขยาย
    private var zoomer: (panel: Panel, span: CGFloat, scale: Float)?
    private func handSpan() -> CGFloat? { guard let a = hands[0].state, let b = hands[1].state else { return nil }; return max(20, hypot(a.pinch.x - b.pinch.x, a.pinch.y - b.pinch.y)) }
    private func down(_ i: Int) {
        if fit != nil { nextFit(); return }
        if palm.busy == i || palm.host == i || tips[i].touch.down { return } // กำลังกดปุ่มบนฝ่ามือ หรือนิ้วแตะหน้าต่างอยู่
        if i != active, logic.pinching {
            if let p = carrying ?? held?.panel, p.kind != .keys, !p.bare, let s = handSpan() { dropFingers(); zoomer = (p, s, p.scale); if carrying == nil { eaten = true; endScroll(CACurrentMediaTime()); held = nil }; click(true); return }
            if held != nil || carrying != nil { return }
        }
        active = i; pinchDown()
    }
    private func up(_ i: Int, _ moved: Bool) {
        if fit != nil { return }
        if zoomer != nil { zoomer = nil; if i == active { if carrying != nil, carryHeld { drop() }; held = nil; eaten = false } else if let h = logic.state, carrying != nil { handStart = h.pinch; dirStart = carryDir }; return }
        if i == active { pinchUp(moved) }
    }
    private func stepZoom() {
        guard let z = zoomer else { return }
        guard hands[0].pinching, hands[1].pinching, let s = handSpan() else { zoomer = nil; return }
        z.panel.scale = fair(z.panel, z.scale * Float(s / z.span))
    }
    private func pinchDown() {
        if carrying != nil { drop(); held = nil; return }
        let now = CACurrentMediaTime()
        // แป้นพิมพ์: ใช้ตัวชี้เดียวกับที่เห็นไฮไลต์อยู่ และใช้จุดที่เล็งไว้ก่อนเริ่มจีบ
        let chrome = ["move", "close"].contains(aim?.spot?.id ?? "")
        if let k = keys, !chrome {
            if let f = finger, f.panel === k.panel { press(tips[active].trail.beforePinch() ?? f.point, by: 2, active); held = nil; return }
            if finger == nil, let a = aim, a.panel === k.panel { let w = trail.pick(now).flatMap { target($0.id, $0.p) }, on = w?.panel === k.panel ? w : nil; press(on?.point ?? a.point, by: 2, active, keep: on?.spot?.id); held = nil; return }
        }
        var t = aim
        if finger == nil, aim?.back != true, let w = trail.pick(now), let x = target(w.id, w.p) { t = x }
        // อยู่ใกล้จนมือถึงหน้าต่างจริง: หยิบของใต้นิ้ว
        if let h = logic.state, let n = pick(h.pose.eye, h.pose.dir(h.pinch), slop: 14), n.distance < 0.85, n.spot != nil, n.panel.kind != .keys, abs(n.distance - depth(h)) < 0.22 { t = n }
        dropFinger(active); held = t; scrolling = false; eaten = t?.spot?.id == "web" && web?.halt() == true
        logic.fine = t?.panel.bare == true || ["web", "scroll", "size"].contains(t?.spot?.id ?? "")
        if let h = logic.state { handStart = h.pinch; handDepth = depth(h); lastDrag = h.grip }
        if t?.spot != nil { click(); void = 0 } else { missed(now) }
        if let t, t.spot?.id == "move" { lift(t.panel, byHand: true); held = nil }
    }
    private func pinchDrag() {
        guard let h = logic.state else { return }
        if let c = carrying, carryHeld {
            carryDir = dirStart + SIMD2<Float>(Float((h.pinch.x - handStart.x) / fx), Float((h.pinch.y - handStart.y) / fx)) * 1.3
            let k = depth(h) / max(0.1, handDepth); carryDist = min(4, max(0.4, distStart * pow(k, 1.4))); _ = c; return
        }
        if let g = held {
            if g.panel.bare || g.spot?.id == "web" || g.spot?.id == "scroll" { scroll(g, h.grip, gain: 2 * fx / Pose.k, h.stamp) }
            else if g.spot?.id == "size" { stretch(g, h.grip) }
            else { lift(g.panel, byHand: true); held = nil } // จีบค้างแล้วลาก = ย้ายหน้าต่าง
        }
    }
    private var scrolling = false, eaten = false
    /// ลากเนื้อหา เริ่มนับจากจุดที่เริ่มเลื่อนจริง หน้าจึงไม่กระชากตอนเริ่ม
    private func scroll(_ g: Panel.Hit, _ at: CGPoint, gain: CGFloat, _ time: Double) {
        let inWeb = g.spot?.id == "web", apps = g.panel.bare
        if !scrolling { scrolling = true; lastDrag = at; if apps { launcher.grab() } else if inWeb { web?.grab(at: g.point) } else { script.sync(scriptPos); script.grab() }; return }
        let k = CGFloat(g.distance / g.panel.scale) * 1000 * gain / fx, dx = (at.x - lastDrag.x) * k, dy = (at.y - lastDrag.y) * k; lastDrag = at
        if apps { launcher.drag(-dx, time) } else if inWeb { web?.drag(dy, time) } else { script.drag(-dy, time) }
    }
    /// จับมุมขวาล่างแล้วลาก = ย่อขยาย
    private var stretching: (from: CGPoint, scale: Float)?
    private func stretch(_ g: Panel.Hit, _ at: CGPoint) {
        guard let s = stretching else { stretching = (at, g.panel.scale); return }
        let w = g.panel.size.width, h = g.panel.size.height, l = hypot(w, h), k = CGFloat(g.distance) * 1000 * 1.6 / Pose.k
        let grow = ((at.x - s.from.x) * k * w + (at.y - s.from.y) * k * h) / l, half = l / 2 * CGFloat(s.scale)
        g.panel.scale = fair(g.panel, s.scale * Float((half + grow) / half))
    }
    private func endScroll(_ time: Double) { guard scrolling else { return }; scrolling = false; web?.release(time); script.letGo(time); launcher.release(time) }
    private func pinchUp(_ moved: Bool) {
        stretching = nil
        if carrying != nil, carryHeld { if moved { drop() } else { carryHeld = false; say("เดินไปตรงที่อยากวาง แล้วจีบหรือแตะจออีกครั้งเพื่อปัก", 8) }; held = nil; return }
        let h = held, ate = eaten; held = nil; eaten = false; endScroll(logic.state?.stamp ?? CACurrentMediaTime())
        if !moved, !ate, let h, let s = h.spot { click(true); activate(h.panel, s.id, h.point) }
    }

    // MARK: หยิบและปักหน้าต่าง
    private func lift(_ p: Panel, byHand: Bool) {
        carrying = p; carryHeld = byHand; aim = nil
        let d = p.root.position(relativeTo: nil) - eye, b = basis()
        carryDist = min(4, max(0.4, simd_length(d))); let z = max(0.05, simd_dot(d, b.2)); carryDir = SIMD2(simd_dot(d, b.0) / z, -simd_dot(d, b.1) / z)
        carryDir = simd_clamp(carryDir, SIMD2(repeating: -0.5), SIMD2(repeating: 0.5)); dirStart = carryDir; distStart = carryDist
        if let h = logic.state { handStart = h.pinch; handDepth = depth(h) }
    }
    private func basis() -> (V3, V3, V3) { (axes.right, axes.up, fwd) }
    private func carry(_ p: Panel, _ dt: Float) {
        if !carryHeld { carryDir *= exp(-dt * 4) }
        let b = basis(), dir = simd_normalize(b.2 + b.0 * carryDir.x - b.1 * carryDir.y), to = eye + dir * carryDist, k = 1 - exp(-dt * 14)
        let now = p.root.position(relativeTo: nil), pos = now + (to - now) * k
        p.root.setPosition(pos, relativeTo: nil); p.root.setOrientation(simd_slerp(p.root.orientation(relativeTo: nil), facing(pos, eye: eye), k), relativeTo: nil)
    }
    private func drop() {
        guard let p = carrying else { return }
        carrying = nil; carryHeld = false; click(true); trail.clear()
        let at = p.root.position(relativeTo: nil); pin(p, simd_float4x4(at, p.root.orientation(relativeTo: nil)))
        // วางไว้ใกล้หรือไกล รู้เองจากระยะ
        if !p.bare, p.kind != .keys { p.close = simd_distance(at, eye) < 0.62; p.home = nil; p.stay = !p.close; dress(p) }
        if p.kind == .coach { coach?.moved(CACurrentMediaTime()); redraw(.coach) } else { say("ปักหน้าต่างแล้ว เดินไปไหนก็ยังอยู่ที่เดิม", 4) }
        remember()
    }
    /// ปักไว้กับห้องจริง ARKit จะคอยแก้ตำแหน่งให้ตรงเมื่อรู้จักห้องมากขึ้น
    private func pin(_ p: Panel, _ at: simd_float4x4) {
        var m = at; if !m.ok { let q = eye + fwd * 1.2; m = simd_float4x4(q, facing(q, eye: eye)) } // กันค่าพัง หน้าต่างจะได้ไม่หายไปเฉยๆ
        p.remove(from: view); p.root.transform = .identity
        if wideOn { let a = Entity(); a.transform = Transform(matrix: m); a.addChild(p.root); stand.addChild(a); p.anchor = a } else {
            #if targetEnvironment(simulator)
            let a = AnchorEntity(world: m)
            #else
            let r = ARAnchor(name: "window", transform: m); view.session.add(anchor: r); p.arAnchor = r; let a = AnchorEntity(anchor: r)
            #endif
            a.addChild(p.root); view.scene.addAnchor(a); p.anchor = a
        }
        if !panels.contains(where: { $0 === p }) { panels.append(p) }
    }
    /// ปุ่มขวาของแถบ: อยู่ใกล้ = ส่งกลับไปไกล อยู่ไกล = เรียกเข้ามาแตะ
    private func dress(_ p: Panel) { p.reachIcon = p.close ? "arrow.up.forward" : poking ? "hand.tap.fill" : "" }
    private func pin(_ p: Panel, at pos: V3, tilt: Float = 0.7) { pin(p, simd_float4x4(pos, facing(pos, eye: eye, tilt: tilt))) }
    private func close(_ p: Panel) {
        if resume === p { resume = nil }
        if p.kind == .script { playing = false; scriptText = nil }
        if p.kind == .coach { coach = nil; prefs.coached = true }
        if p.kind == .web { if live { live = false; stage.dot.isHidden = true }; web?.close(); web = nil; closeKeys() }
        if p.kind == .keys { keys = nil; panel(.web)?.chrome = true }
        if carrying === p { carrying = nil }
        for i in 0..<2 where tips[i].panel === p { dropFinger(i) }; if held?.panel === p { held = nil }; if aim?.panel === p { aim = nil }; if zoomer?.panel === p { zoomer = nil }
        p.remove(from: view); panels.removeAll { $0 === p }; trail.clear(); if !p.bare, p.kind != .keys { remember() }
    }
    private func panel(_ k: Kind) -> Panel? { panels.first { $0.kind == k } }
    private func redraw(_ k: Kind) { panel(k)?.redraw() }
    /// tan ของครึ่งมุมมองแนวนอนของจอ
    private var halfWidth: Float { Float(view.bounds.width / 2 / fx) }

    // MARK: หน้าแอป
    var menuOpen: Bool { launcher.isOpen }
    func toggleMenu() { menuOpen ? dismissMenu() : openMenu() }
    func closeMenu() { launcher.close() }
    func openMenu() {
        if carrying != nil { drop() }
        dwellFrom = fwd; hudHidden = true // แถบปุ่มจะได้ไม่บัง แตะที่ว่างเพื่อเรียกกลับ
        let y = heading, d: Float = vr ? 0.8 : max(0.92, 0.36 / max(0.1, halfWidth)), pitch = max(-0.5, min(0.35, asin(fwd.y)))
        if keys != nil { let r = resume; resume = nil; closeKeys(); resume = r }
        if let p = panels.first(where: { $0.close }) { resume = p; send(p) } // บานที่ใกล้มือหลีกทางให้ก่อน
        launcher.earlier = previous.count; launcher.panel.scale = poking ? arm / d * 1.06 : 1; launcher.open()
        pin(launcher.panel, at: poking ? within(y, pitch) : V3(eye.x + sin(y) * d, eye.y + tan(pitch) * d - 0.01, eye.z - cos(y) * d), tilt: 1)
    }
    /// ปิดหน้าแอปโดยไม่ได้เปิดอะไร บานเดิมกลับมาใกล้มือ
    private func dismissMenu() { closeMenu(); comeBack() }
    private func launch(_ a: AppItem) {
        let from = launcher.spotPosition(a.id); closeMenu()
        switch a.go {
        case .kind(.vr): toggleVR()
        case .kind(let k): open(k, a, from: from)
        case .site(let u):
            if let p = panel(.web) { show(p, heading, from: from); p.splash(a, launcher.logos[a.id]) } else { open(.web, a, from: from) }
            web?.go(u)
        }
    }
    /// เรียกหน้าต่างทุกบานมาเรียงโค้งตรงหน้า
    private func gather(quiet: Bool = false) {
        let list = panels.filter { !$0.bare && $0.kind != .keys }
        guard !list.isEmpty else { if !quiet { say("ยังไม่มีหน้าต่างเปิดอยู่", 3) }; return }
        closeMenu(); resume = nil; for p in list where p.close { p.close = false; p.scale = p.home?.scale ?? p.scale * 1.15 / arm; p.home = nil; dress(p) }
        let total = list.reduce(Float(0)) { $0 + Float($1.size.width) * $1.scale }, d = max(1.15, total * Panel.unit / 2.4); var a = heading - total * Panel.unit / d / 2
        for p in list { let w = Float(p.size.width) * p.scale * Panel.unit / d + 0.05; a += w / 2; p.rewind(); pin(p, at: V3(eye.x + sin(a) * d, eye.y - 0.02, eye.z - cos(a) * d)); a += w / 2 }
        if !quiet { say("เรียงหน้าต่างไว้ตรงหน้าแล้ว", 3) }
    }
    /// ทำห้องจริงให้มืดลง หน้าต่างกับมือจะเด่นขึ้น เป็นแผ่นดำโปร่งอยู่หลังทุกอย่าง
    private var shade: ModelEntity?, shadeAt = -1.0
    private func stepShade() {
        let want = world != nil && !outside || wideOn ? 0 : prefs.dim // กล้องอัลตร้าไวด์ลดแสงในตัววาดเอง
        if want != shadeAt {
            shadeAt = want
            if shade == nil { let e = ModelEntity(mesh: .generatePlane(width: 30, height: 30), materials: []); stand.addChild(e); shade = e }
            shade?.model?.materials = [Kit.flat(.black, Float(want))]; shade?.isEnabled = want > 0.01
        }
        guard let e = shade, e.isEnabled else { return }
        let p = eye + fwd * 5.5; e.setPosition(p, relativeTo: nil); e.setOrientation(facing(p, eye: eye, tilt: 1), relativeTo: nil)
    }
    static func time() -> String { let f = DateFormatter(); f.locale = Locale(identifier: "th_TH"); f.dateFormat = "HH:mm"; return f.string(from: Date()) }
    static func day() -> String { let f = DateFormatter(); f.locale = Locale(identifier: "th_TH"); f.dateFormat = "EEEEที่ d MMMM"; return f.string(from: Date()) }

    // MARK: เปิดแอป
    func open(_ k: Kind, _ item: AppItem? = nil, from: V3? = nil) {
        if k == .media { closeMenu(); wantPicker = true; say("เลือกรูปหรือวิดีโอบนจอมือถือ", 6); return }
        let dir = heading; closeMenu()
        if let old = panel(k) { close(old) }
        let p = Panel(kind: k, size: k.size) { [weak self] b in self?.draw(b, k) }
        if k == .globe { addGlobe(p) }
        if k == .web { openWeb(p) }
        show(p, dir, from: from); if let item { p.splash(item, launcher.logos[item.id]) }; if k == .script { layoutScript() }
        if k == .weather, weather == nil { Task { weather = await Weather.load(); redraw(.weather) } }
    }
    private func show(_ p: Panel, _ dir: Float, from: V3? = nil) {
        let pitch = tan(max(-0.35, min(0.3, asin(fwd.y)))), seen = vr || stage.bounds.width < 10 ? 0.75 : Float(stage.bounds.height / stage.bounds.width)
        // ไกลพอให้เห็นเต็มบานทั้งกว้างและสูง
        let k = bigger; p.scale = k; p.stay = false; p.home = nil; p.close = poking && Engine.handy.contains(p.kind); resume = nil
        let d = min(2.2, max(1.05, Float(p.size.width) * k * Panel.unit * 0.58 / max(0.1, halfWidth), Float(p.size.height + 76) * k * Panel.unit * 0.55 / max(0.1, halfWidth * seen)))
        let at = V3(eye.x + sin(dir) * d, eye.y + pitch * d + 0.024, eye.z - cos(dir) * d)
        if p.close {
            for q in panels where q.close && q !== p && q.kind != .keys { send(q) }
            p.home = (simd_float4x4(at, facing(at, eye: eye)), k); p.scale = k * arm / d; pin(p, at: within(dir, atan(pitch)), tilt: 1)
            if prefs.touchTold < 3 { prefs.touchTold += 1; say("ยื่นนิ้วชี้ไปแตะหน้าต่างได้เลย ลากเพื่อเลื่อน", 7) }
        } else { pin(p, at: at) }
        dress(p); if let from { p.fly(from: p.root.convert(position: from, from: nil)) }
        remember()
    }
    private func addGlobe(_ p: Panel) {
        guard let cg = WorldScene.image("earth", "jpg"), let t = Kit.texture(cg) else { return }
        var m = PhysicallyBasedMaterial(); m.baseColor = .init(tint: .white, texture: .init(t)); m.roughness = 0.75; m.metallic = 0.0
        m.emissiveColor = .init(color: .black, texture: .init(t)); m.emissiveIntensity = 0.35 // สีถูกบวกกับภาพ ไม่ใช่คูณ ถ้าใส่ขาวทั้งลูกจะซีด
        let s = ModelEntity(mesh: .generateSphere(radius: 0.17), materials: [m]); s.position = V3(0, 0.25, 0); s.orientation = simd_quatf(angle: -1.75, axis: V3(0, 1, 0))
        p.body.addChild(s); p.tick = { dt in s.orientation = simd_quatf(angle: dt * 0.22, axis: V3(0, 1, 0)) * s.orientation }
    }
    func add(image: UIImage) {
        let r = min(1.6, max(0.55, image.size.width / max(1, image.size.height))), w: CGFloat = r >= 1 ? 640 : 460, h = 84 + (w - 40) / r + 20
        let p = Panel(kind: .photo, size: CGSize(width: w, height: h)) { b in b.header("รูปภาพ", Kind.photo.icon, Kind.photo.tint); b.image(image, in: CGRect(x: 20, y: 84, width: w - 40, height: h - 104), radius: 24) }
        show(p, heading); say("จีบที่ปุ่ม \"ย้าย\" เพื่อเอาไปแขวนตรงไหนก็ได้", 6)
    }
    func add(video: URL) {
        let player = AVPlayer(url: video), w: CGFloat = 720, h = 84 + (w - 40) * 9 / 16 + 20
        player.actionAtItemEnd = .none
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { _ in player.seek(to: .zero); player.play() }
        let p = Panel(kind: .video, size: CGSize(width: w, height: h)) { b in b.header("วิดีโอ", Kind.video.icon, Kind.video.tint); b.fill(CGRect(x: 20, y: 84, width: w - 40, height: h - 104), 24, .black); b.spot("video", CGRect(x: 20, y: 84, width: w - 40, height: h - 104), 24) }
        let s = ModelEntity(mesh: .generatePlane(width: Float(w - 40) * Panel.unit, height: Float(h - 104) * Panel.unit, cornerRadius: 0.024), materials: [VideoMaterial(avPlayer: player)])
        s.position = p.local(CGPoint(x: w / 2, y: 84 + (h - 104) / 2), z: 0.0015); p.body.addChild(s); players[p.id] = player
        show(p, heading); player.play(); say("จีบที่ภาพเพื่อหยุดหรือเล่นต่อ", 5)
    }
    private var players: [UUID: AVPlayer] = [:]

    // MARK: เว็บ
    private func openWeb(_ p: Panel) {
        let w = WebWindow(); web = w
        w.say = { [weak self] in self?.say($0) }
        w.changed = { [weak p] in p?.redraw() }
        w.wantsTyping = { [weak self, weak w] f in guard let self, let w else { return }; if w.atHome { openKeys(.address) } else if let f { openKeys(.field(secret: f.secret), text: f.text) } else { typeOnPhone() } }
        w.screen.position = p.local(CGPoint(x: WebWindow.box.midX, y: WebWindow.box.midY), z: 0.0015); p.body.addChild(w.screen)
        parkWeb()
    }
    /// เว็บจริงซ่อนอยู่ใต้ภาพ AR ต้องอยู่ในหน้าจอเพื่อให้ระบบวาดต่อ
    func parkWeb() { guard let w = web else { return }; w.web.frame = CGRect(origin: .zero, size: WebWindow.pageSize); stage.insertSubview(w.web, at: 0); w.wake(4) }
    /// พิมพ์หรือล็อกอินบนจอมือถือด้วยคีย์บอร์ดจริง แล้วค่อยกลับมาดูในแว่น
    private func typeOnPhone() { if vr { say("ช่องนี้ต้องพิมพ์ ออกจากโหมด VR ก่อน แล้วพิมพ์บนจอมือถือ") } else if web != nil { wantTyping = true } }

    // MARK: กดปุ่ม
    private func activate(_ p: Panel, _ id: String, _ at: CGPoint) {
        if id.hasPrefix("app:") { if let a = AppItem.find(String(id.dropFirst(4))) { launch(a) }; return }
        switch id {
        case "close": players[p.id]?.pause(); players[p.id] = nil; close(p)
        case "flip": let at = p.root.position(relativeTo: nil); p.rewind(); pin(p, at: at)
        case "move": lift(p, byHand: false); say("เดินไปตรงที่อยากวาง แล้วจีบหรือแตะจออีกครั้งเพื่อปัก", 8)
        case "appsclose": dismissMenu()
        case "reach": if p.close { p.stay = true; send(p) } else { p.stay = false; bring(p) }
        case "touch": prefs.touch.toggle(); armNow = nil; panels.forEach { dress($0) }; prefs.touch ? bring(p) : panels.filter { $0.close }.forEach { send($0) }; p.redraw(); say(prefs.touch ? "หน้าต่างจะเปิดในระยะเอื้อม แตะด้วยนิ้วได้เลย" : "หน้าต่างจะเปิดไกลตัว ใช้เล็งแล้วจีบ", 4)
        case "solid": prefs.look.solid.toggle(); p.redraw()
        case "follow": prefs.look.follow.toggle(); armNow = nil; p.redraw()
        case "roomdim": prefs.dim = prefs.dim < 0.1 ? 0.3 : prefs.dim < 0.5 ? 0.6 : 0; if vr { tuneVR() }; p.redraw()
        case "aimmode": prefs.gaze.toggle(); p.redraw(); say(prefs.gaze ? "เล็งด้วยการมอง แล้วจีบ" : "เล็งด้วยมือ แล้วจีบ", 3)
        case "worldlist": open(.worlds)
        case "size": say("จีบค้างที่มุมแล้วลากเพื่อย่อขยาย", 3)
        case "web": web?.tap(at)
        case "webback": web?.back()
        case "webnext": web?.forward()
        case "webload": web?.reload()
        case "webhome": web?.home()
        case "webaddr": openKeys(.address)
        case "webtype": typeOnPhone()
        case "video": if let v = players[p.id] { v.rate > 0 ? v.pause() : v.play() }
        case "play", "scroll": playing.toggle(); if playing, scriptPos > scriptH - 120 { scriptPos = -40 }; p.redraw()
        case "again": script.stop(); scriptPos = -40
        case "slow": prefs.speed -= 3; p.redraw()
        case "fast": prefs.speed += 3; p.redraw()
        case "edit": playing = false; p.redraw(); wantEditor = true
        case "run": if timerRun { timerAcc += CACurrentMediaTime() - timerStart } else { timerStart = CACurrentMediaTime() }; timerRun.toggle(); p.redraw()
        case "zero": timerRun = false; timerAcc = 0; p.redraw()
        case "gaze": prefs.gaze.toggle(); p.redraw()
        case "hands": swapHands(); p.redraw()
        case "occlusion": prefs.occlusion.toggle(); run(reset: false); p.redraw()
        case "sens": prefs.sens = prefs.sens < 0.9 ? 1 : prefs.sens < 1.1 ? 1.2 : 0.85; p.redraw()
        case "stride": prefs.stride = prefs.stride >= 4 ? 1 : prefs.stride * 2; p.redraw()
        case "vrpage": open(.vr)
        case "vr": toggleVR()
        case "fit": startFit()
        case "grab": let old = prefs.look; prefs.look = Fit.Look(); if vr { rescale(Float(prefs.look.big / old.big)); if old.wide != prefs.look.wide { swapEye() } }; tuneVR(); p.redraw(); say("กลับไปใช้ค่าของ Homido Grab ทุกค่าแล้ว", 3)
        case "tab0", "tab1", "tab2", "tab3": vrTab = Int(id.suffix(1)) ?? 0; p.redraw()
        case "wide": prefs.look.wide.toggle(); if vr { swapEye() }; p.redraw()
        case "turn": prefs.look.turn.toggle(); tuneVR(); p.redraw()
        case "dwell": prefs.dwell.toggle(); p.redraw()
        case "depth": prefs.look.deep.toggle(); tuneVR(); p.redraw()
        case "center": openMenu()
        case "coach": startCoach()
        case "coachskip": coach?.skip(CACurrentMediaTime()); p.redraw()
        case "coachend": prefs.coached = true; close(p); openMenu()
        case "bubble": coach?.popped(CACurrentMediaTime(), finger: byFinger); p.flash("bubble"); p.redraw()
        case "reopen": reopen()
        case "newroom": say("กำลังเริ่มห้องใหม่ ขยับมือถือช้าๆ", 6); restartRoom()
        case "safe": prefs.safe = prefs.safe >= 4 ? 1 : prefs.safe * 2; p.redraw()
        default: if p.kind == .keys { key(id); return }
            if p.kind == .vr { turnKnob(id, p); return }
            if id.hasPrefix("world"), let i = Int(id.dropFirst(5)) { enter(i) }
        }
    }

    // MARK: บรรยากาศ
    private var worldToken = 0
    func enter(_ i: Int) {
        worldToken += 1; let token = worldToken
        guard i >= 0 else { leaveWorld(); return }
        say("กำลังเปิดฉาก", 10)
        Task {
            let raw = await WorldRaw.load(i)
            guard token == worldToken else { return } // ผู้ใช้เปลี่ยนใจไปฉากอื่นแล้ว
            guard let raw, let w = WorldScene(raw: raw, eye: eye, yaw: heading, floorY: floorY) else { leaveWorld(); say("เปิดฉากนี้ไม่ได้ ลองใหม่อีกครั้ง"); return }
            world?.root.removeFromParent(); stand.addChild(w.root)
            world = w; worldIndex = i; outside = false; worldStart = eye
            setBackground(UIColor(hex: WorldScene.all[i].fog)); redraw(.worlds)
            say("เดินได้จริงในระยะ \(Int(prefs.safe)) เมตร ถ้าออกนอกระยะจะเห็นห้องจริง", 7)
        }
    }
    private func leaveWorld() {
        world?.root.removeFromParent(); world = nil; worldIndex = -1; outside = false
        setBackground(nil); redraw(.worlds)
    }
    private var worldStart = V3.zero
    /// เครื่องตัดรูปมือจริงมาวางหน้าหน้าต่างได้ไหม ถ้าไม่ได้จะวาดมือเสมือนแทน
    private var realHand: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return prefs.occlusion && ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth)
        #endif
    }
    private func setBackground(_ c: UIColor?) {
        if wideOn { easel?.backdrop(c); return } // ห้องจริงจากกล้องอัลตร้าไวด์ ตัววาดสองตาใส่ข้างหลังให้เอง
        #if targetEnvironment(simulator)
        view.environment.background = .color(c ?? UIColor(hex: 0x6E6A78))
        #else
        // ฉากเสมือนบังภาพกล้องไว้หมดอยู่แล้ว เหลือให้เห็นเฉพาะตรงที่ระบบตัดเป็นรูปมือ จึงเห็นมือจริงอยู่ในฉาก
        view.environment.background = .cameraFeed()
        #endif
    }
    private func stepWorld(_ dt: Float) {
        guard let w = world else { return }
        w.update(eye: eye, stride: Float(prefs.stride), dt: dt)
        let r = simd_length(V3(eye.x - worldStart.x, 0, eye.z - worldStart.z)), far = r > Float(prefs.safe) + (outside ? -0.25 : 0)
        if far != outside {
            outside = far; w.root.isEnabled = !far; setBackground(far ? nil : UIColor(hex: WorldScene.all[w.index].fog))
            say(far ? "ออกนอกพื้นที่ปลอดภัย มองทางแล้วเดินกลับมา" : "กลับเข้าบรรยากาศแล้ว", far ? 60 : 3)
        }
    }

    // MARK: บทพูด
    private var script = Glide()
    func scriptChanged() { script.stop(); scriptPos = -40; playing = false; layoutScript(); redraw(.script) }
    private let scriptBox = CGRect(x: 30, y: 84, width: 580, height: 264)
    private func layoutScript() {
        guard let p = panel(.script) else { return }
        scriptText?.removeFromParent()
        let s = prefs.script.trimmingCharacters(in: .whitespacesAndNewlines), text = s.isEmpty ? "ยังไม่มีบท แตะ \"แก้บท\" เพื่อพิมพ์" : s
        let st = NSMutableParagraphStyle(); st.lineHeightMultiple = 1.12; st.lineBreakStrategy = .standard
        let a = NSAttributedString(string: text, attributes: [.font: Board.font(33, .medium), .foregroundColor: UIColor.white, .paragraphStyle: st])
        let h = min(6400, ceil(a.boundingRect(with: CGSize(width: scriptBox.width, height: 100_000), options: [.usesLineFragmentOrigin], context: nil).height) + 8)
        scriptH = h
        guard let (cg, _) = Board.render(size: CGSize(width: scriptBox.width, height: h), scale: min(2.2, 8000 / h), radius: 0, baked: false, rim: false, { _ in a.draw(with: CGRect(x: 0, y: 0, width: self.scriptBox.width, height: h), options: [.usesLineFragmentOrigin], context: nil) }), let t = Kit.texture(cg) else { return }
        scriptTex = t
        let e = ModelEntity(mesh: .generatePlane(width: Float(scriptBox.width) * Panel.unit, height: Float(scriptBox.height) * Panel.unit), materials: [])
        e.position = p.local(CGPoint(x: scriptBox.midX, y: scriptBox.midY), z: 0.0035); p.body.addChild(e); scriptText = e; scrollScript(0)
    }
    private var scriptDrawn: CGFloat = .nan
    private func scrollScript(_ dt: Float) {
        guard let e = scriptText, let t = scriptTex else { return }
        if script.moving { script.step(CGFloat(dt), -40, max(-40, scriptH - 80)); scriptPos = script.pos }
        else if playing { scriptPos += CGFloat(prefs.speed) * 44 / 60 * CGFloat(dt); if scriptPos > scriptH - 90 { playing = false; redraw(.script) } }
        scriptPos = min(max(-60, scriptPos), max(-40, scriptH - 80))
        if dt > 0, scriptPos == scriptDrawn { return }; scriptDrawn = scriptPos
        e.model?.materials = [kit.scroll(t, start: Float(scriptPos / scriptH), span: Float(scriptBox.height / scriptH))]
    }
    private var timerDigits: ModelEntity?
    private var timerText: String { let t = timerAcc + (timerRun ? CACurrentMediaTime() - timerStart : 0); return String(format: "%02d:%02d.%d", Int(t) / 60, Int(t) % 60, Int(t * 10) % 10) }
    private var timerLast = 0.0
    private func timerTick(_ p: Panel) { let n = CACurrentMediaTime(); if n - timerLast > 0.1 { timerLast = n; p.redraw() } }

    // MARK: แตะจอมือถือ
    @objc private func tap(_ g: UITapGestureRecognizer) {
        if carrying != nil { drop(); return }
        guard let r = ray(g.location(in: view)) else { return }
        if let h = pick(r.0, r.1, slop: 14) { if let s = h.spot { click(true); activate(h.panel, s.id, h.point) } } else { hudHidden.toggle() }
    }
    private var panGrab = false
    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let at = g.location(in: view)
        switch g.state {
        case .began:
            guard let r = ray(at), let h = pick(r.0, r.1, slop: 14) else { return }
            if h.panel.bare || h.spot?.id == "scroll" || h.spot?.id == "web" { held = h; scrolling = false; _ = web?.halt() } else { lift(h.panel, byHand: true); handStart = at; dirStart = carryDir; panGrab = true }
        case .changed:
            if panGrab { carryDir = dirStart + SIMD2<Float>(Float((at.x - handStart.x) / fx), Float((at.y - handStart.y) / fx)) }
            else if let h = held, h.panel.bare || h.spot?.id == "web" || h.spot?.id == "scroll" { scroll(h, at, gain: 1, CACurrentMediaTime()) }
        default:
            if panGrab { panGrab = false; drop() }; held = nil; endScroll(CACurrentMediaTime())
        }
    }
    private var sized: Panel?, sizeStart: Float = 1
    @objc private func resize(_ g: UIPinchGestureRecognizer) {
        if g.state == .began, let r = ray(g.location(in: view)), let h = pick(r.0, r.1, slop: 40), !h.panel.bare { sized = h.panel; sizeStart = h.panel.scale }
        if let p = sized { p.scale = fair(p, sizeStart * Float(g.scale)) }
        if g.state == .ended || g.state == .cancelled { sized = nil }
    }

    // MARK: วาดหน้าต่าง
    private let dim = UIColor(white: 1, alpha: 0.72)
    private func draw(_ b: Board, _ k: Kind) {
        if k != .web { b.header(k.title, k.icon, k.tint) }
        switch k {
        case .script:
            b.spot("scroll", CGRect(x: 20, y: 78, width: 600, height: 276), 24)
            b.button("play", CGRect(x: 24, y: 368, width: 130, height: 50), title: playing ? "หยุด" : "เล่น", icon: playing ? "pause.fill" : "play.fill", prominent: true)
            b.button("again", CGRect(x: 166, y: 368, width: 50, height: 50), icon: "arrow.counterclockwise")
            b.button("slow", CGRect(x: 240, y: 368, width: 50, height: 50), icon: "minus")
            b.text("\(Int(prefs.speed)) บรรทัด/นาที", CGRect(x: 294, y: 368, width: 146, height: 50), size: 17, weight: .medium, color: dim, align: .center)
            b.button("fast", CGRect(x: 444, y: 368, width: 50, height: 50), icon: "plus")
            b.button("edit", CGRect(x: 512, y: 368, width: 104, height: 50), title: "แก้บท", size: 17)
        case .worlds:
            let w: CGFloat = 189, h: CGFloat = 146
            for i in -1..<4 {
                let n = i + 1, r = CGRect(x: 24 + CGFloat(n % 3) * (w + 12.5), y: 88 + CGFloat(n / 3) * (h + 14), width: w, height: h)
                if i < 0 { b.fill(r, 26, UIColor(white: 1, alpha: 0.13)); b.symbol("camera.viewfinder", center: CGPoint(x: r.midX, y: r.midY - 16), size: 38) }
                else {
                    let c = WorldScene.all[i]; b.gradient(CGRect(x: r.minX, y: r.minY, width: w, height: h), 26, c.colors.map { UIColor(hex: $0) } + [UIColor(hex: c.ground)], from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 0.95))
                    if let s = WorldScene.thumb(i) { b.image(s, in: r, radius: 26) }
                }
                b.gradient(CGRect(x: r.minX, y: r.midY, width: w, height: h / 2), 26, [UIColor(white: 0, alpha: 0), UIColor(white: 0, alpha: 0.55)])
                b.text(i < 0 ? "ห้องจริง" : WorldScene.all[i].name, CGRect(x: r.minX + 16, y: r.maxY - 40, width: w - 28, height: 30), size: 18, weight: .semibold)
                if i == worldIndex { b.stroke(r.insetBy(dx: 2, dy: 2), 24, .white, 4); b.symbol("checkmark.circle.fill", center: CGPoint(x: r.maxX - 24, y: r.minY + 24), size: 24) } else { b.rim(r, 26, strength: 0.6) }
                b.spot("world\(i)", r, 26)
            }
        case .web:
            let r = WebWindow.box, y: CGFloat = 505, h: CGFloat = 44
            b.fill(r, 22, UIColor(white: 0, alpha: 0.35)); b.text("กำลังโหลด", r, size: 20, color: dim, align: .center); b.spot("web", r, 22)
            for (i, x) in [("webback", "chevron.left"), ("webnext", "chevron.right"), ("webload", web?.web.isLoading == true ? "ellipsis" : "arrow.clockwise")].enumerated() { b.button(x.0, CGRect(x: 14 + CGFloat(i) * 58, y: y, width: 50, height: h), icon: x.1, size: 17) }
            b.button("webaddr", CGRect(x: 192, y: y, width: 454, height: h), title: String((web?.address ?? "").prefix(34)), icon: web?.atHome == false ? "lock.fill" : "magnifyingglass", size: 16)
            b.button("webhome", CGRect(x: 656, y: y, width: 50, height: h), icon: "house.fill", size: 17)
            b.button("webtype", CGRect(x: 716, y: y, width: 130, height: h), title: "พิมพ์ที่จอ", icon: "keyboard", size: 16)
        case .clock:
            b.text(Engine.time(), CGRect(x: 0, y: 74, width: 440, height: 124), size: 112, weight: .semibold, align: .center, mono: true)
            b.text(Engine.day(), CGRect(x: 0, y: 204, width: 440, height: 34), size: 22, weight: .medium, color: dim, align: .center)
        case .timer:
            b.text(timerText, CGRect(x: 0, y: 84, width: 440, height: 116), size: 88, weight: .semibold, align: .center, mono: true)
            b.button("run", CGRect(x: 84, y: 228, width: 150, height: 60), title: timerRun ? "หยุด" : "เริ่ม", icon: timerRun ? "pause.fill" : "play.fill", size: 20, prominent: true)
            b.button("zero", CGRect(x: 248, y: 228, width: 110, height: 60), title: "ตั้งใหม่", size: 19)
        case .weather:
            guard let w = weather else { b.text("กำลังโหลดอากาศจริง ถ้าไม่ขึ้นให้เช็กเน็ต", CGRect(x: 0, y: 90, width: 540, height: 240), size: 20, color: dim, align: .center); return }
            b.symbol(Weather.icon(w.code, night: Weather.dark(Calendar.current.component(.hour, from: Date()))), center: CGPoint(x: 100, y: 156), size: 78, multicolor: true)
            b.text("\(Int(w.temp.rounded()))°", CGRect(x: 178, y: 92, width: 190, height: 110), size: 98, weight: .medium)
            b.text("กรุงเทพฯ", CGRect(x: 356, y: 100, width: 164, height: 28), size: 20, weight: .semibold)
            b.text(Weather.text(w.code), CGRect(x: 356, y: 130, width: 172, height: 26), size: 17, color: dim)
            b.text("สูง \(Int(w.high.rounded()))°  ต่ำ \(Int(w.low.rounded()))°", CGRect(x: 356, y: 160, width: 172, height: 26), size: 17, color: dim)
            b.fill(CGRect(x: 24, y: 232, width: 492, height: 130), 26, UIColor(white: 1, alpha: 0.10))
            for (i, h) in w.hours.enumerated() {
                let x = 24 + CGFloat(i) * 98.4
                b.text(h.0, CGRect(x: x, y: 244, width: 98, height: 24), size: 15, color: dim, align: .center)
                b.symbol(Weather.icon(h.2, night: Weather.dark(Int(h.0.prefix(2)) ?? 12)), center: CGPoint(x: x + 49, y: 292), size: 26, multicolor: true)
                b.text("\(Int(h.1.rounded()))°", CGRect(x: x, y: 318, width: 98, height: 30), size: 20, weight: .semibold, align: .center)
            }
        case .settings:
            let on = "เปิด", off = "ปิด"
            let rows: [(String, String, String, String)] = [
                ("gaze", "eye.fill", "เลือกด้วย", prefs.gaze ? "มองแล้วจีบ" : "ชี้ด้วยมือ"), ("hands", "hand.raised.fill", "ตัวจับมือ", handSystem), ("sens", "hand.pinch.fill", "ความไวจีบ", prefs.sens < 0.9 ? "น้อย" : prefs.sens > 1.1 ? "มาก" : "ปกติ"),
                ("occlusion", "person.and.background.dotted", "มือบังหน้าต่าง", prefs.occlusion ? on : off), ("stride", "figure.walk", "ก้าวในบรรยากาศ", "×\(Int(prefs.stride))"), ("safe", "shield.lefthalf.filled", "พื้นที่ปลอดภัย", "\(Int(prefs.safe)) เมตร")]
            for (i, r) in rows.enumerated() {
                let c = CGRect(x: 24 + CGFloat(i % 3) * 201.5, y: 88 + CGFloat(i / 3) * 150, width: 189, height: 138)
                b.fill(c, 26, UIColor(white: 1, alpha: 0.13)); b.rim(c, 26, strength: 0.45)
                b.symbol(r.1, center: CGPoint(x: c.minX + 34, y: c.minY + 36), size: 25)
                b.text(r.2, CGRect(x: c.minX + 18, y: c.minY + 64, width: 160, height: 26), size: 16, color: dim)
                b.text(r.3, CGRect(x: c.minX + 18, y: c.minY + 90, width: 160, height: 32), size: 21, weight: .semibold); b.spot(r.0, c, 26)
            }
            for (i, x) in [("touch", prefs.touch ? "แตะด้วยนิ้ว เปิด" : "แตะด้วยนิ้ว ปิด", "hand.tap.fill"), ("vrpage", "แว่น VR", "eyeglasses"), ("coach", "ฝึกใช้มือ", "hand.point.up.left.fill"), ("newroom", "เริ่มห้องใหม่", "arrow.triangle.2.circlepath")].enumerated() { b.button(x.0, CGRect(x: 24 + CGFloat(i % 2) * 302, y: 392 + CGFloat(i / 2) * 60, width: 290, height: 50), title: x.1, icon: x.2, size: 18, on: i == 0 && prefs.touch) }
            b.text(health, CGRect(x: 24, y: 510, width: 592, height: 26), size: 17, weight: .semibold, align: .center)
            b.text("ภาพ \(Int(fps.rounded()))/วิ · " + (prefs.hands ? "จับมือ \(Int(handRate.rounded()))/วิ (\(Int(handMs)) ms)" + (strangers > 0 ? " · ข้ามมือคนอื่น \(strangers)" : "") : "ระบบมือปิด") + (web.map { $0.rate > 0 ? " · เว็บ \(Int($0.rate.rounded()))/วิ (\(Int($0.cost)) ms)" : "" } ?? ""), CGRect(x: 24, y: 536, width: 592, height: 24), size: 14, color: dim, align: .center)
        case .coach: coach?.draw(b, beat: coachBeat, stuck: coach?.stuck(CACurrentMediaTime()) ?? false)
        case .vr:
            let l = prefs.look, soft = UIColor(white: 1, alpha: 0.12)
            for (i, t) in Fit.Look.tabs.enumerated() { b.button("tab\(i)", CGRect(x: 24 + CGFloat(i) * 150.5, y: 82, width: 140.5, height: 44), title: t, size: 18, on: i == vrTab) }
            for (i, k) in Fit.Look.knobs[vrTab].enumerated() {
                let r = CGRect(x: 24 + CGFloat(i % 2) * 302, y: 138 + CGFloat(i / 2) * 92, width: 290, height: 84)
                b.fill(r, 22, soft); b.rim(r, 22, strength: 0.4)
                b.text(k.name, CGRect(x: r.minX, y: r.minY + 3, width: r.width, height: 26), size: 17, color: dim, align: .center)
                b.button(k.id + "-", CGRect(x: r.minX + 10, y: r.minY + 28, width: 64, height: 48), icon: "minus", size: 20)
                b.text(k.show(l[keyPath: k.path]), CGRect(x: r.minX + 76, y: r.minY + 28, width: 138, height: 48), size: 20, weight: .semibold, align: .center)
                b.button(k.id + "+", CGRect(x: r.maxX - 74, y: r.minY + 28, width: 64, height: 48), icon: "plus", size: 20)
            }
            let flips: [[(String, String, Bool)]] = [[("fit", "ปรับด้วยการเอียงหัว", false), ("grab", "ใช้ค่าเริ่มต้นทั้งหมด", false)],
                [("wide", l.wide ? "กล้อง อัลตร้าไวด์" : "กล้อง ปกติ (เดินได้)", l.wide), ("turn", l.turn ? "หมุนภาพตามหัว เปิด" : "หมุนภาพตามหัว ปิด", l.turn)],
                [("depth", l.deep ? "ภาพมีมิติ เปิด" : "ภาพมีมิติ ปิด", l.deep), ("dwell", prefs.dwell ? "จ้องเพื่อกด เปิด" : "จ้องเพื่อกด ปิด", prefs.dwell)],
                [("touch", prefs.touch ? "แตะด้วยนิ้ว เปิด" : "แตะด้วยนิ้ว ปิด", prefs.touch), ("solid", l.solid ? "มือจริงมีมิติ เปิด" : "มือจริงมีมิติ ปิด", l.solid), ("follow", l.follow ? "ปรับระยะตามแขน เปิด" : "ปรับระยะตามแขน ปิด", l.follow)]]
            let low = (flips[vrTab].count - 1) / 2
            for (i, f) in flips[vrTab].enumerated() { b.button(f.0, CGRect(x: 24 + CGFloat(i % 2) * 302, y: 416 - CGFloat(low - i / 2) * 56, width: 290, height: 46), title: f.1, size: 17, on: f.2) }
            if vrTab == 3 { b.text("ชี้นิ้วไปที่หน้าต่างไกลค้างไว้ หน้าต่างจะลอยเข้ามาให้แตะ", CGRect(x: 24, y: 246, width: 592, height: 30), size: 17, color: dim, align: .center) }
            b.button("vr", CGRect(x: 24, y: 472, width: 592, height: 50), title: vr ? "ออกจากโหมดแว่น" : "เข้าโหมดแว่น", icon: "eyeglasses", size: 19, prominent: true)
            b.text(eyesight, CGRect(x: 20, y: 527, width: 600, height: 42), size: 15, color: dim, align: .center, lines: 2)
        default: break
        }
    }

    // MARK: ฉากทดสอบในตัวจำลอง
    private var demoHands: [(state: HandLogic.State, pinching: Bool)]?
    var isDemo: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
    /// ห้องวาดเอง ไว้ตรวจว่ากระจกฝ้าเบลอตรงกับฉากหลัง
    private func demoRoom() {
        let b = view.bounds.size, f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
        var s: UInt64 = 9; func rnd() -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(s >> 40) / CGFloat(1 << 24) }
        let img = UIGraphicsImageRenderer(size: CGSize(width: b.width * 1.5, height: b.height * 1.5), format: f).image { c in
            let w = b.width * 1.5, h = b.height * 1.5
            UIColor(hex: 0xCFC3B2).setFill(); c.fill(CGRect(x: 0, y: 0, width: w, height: h)); UIColor(hex: 0x8A6A4E).setFill(); c.fill(CGRect(x: 0, y: h * 0.78, width: w, height: h * 0.22))
            UIColor(hex: 0xDDEBF5).setFill(); c.fill(CGRect(x: w * 0.36, y: h * 0.08, width: w * 0.26, height: h * 0.48)); UIColor(hex: 0x7FA06A).setFill(); c.fill(CGRect(x: w * 0.36, y: h * 0.4, width: w * 0.26, height: h * 0.16))
            for side in [0.03, 0.68] { for row in 0..<4 { UIColor(hex: 0x6B4A35).setFill(); c.fill(CGRect(x: w * side, y: h * (0.27 + 0.2 * CGFloat(row)), width: w * 0.29, height: h * 0.02)); var x = w * side
                while x < w * (side + 0.28) { let bw = w * (0.008 + 0.014 * rnd()), bh = h * (0.09 + 0.07 * rnd()); UIColor(hue: rnd(), saturation: 0.55, brightness: 0.45 + 0.4 * rnd(), alpha: 1).setFill(); c.fill(CGRect(x: x, y: h * (0.27 + 0.2 * CGFloat(row)) - bh, width: bw, height: bh)); x += bw + 2 } } }
        }
        guard let cg = img.cgImage, let t = Kit.texture(cg) else { return }
        let H: Float = 2 * 6 * tan(25 * .pi / 180), e = ModelEntity(mesh: .generatePlane(width: H * Float(b.width / b.height), height: H), materials: [{ var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); return m }()])
        let a = AnchorEntity(world: V3(0, 1.45, -6)); a.name = "room"; a.addChild(e); view.scene.addAnchor(a)
    }
    #if targetEnvironment(simulator)
    /// เลื่อนหน้าทดสอบไปมาแบบมือจริง (30 ครั้ง/วิ มีสั่น) แล้ววัดว่าภาพตรงตำแหน่งและขยับเท่ากันทุกเฟรมไหม
    private func scrollAudit() async {
        let bits = (0..<10).map { b in "<div style='position:absolute;left:\(b * 14)px;top:0;width:14px;height:4096px;background:repeating-linear-gradient(#000 0 \(4 << b)px,#fff \(4 << b)px \(8 << b)px)'></div>" }.joined()
        let rows = (0..<102).map { "<p style='position:absolute;left:170px;top:\($0 * 40)px;margin:0;font:26px sans-serif'>บรรทัดที่ \($0) เลื่อนให้ลื่น</p>" }.joined()
        open(.web); web?.web.loadHTMLString("<meta name=viewport content='width=device-width'><title>ทดสอบเลื่อน</title><body style='margin:0;height:4096px;position:relative;background:#fff'>\(bits)\(rows)<div style='position:fixed;left:150px;right:0;top:0;height:44px;background:#5b3fd6;color:#fff;font:24px sans-serif'>แถบเมนูที่ตรึงไว้</div>", baseURL: URL(string: "https://example.com"))
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        guard let w = web else { return }
        var off: [CGFloat] = [], steps: [CGFloat] = [], last: CGFloat?, hold: CGFloat = 0
        w.audit = { cg, y in
            var px = [UInt8](repeating: 0, count: cg.width * 4); let H = CGFloat(cg.height), k = CGFloat(cg.width) / w.web.bounds.width, mid = (H / 2).rounded(.down)
            guard let c = CGContext(data: &px, width: cg.width, height: 1, bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            c.draw(cg, in: CGRect(x: 0, y: -(H - 1 - mid), width: CGFloat(cg.width), height: H))
            var n = 0; for b in 0..<10 where px[Int((CGFloat(b) * 14 + 7) * k) * 4] > 127 { n |= 1 << b }
            off.append(CGFloat(n) * 4 + 2 - (y + mid / k))
        }
        w.trace = { y, shift in if let l = last { steps.append(y - l) }; last = y; hold = max(hold, abs(shift)) }
        w.grab(at: CGPoint(x: 400, y: 300)); w.drag(-1500, CACurrentMediaTime()); let t0 = CACurrentMediaTime(); var n = 0
        while true {
            try? await Task.sleep(nanoseconds: 33_000_000); n += 1
            let t = CACurrentMediaTime(), v = -sin((t - t0) * 0.9) * 420, d = CGFloat(v / 30 * 1.3) + CGFloat.random(in: -2...2)
            w.drag(d, t)
            if n % 30 == 0, n > 60 {
                let worst = off.map { abs($0) }.max() ?? -1, live = steps.suffix(60), jerk = zip(live, live.dropFirst()).map { abs($1 - $0) }.max() ?? -1, dead = live.filter { abs($0) < 0.05 }.count
                let s = String(format: "SCROLL ภาพ %.0f/วิ %.1f ms (ส่งภาพ %.1f) · ตำแหน่งคลาด %.1f px (%d ภาพ) · ก้าวต่างกันสูงสุด %.1f px · เฟรมค้าง %d/60 · จอ %.0f", w.rate, w.cost, w.upload, worst, off.count, jerk, dead, fps)
                say(s, 60); print(s); off.removeAll(); hold = 0
            }
        }
    }
    #endif
    #if targetEnvironment(simulator)
    /// มือจำลองเล่นแอปจริง: ภาพมือ -> โมเดล AI จริง -> ตรรกะจีบ -> ปุ่มในแอป ทำหน้าฝึกจนจบ เปิดตั้งค่า แล้วพิมพ์
    private func play() async {
        for _ in 0..<150 where brain.phase != .ready { try? await Task.sleep(nanoseconds: 200_000_000) }
        guard brain.phase == .ready else { print("PLAY ไม่ผ่าน โหลดโมเดลไม่ได้"); say("PLAY โหลดโมเดลไม่ได้", 90); return }
        let size = view.bounds.size, k = CGFloat(FakeCamera.W) / size.width, brain = brain, H: Float = 2 * 6 * tan(25 * .pi / 180)
        let wall = ModelEntity(mesh: .generatePlane(width: H * Float(size.width / size.height), height: H), materials: []), a = AnchorEntity(world: V3(0, 1.45, -6)); a.addChild(wall); view.scene.addAnchor(a)
        var tex: TextureResource?, hand = FakeCamera.Hand(shape: FakeCamera.sideOpen, at: CGPoint(x: 470, y: 520), size: 150), frames = 0, lost = 0, cost = 0.0, log: [String] = [], downs = 0
        prefs.coached = false; prefs.gaze = false; prefs.sens = 1; HandLogic.personal = 0; ready = true
        func step() async {
            let list = [hand], pose = Pose(eye: eye, right: V3(1, 0, 0), up: V3(0, 1, 0), fwd: fwd, fx: fx, mid: CGPoint(x: size.width / 2, y: size.height / 2)), now = CACurrentMediaTime()
            let r = await Task.detached(priority: .userInitiated) { () -> ([HandRaw], HandBrain.Report, Double, CGImage?) in
                let img = FakeCamera.picture(list); var rep = HandBrain.Report(); guard let f = FakeCamera.frame(img, time: now, view: size, pose: pose) else { return ([], rep, 0, nil) }
                let t = CACurrentMediaTime(), raw = brain.look(f, &rep); return (raw, rep, (CACurrentMediaTime() - t) * 1000, FakeCamera.image(img))
            }.value
            frames += 1; cost += r.2; if r.0.isEmpty { lost += 1 }
            if let cg = r.3 { if let t = tex { try? t.replace(withImage: cg, options: .init(semantic: .color, mipmapsMode: .none)) } else if let t = Kit.texture(cg, mips: false) { tex = t; var m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); wall.model?.materials = [m] } }
            let was = logic.pinching; handResult(r.0, r.2, r.1); if logic.pinching, !was { downs += 1 }; try? await Task.sleep(nanoseconds: 4_000_000)
        }
        func spot(_ p: Panel?, _ id: String) -> CGPoint? { guard let p, let s = p.spots.first(where: { $0.id == id }) else { return nil }; return view.project(p.body.convert(position: p.local(CGPoint(x: s.rect.midX, y: s.rect.midY)), to: nil)) }
        /// ขยับมือแบบคนจริง: มองจุดเล็งแล้วค่อยๆ เลื่อนเข้าหาเป้า
        func reach(_ at: () -> CGPoint?) async -> Bool {
            var calm = 0
            for _ in 0..<90 {
                guard let t = at() else { return false }
                await step(); guard let h = logic.state, let c = view.project(cursorAt ?? h.pose.eye + h.aim) else { continue } // ดูจากจุดขาวที่เห็นจริง
                let ex = t.x - c.x, ey = t.y - c.y; calm = hypot(ex, ey) < 14 ? calm + 1 : 0; if calm >= 3 { return true }
                hand.at.x += max(-26, min(26, ex * k * 0.3)); hand.at.y += max(-26, min(26, ey * k * 0.3))
            }
            return false
        }
        func fingers(_ to: HandShapes.Shape, _ n: Int) async { let from = hand.shape; for i in 1...n { hand.shape = HandShapes.mix(from, to, CGFloat(i) / CGFloat(n)); await step() } }
        func pinch() async { await fingers(FakeCamera.sidePinch, 5); for _ in 0..<4 { await step() }; await fingers(FakeCamera.sideOpen, 5); for _ in 0..<4 { await step() } }
        func note(_ ok: Bool, _ s: String) { log.append((ok ? "ผ่าน " : "ไม่ผ่าน ") + s) }
        startCoach(); for _ in 0..<60 where coach?.step == .show { await step() }
        note(coach?.step == .touch, "ยกมือ"); coach?.skip(CACurrentMediaTime()); redraw(.coach); var n = 0
        for _ in 0..<6 where coach?.step == .pinch { n += 1; await pinch() }
        note(coach?.step == .pop && n == 3, "จีบ 3 ใน \(n) ครั้ง (แต้มต่อ \(String(format: "%.1f", prefs.personal)))"); n = 0
        for _ in 0..<9 where coach?.step == .pop { n += 1; _ = await reach { spot(panel(.coach), "bubble") }; await pinch() }
        note(coach?.step == .move && n == Coach.pops, "ฟองแตก \(Coach.pops) ใน \(n) ครั้ง")
        if coach?.step == .move {
            _ = await reach { spot(panel(.coach), "move") }; await fingers(FakeCamera.sidePinch, 5); for _ in 0..<5 { await step() }
            for _ in 0..<22 { hand.at.x -= 6; await step() }
            await fingers(FakeCamera.sideOpen, 5); for _ in 0..<5 { await step() }
        }
        note(coach?.step == .palm, "ลากหน้าต่าง"); hand.at = CGPoint(x: 470, y: 420); await fingers(FakeCamera.palmUp, 6); let t0 = CACurrentMediaTime()
        while coach?.step == .palm, CACurrentMediaTime() - t0 < 7 { await step() }
        note(coach?.step == .done, "หงายฝ่ามือ"); await fingers(FakeCamera.sideOpen, 6); for _ in 0..<12 { await step() }
        if coach?.step == .done { _ = await reach { spot(panel(.coach), "coachend") }; await pinch() }
        note(menuOpen && prefs.coached, "เปิดหน้าแอป"); for _ in 0..<12 { await step() }
        if menuOpen { _ = await reach { spot(launcher.panel, "app:settings") }; await pinch() }
        note(panel(.settings) != nil, "เปิดตั้งค่า"); if let p = panel(.settings) { close(p) }
        // พิมพ์ด้วยการเล็งแล้วจีบบนแป้นลอย ปุ่มกว้างราว 3.5 ซม.
        openKeys(.address); for _ in 0..<8 { await step() }; let t1 = CACurrentMediaTime(), d0 = downs
        for c in ["g", "l", "a", "s", "s", "e", "s"] { _ = await reach { spot(keys?.panel, "k=" + c) }; await pinch() }
        note(keys?.text == "glasses", "พิมพ์ glasses ได้ \(keys?.text ?? "-") (จีบ \(downs - d0) ครั้ง ตัวละ \(String(format: "%.1f", (CACurrentMediaTime() - t1) / 7)) วิ)")
        let s = "PLAY " + log.joined(separator: " · ") + String(format: " · AI %.0f ms/ภาพ หลุด ", cost / Double(max(1, frames))) + "\(lost)/\(frames) ภาพ"
        print(s); say(s, 90); while true { await step() }
    }
    /// กดมั่วๆ หลายร้อยครั้ง: เปิด ปิด ย้าย ย่อขยาย สลับ VR ฉาก แป้นพิมพ์ มือหลุดกลางคัน และค่ากล้องเพี้ยน แอปต้องไม่ล้ม
    private func monkey() async {
        openMenu(); var n = 0, t0 = CACurrentMediaTime(), worst = 0.0; let v = view.bounds.size, begin = t0
        let shapes: [HandLogic.Shape] = [.open, .pinch, .open, .pinch, .palm, .point]
        while CACurrentMediaTime() - begin < 45 {
            n += 1; try? await Task.sleep(nanoseconds: 30_000_000); let t = CACurrentMediaTime(); worst = max(worst, t - t0 - 0.03); t0 = t
            if let p = panels.randomElement(), let s = p.spots.randomElement(), n % 3 == 0, !["vr", "webtype", "edit"].contains(s.id), !s.id.hasPrefix("app:") || n % 9 == 0 { activate(p, s.id, CGPoint(x: s.rect.midX, y: s.rect.midY)) }
            switch Int.random(in: 0..<60) {
            case 0: openMenu()
            case 1: gather()
            case 2: setVR(!vr)
            case 3: if let p = panels.randomElement() { lift(p, byHand: Bool.random()) }
            case 4: if carrying != nil { drop() }
            case 5: pause()
            case 6: restartRoom()
            case 7: slim()
            case 8: if let p = panels.randomElement() { pin(p, simd_float4x4(V3(.nan, 0, 0), simd_quatf(angle: 0, axis: V3(0, 1, 0)))) }
            case 9: startCoach()
            case 10: fwd = V3(0, -1, 0); axes = Gaze(fwd, last: heading); openMenu(); gather(); fwd = V3(0, 0, -1)
            case 11: enter(Int.random(in: -1..<4))
            case 12: openKeys(.address, text: "ทดสอบ")
            default: break
            }
            wantPicker = false; wantEditor = false; wantTyping = false; if panels.count > 9, let p = panels.first(where: { !$0.bare }) { close(p) }
            // มือปลอมที่กระโดด หาย และจีบไปมา
            var raws: [HandRaw] = []
            for k in 0..<Int.random(in: 0...2) {
                let at = CGPoint(x: v.width * CGFloat.random(in: 0.1...0.9), y: v.height * CGFloat.random(in: 0.2...0.9)), size = CGFloat.random(in: 60...240)
                let h = HandLogic.pose(at, size, shapes[(n / 6 + k) % 6], left: k == 1)
                var r = HandRaw(points: h.points, right: Bool.random(), time: t); r.scale = Float.random(in: 0.5...2); r.sure = (0..<21).map { _ in Float.random(in: 0...1) }; raws.append(r)
            }
            handResult(raws, 5, Bool.random() ? HandBrain.Report() : nil)
        }
        let bad = panels.filter { !$0.root.transformMatrix(relativeTo: nil).ok }.count
        let s = "MONKEY กด \(n) รอบ หน้าต่างเหลือ \(panels.count) ตำแหน่งพัง \(bad) ค้างนานสุด \(Int(worst * 1000)) ms"; print(s); setVR(false); say(s, 90)
    }
    #endif
    #if targetEnvironment(simulator)
    /// หัวหันไปมา กล้องจำลองส่งภาพต่อเนื่อง มีมือขยับและจีบ ห้อง หน้าต่าง และเส้นขอบมือต้องตรงกันตลอด
    /// แยกฟังก์ชันและปิดการปรับแต่ง เพราะตัวคอมไพล์คิดวนไม่จบถ้ารวมกับลูปใน demo
    @_optimize(none) private func demoHead() async {
        view.scene.anchors.filter { $0.name == "room" }.forEach { $0.removeFromParent() }
        for (k, x, y, z) in [(Kind.script, Float(-0.12), Float(1.5), Float(-1.2)), (.clock, 0.3, 1.3, -0.75)] { let p = Panel(kind: k, size: k.size) { [weak self] b in self?.draw(b, k) }; pin(p, at: V3(x, y, z)); if k == .script { layoutScript() } }
        prefs.look.room = 1.2; demoWide = true; setVR(true); try? await Task.sleep(nanoseconds: 300_000_000)
        let neck = stereo.renderer.neck, eyeCam = wideEye, lens = Float(FakeCamera.W) / 2 / 1.33, begin = CACurrentMediaTime()
        @Sendable func head(_ t: Double) -> simd_quatf {
            let s = Float(t - begin), yaw: Float = 0.12 * sinf(1.9 * s), pitch: Float = 0.05 * sinf(1.45 * s)
            let a = simd_quatf(angle: yaw, axis: V3(0, 1, 0)), b = simd_quatf(angle: pitch, axis: V3(1, 0, 0)); return a * b
        }
        let stand = simd_quatf(angle: -Float.pi / 2, axis: V3(1, 0, 0)), hold = simd_quatf(angle: -Float.pi / 2, axis: V3(0, 0, 1)), back = stand.inverse, away = hold.inverse
        Task.detached(priority: .high) {
            while !Task.isCancelled {
                let t = CACurrentMediaTime(), h = head(t), q: simd_quatf = back * h * away, down: V3 = q.inverse.act(V3(0, 0, -1))
                neck.add(t, q, down: down, left: false); try? await Task.sleep(nanoseconds: 9_000_000)
            }
        }
        Task.detached(priority: .high) {
            while !Task.isCancelled {
                let t = CACurrentMediaTime(), s: Double = t - begin, beat3: Double = s.truncatingRemainder(dividingBy: 3), near: Double = abs(beat3 - 1.5) * 3
                let k: Double = max(0.0, min(1.0, 1.5 - near)), c: Double = cos(s * 0.9), d: Double = sin(s * 0.7), x: Double = 560 + 60 * c, y: Double = 470 + 40 * d
                let shape = HandShapes.mix(FakeCamera.sideOpen, FakeCamera.sidePinch, CGFloat(k)), hand = FakeCamera.Hand(shape: shape, at: CGPoint(x: x, y: y), size: 120)
                let room = FakeCamera.turned(head(t), lens), img = FakeCamera.picture([hand], over: room), glass = Lens(fx: lens, fy: lens, cx: Float(FakeCamera.W) / 2, cy: Float(FakeCamera.H) / 2)
                if let b = FakeCamera.buffer(img) { eyeCam.fake(WideEye.Shot(pixel: b, time: t, lens: glass, hd: false)) }
                let spent: Double = (CACurrentMediaTime() - t) * 1000, rest: Double = max(1, 33 - spent); try? await Task.sleep(nanoseconds: UInt64(rest) * 1_000_000)
            }
        }
        while true {
            try? await Task.sleep(nanoseconds: 1_000_000_000); let seen = hands.filter { $0.state != nil }.count, pinch = hands.contains { $0.pinching }, b = beat.now
            print("HANDS จอ \(Int(fps))/วิ มือ \(seen) จีบ \(pinch) AI \(smart) \(Int(handMs)) ms จังหวะกล้อง \(Int(b.lag * 1000)) ms มั่นใจ \(b.sure)")
        }
    }
    #endif
    #if targetEnvironment(simulator)
    /// มือจำลองเอื้อมไปแตะหน้าต่างในสามมิติจริงๆ: กดปุ่ม ลากหน้าเว็บ กดลิงก์ ส่งหน้าต่างกลับแล้วเรียกเข้ามา และพิมพ์ ตรวจผลทีละขั้น
    @_optimize(none) private func demoPoke() async {
        view.scene.anchors.filter { $0.name == "room" }.forEach { $0.removeFromParent() }
        prefs.look = Fit.Look(); prefs.touch = true; prefs.touchTold = 9; demoWide = true; demoMute = true; ready = true; setVR(true); try? await Task.sleep(nanoseconds: 400_000_000)
        let neck = stereo.renderer.neck, begin = CACurrentMediaTime(), stand = simd_quatf(angle: -Float.pi / 2, axis: V3(1, 0, 0)), hold = simd_quatf(angle: -Float.pi / 2, axis: V3(0, 0, 1)), back = stand.inverse, away = hold.inverse
        Task.detached(priority: .high) { // หัวส่ายนิดๆ ตลอด
            while !Task.isCancelled {
                let t = CACurrentMediaTime(), s = Float(t - begin), h = simd_quatf(angle: 0.012 * sinf(1.7 * s), axis: V3(0, 1, 0)) * simd_quatf(angle: 0.008 * sinf(1.2 * s), axis: V3(1, 0, 0)), q: simd_quatf = back * h * away
                neck.add(t, q, down: q.inverse.act(V3(0, 0, -1)), left: false); try? await Task.sleep(nanoseconds: 9_000_000)
            }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let f = Float(FakeCamera.W) / 2 / 1.33, glass = Lens(fx: f, fy: f, cx: Float(FakeCamera.W) / 2, cy: Float(FakeCamera.H) / 2); var log: [String] = [], tip = eye + V3(0.05, -0.15, -0.3)
        func note(_ ok: Bool, _ s: String) { log.append((ok ? "ผ่าน " : "ไม่ผ่าน ") + s); print("POKE " + (ok ? "ผ่าน " : "ไม่ผ่าน ") + s) }
        /// หนึ่งภาพ: วาดมือที่ปลายนิ้วอยู่ตรงนั้นลงภาพกล้อง แล้วส่งจุดบนมือเข้าระบบ
        func frame(_ at: V3, _ shape: HandShapes.Shape = HandShapes.point) async {
            tip = at; let t = CACurrentMediaTime(); guard let q = neck.at(t - late) else { return }
            let e = pivot + q.act(Neck.reach), v = q.inverse.act(at - e), z = max(0.1, -v.z), l = prefs.look, u = v.x / z + Float(l.sideX) / 1000 / z, w = -v.y / z + Float(l.sideY) / 1000 / z, size = f * 0.092 / z
            var hand = FakeCamera.Hand(shape: shape, at: .zero, size: CGFloat(size)); let end = hand.points, tx = end[8].x + (end[8].x - end[7].x) * 0.25, ty = end[8].y + (end[8].y - end[7].y) * 0.25
            hand.at = CGPoint(x: CGFloat(glass.cx + u * f) - tx, y: CGFloat(glass.cy + w * f) - ty)
            let list = [hand], got = await Task.detached(priority: .userInitiated) { FakeCamera.buffer(FakeCamera.picture(list)) }.value; guard let b = got else { return }
            let shot = WideEye.Shot(pixel: b, time: t, lens: glass, hd: false); wideEye.fake(shot)
            guard let (d, p) = wideView(shot) else { return }
            let s = view.bounds.size, pts = hand.points.map { q -> CGPoint in let a = CGPoint(x: q.x / CGFloat(FakeCamera.W), y: q.y / CGFloat(FakeCamera.H)).applying(d); return CGPoint(x: a.x * s.width, y: a.y * s.height) }
            var r = HandRaw(points: pts, right: true, time: t, pose: p); r.id = 1; r.far = z; if let g = r.reach() { r.scale = z / max(0.05, g.tip) }
            handResult([r], 5, HandBrain.Report()); let left = 0.033 - (CACurrentMediaTime() - t); if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
        }
        func spot(_ p: Panel?, _ id: String) -> V3? { guard let p, let s = p.spots.first(where: { $0.id == id }) else { return nil }; return at(p, CGPoint(x: s.rect.midX, y: s.rect.midY)) }
        func at(_ p: Panel, _ q: CGPoint) -> V3 { p.root.convert(position: p.local(q) * p.scale, to: nil) }
        /// ปลายนิ้วอยู่หน้าจุดนั้น gap เมตร ตามแนวสายตา
        func before(_ w: V3, _ gap: Float) -> V3 { let v = w - eye, l = simd_length(v); return eye + v * ((l - gap) / l) }
        func go(_ to: V3, _ n: Int) async { let from = tip; for k in 1...n { let a = Float(k) / Float(n), s = a * a * (3 - 2 * a); await frame(from + (to - from) * s) } }
        func rest(_ n: Int) async { for _ in 0..<n { await frame(tip) } }
        /// จ่อ 7 ซม. พุ่งเข้าไปเลยแผ่น 1.2 ซม. ค้าง แล้วดึงกลับ
        func poke(_ w: V3?, shot: String? = nil) async {
            guard let w else { return }
            await go(before(w, 0.07), 14); await rest(5); if let s = shot { Shot.want = s + "-hover" }; await rest(4)
            for g: Float in [0.058, 0.04, 0.02, 0.004, -0.008, -0.012] { await frame(before(w, g)) }; if let s = shot { Shot.want = s + "-touch" }; await rest(4)
            for g: Float in [-0.002, 0.018, 0.04, 0.06, 0.075] { await frame(before(w, g)) }
        }
        open(.settings); try? await Task.sleep(nanoseconds: 900_000_000); guard let set = panel(.settings) else { note(false, "เปิดตั้งค่า"); return }
        note(set.close && abs(simd_distance(set.root.position(relativeTo: nil), eye) - 0.42) < 0.02, "หน้าต่างเปิดในระยะเอื้อม \(Int(simd_distance(set.root.position(relativeTo: nil), eye) * 100)) ซม. ปุ่มเล็กสุด \(Int((set.spots.map { min($0.rect.width, $0.rect.height) }.filter { $0 > 34 }.min() ?? 0) * CGFloat(set.scale))) มม.")
        let was = prefs.stride; await poke(spot(set, "stride"), shot: "button"); await rest(4)
        note(prefs.stride != was, "แตะปุ่ม ก้าว ×\(Int(was)) เป็น ×\(Int(prefs.stride))")
        // ส่งหน้าต่างกลับ แล้วชี้ค้างให้ลอยเข้ามา
        await poke(spot(set, "reach")); await rest(6)
        note(!set.close, "ส่งหน้าต่างกลับไป \(Int(simd_distance(set.root.position(relativeTo: nil), eye) * 100)) ซม."); set.stay = false
        let mid = CGPoint(x: 320, y: 230); let far = at(set, mid); await go(before(far, simd_distance(far, eye) - 0.36), 12); await rest(26)
        note(set.close, "ชี้ค้างแล้วลอยเข้ามา \(Int(simd_distance(set.root.position(relativeTo: nil), eye) * 100)) ซม."); close(set)
        // หน้าเว็บ: ลากแล้วเนื้อหาติดนิ้ว แตะลิงก์
        open(.web); web?.web.loadHTMLString("<meta name=viewport content='width=device-width,initial-scale=1'><title>ทดสอบแตะ</title><body style='margin:0;font:22px sans-serif;background:#fff'><button id=b onclick=\"this.textContent='กดแล้ว'\" style='display:block;margin:20px;width:300px;height:90px;font:24px sans-serif'>ปุ่มในเว็บ</button>" + (1...60).map { "<p style='margin:14px 20px'>บรรทัดที่ \($0) ลากด้วยนิ้วแล้วข้อความต้องติดไปกับนิ้ว</p>" }.joined(), baseURL: URL(string: "https://example.com"))
        for _ in 0..<70 { await frame(eye + V3(0.1, -0.2, -0.3), HandShapes.open) }
        guard let page = panel(.web), let w = web else { note(false, "เปิดเว็บ"); return }
        let k = CGFloat(1.3), link = CGPoint(x: 8 + 170 * k, y: 8 + 65 * k); await poke(at(page, link), shot: "link"); await rest(12)
        let said = try? await w.web.evaluateJavaScript("document.getElementById('b').textContent") as? String; note(said == "กดแล้ว", "แตะปุ่มในเว็บ \(said ?? "-")")
        let a = CGPoint(x: 430, y: 400), c = CGPoint(x: 430, y: 160); await go(before(at(page, a), 0.06), 12); for g: Float in [0.045, 0.028, 0.01, -0.006, -0.012] { await frame(before(at(page, a), g)) }; await rest(2)
        for n in 1...16 { let s = CGFloat(n) / 16; await frame(before(at(page, CGPoint(x: 430, y: a.y + (c.y - a.y) * s)), -0.012)); if n == 10 { Shot.want = "drag" } }
        await rest(8)
        let moved = w.web.scrollView.contentOffset.y, want = (a.y - c.y) / k; for g: Float in [0.0, 0.02, 0.05, 0.08] { await frame(before(at(page, c), g)) }; await rest(10)
        note(abs(moved - want) < want * 0.12, "ลากเว็บ เลื่อน \(Int(moved)) จากที่นิ้วลาก \(Int(want))")
        // พิมพ์
        openKeys(.address); for _ in 0..<14 { await frame(eye + V3(0.1, -0.2, -0.28)) }
        for ch in ["h", "i"] { await poke(spot(keys?.panel, "k=" + ch), shot: ch == "h" ? "key" : nil) }
        await rest(4); note(keys?.text == "hi", "พิมพ์ hi ได้ \(keys?.text ?? "-")")
        openMenu(); for _ in 0..<30 { await frame(eye + V3(0.1, -0.18, -0.28)) }
        await poke(spot(launcher.panel, "app:settings"), shot: "app"); await rest(12)
        note(panel(.settings)?.close == true && !launcher.isOpen, "แตะไอคอนแอป"); Shot.want = "opened"; await rest(10)
        // ออกแล้วเข้าแว่นใหม่ทั้งที่กำลังวาดแยกสองตาอยู่
        for i in 1...2 {
            let was = easel?.pair == true; setVR(false); try? await Task.sleep(nanoseconds: 1_500_000_000); let out = !wideOn; setVR(true); try? await Task.sleep(nanoseconds: 300_000_000)
            let t0 = CACurrentMediaTime(), n0 = stereo.renderer.frames; while CACurrentMediaTime() - t0 < 8 { await frame(eye + V3(0.08, -0.16, -0.3)) }
            note(was && out && wideOn && easel?.pair == true && stereo.renderer.frames > n0 + 20, "ออกเข้าแว่นรอบ \(i) วาดต่อได้ \(stereo.renderer.frames - n0) ภาพ แยกสองตา \(easel?.pair == true)")
        }
        Shot.want = "again"; print("POKE จบ " + log.joined(separator: " · "))
        while true { await frame(eye + V3(0.08, -0.16, -0.3)) }
    }
    #endif
    func demo(_ name: String) {
        setvbuf(stdout, nil, _IONBF, 0)
        let cam = PerspectiveCamera(); cam.camera.fieldOfViewInDegrees = 50; cam.camera.near = 0.02; cam.camera.far = 900
        let a = AnchorEntity(world: V3(0, 1.45, 0)); a.name = "cam"; a.addChild(cam); view.scene.addAnchor(a); eye = V3(0, 1.45, 0); fwd = V3(0, 0, -1)
        message = ""; hudHidden = !name.hasPrefix("menu")
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !name.hasPrefix("world") && name != "play" || name == "worlds" { demoRoom() }
            if name.hasPrefix("world"), name != "worlds", let i = Int(name.dropFirst(5)) { enter(i); say("", 0.01); if i == 0 { openMenu() }; if i == 1 { open(.script); playing = true; scriptPos = 60; redraw(.script) }; if i == 3 { open(.globe) }; return }
            switch name {
            case "menu": openMenu()
            case "clock": open(.clock)
            case "vrpage": open(.vr)
            case "vrmenu": openMenu(); setVR(true)
            case "vrset0", "vrset1", "vrset2", "vrset3": vrTab = Int(name.suffix(1)) ?? 0; open(.vr)
            #if targetEnvironment(simulator)
            case "vrwide", "vrglobe", "vrcycle", "vrwmenu", "vrwworld", "vrwweb", "vrwkeys": // กล้องอัลตร้าไวด์: ภาพกล้องจำลองต้องอยู่หลังหน้าต่าง ไม่ใช่พื้นดำ vrcycle = เข้าออกแว่นซ้ำๆ
                view.scene.anchors.filter { $0.name == "room" }.forEach { $0.removeFromParent() }
                if name == "vrglobe" { open(.globe) } else if name == "vrwweb" { open(.web); web?.go("https://th.wikipedia.org") } else if !name.hasPrefix("vrw") || name == "vrwide" { for (k, x, y, z) in [(Kind.script, Float(-0.12), Float(1.5), Float(-1.2)), (.clock, 0.3, 1.3, -0.75)] { let p = Panel(kind: k, size: k.size) { [weak self] b in self?.draw(b, k) }; pin(p, at: V3(x, y, z)); if k == .script { layoutScript() } } }
                let img = FakeCamera.picture([FakeCamera.Hand(shape: FakeCamera.sideOpen, at: CGPoint(x: 560, y: 480), size: 150)]), f = Float(FakeCamera.W) / 2 / tan(Float(25) * .pi / 180) * 0.75
                for i in 1...(name == "vrcycle" ? 3 : 1) {
                    demoWide = true; setVR(true); try? await Task.sleep(nanoseconds: 1_500_000_000); wideSince = CACurrentMediaTime() + 999
                    if let b = FakeCamera.buffer(img) { stereo.renderer.setRoom(WideEye.Shot(pixel: b, time: CACurrentMediaTime(), lens: Lens(fx: f, fy: f, cx: Float(FakeCamera.W) / 2, cy: Float(FakeCamera.H) / 2), hd: false)) }
                    if name == "vrwmenu" { openMenu() }; if name == "vrwworld" { enter(0); open(.clock) }; if name == "vrwkeys" { openKeys(.address, text: "ทดสอบ") }
                    guard name == "vrcycle" else { break }
                    try? await Task.sleep(nanoseconds: 3_000_000_000); let drawn = stereo.renderer.frames, on = wideOn; setVR(false); try? await Task.sleep(nanoseconds: 1_500_000_000)
                    print("CYCLE \(i) อัลตร้าไวด์ \(on) วาดไป \(drawn) ภาพ ออกแล้ว \(!vr && !wideOn) หน้าต่าง \(panels.filter { $0.anchor != nil }.count)/\(panels.count) อยู่ในฉาก \(panels.filter { $0.root.scene === view.scene }.count)")
                }
            case "vrwhand": await demoHead()
            case "vrwpoke": await demoPoke()
            #endif
            case "vrfit1", "vrfit2", "vrfit3": // หน้าปรับแว่นทีละขั้น
                startFit(); for _ in 1..<(Int(name.suffix(1)) ?? 1) { try? await Task.sleep(nanoseconds: 900_000_000); nextFit() }
            #if targetEnvironment(simulator)
            case "perf":
                func ms(_ f: () -> Void) -> Int { let t = CACurrentMediaTime(); f(); return Int((CACurrentMediaTime() - t) * 1000) }
                let a = ms { openMenu() }; closeMenu(); let b = ms { openMenu() }; closeMenu(); let c = ms { openMenu() }; closeMenu()
                _ = await WorldRaw.load(0)
                let t0 = CACurrentMediaTime(), raw = await WorldRaw.load(2), t1 = CACurrentMediaTime()
                var w: WorldScene?; let m = ms { w = raw.flatMap { WorldScene(raw: $0, eye: eye, yaw: 0, floorY: 0) } }
                let s = "PERF เมนูครั้งแรก \(a) ms, ใช้ซ้ำ \(b)/\(c) ms · ฉาก: เบื้องหลัง \(Int((t1 - t0) * 1000)) ms, จอหยุด \(m) ms \(w == nil ? "ล้มเหลว" : "")"
                print(s); say(s, 90)
            case "back", "vrback":
                for (k, x, z, turn) in [(Kind.script, Float(-0.42), Float(-1.3), Float(2.75)), (.weather, 0.42, -1.5, 3.4)] {
                    let p = Panel(kind: k, size: k.size) { [weak self] b in self?.draw(b, k) }, at = V3(x, 1.45, z)
                    pin(p, simd_float4x4(at, facing(at, eye: eye) * simd_quatf(angle: turn, axis: V3(0, 1, 0)))); if k == .script { layoutScript() }
                }
                if name == "vrback" { setVR(true) }
            case "flip":
                let p = Panel(kind: .weather, size: Kind.weather.size) { [weak self] b in self?.draw(b, .weather) }, at = V3(0, 1.45, -1.2)
                pin(p, simd_float4x4(at, simd_quatf(angle: .pi, axis: V3(0, 1, 0)))); try? await Task.sleep(nanoseconds: 600_000_000)
                let h = pick(eye, fwd, slop: 16); if let h, let s = h.spot { activate(h.panel, s.id, h.point); say("FLIP \(s.id) back=\(h.back)", 60) } else { say("FLIP ไม่โดน", 60) }
            case "web": open(.web)
            case "webtap", "webscroll", "vrweb":
                open(.web); try? await Task.sleep(nanoseconds: 2_500_000_000)
                if let p = panel(.web) { activate(p, "web", CGPoint(x: 430, y: 215)) } // ปุ่มวิกิพีเดีย
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if name == "webscroll" { web?.grab(at: CGPoint(x: 400, y: 300)); for _ in 0..<12 { web?.drag(-60, CACurrentMediaTime()); try? await Task.sleep(nanoseconds: 40_000_000) }; web?.release(CACurrentMediaTime()) }
                if name == "vrweb" { setVR(true) } else { say("WEB \(web?.web.url?.host ?? "-") y=\(Int(web?.web.scrollView.contentOffset.y ?? -1)) ภาพ \(web?.shots ?? 0)", 60) }
            case "webtube": open(.web); web?.go("https://m.youtube.com/watch?v=aqz-KE-bpKQ")
            case "keys", "keysvr":
                open(.web); try? await Task.sleep(nanoseconds: 6_000_000_000); if let p = panel(.web) { activate(p, "web", CGPoint(x: 400, y: 75)) }
                try? await Task.sleep(nanoseconds: 800_000_000)
                if name == "keysvr" { keys?.press("k:lang"); setVR(true); for s in ["n", "a", "s", "a"] { key("k=" + s) } }
                else { key("k:lang"); let t0 = CACurrentMediaTime(); for s in ["ส", "ว", "ั", "ส", "ด", "ี"] { key("k=" + s) }; let t1 = CACurrentMediaTime(); keys?.panel.redraw(); say(String(format: "พิมพ์ตัวละ %.1f ms (วาดทั้งแป้น %.1f ms)", (t1 - t0) * 1000 / 6, (CACurrentMediaTime() - t1) * 1000), 60); if let k = keys { k.panel.root.setPosition(V3(0, 1.43, -0.62), relativeTo: nil); k.panel.root.setOrientation(facing(V3(0, 1.43, -0.62), eye: eye), relativeTo: nil) } }
            case "webmove": await scrollAudit()
            case "webfilm": // วิดีโอในหน้าต้องเลื่อนไปพร้อมข้อความ
                let rows = (0..<60).map { "<p style='margin:0;height:40px;font:26px sans-serif;border-top:2px solid #5b3fd6'>บรรทัดที่ \($0)</p>" }.joined()
                open(.web); web?.web.loadHTMLString("<meta name=viewport content='width=device-width'><title>วิดีโอเลื่อน</title><body style='margin:0'><video src='/vids/bigbuckbunny/mp4/h264/360/Big_Buck_Bunny_360_10s_1MB.mp4' loop muted autoplay playsinline style='display:block;width:100%;height:240px;background:#000'></video>\(rows)", baseURL: URL(string: "https://test-videos.co.uk"))
                try? await Task.sleep(nanoseconds: 6_000_000_000); web?.grab(at: CGPoint(x: 400, y: 300)); let t0 = CACurrentMediaTime(); web?.drag(-160, t0)
                while let w = web { try? await Task.sleep(nanoseconds: 33_000_000); let t = CACurrentMediaTime(); w.drag(CGFloat(sin((t - t0) * 2) * 9), t); say("FILM \(w.frames) เล่น=\(w.playing) ถูกกัน=\(w.blocked) y=\(Int(w.shown))", 9) }
            case "webform":
                open(.web); web?.go("https://th.wikipedia.org/w/index.php?title=Special:Search"); try? await Task.sleep(nanoseconds: 6_000_000_000)
                _ = try? await web?.web.evaluateJavaScript("(()=>{const f=document.querySelector('#mw-content-text input[type=search],#mw-content-text input[type=text],input[name=search]');window.__ark=f;f.scrollIntoView({block:'center'});f.inputMode='none';f.focus();return 1})()")
                openKeys(.field(secret: false)); keys?.press("k:lang"); for s in ["น", "\u{0E49}", "\u{0E33}", "ต", "ก"] { key("k=" + s); try? await Task.sleep(nanoseconds: 200_000_000) }
                key("k:del"); try? await Task.sleep(nanoseconds: 300_000_000); key("k=" + "ก"); try? await Task.sleep(nanoseconds: 400_000_000)
                let typed = keys?.text ?? "-"; key("k:go"); try? await Task.sleep(nanoseconds: 4_000_000_000); say("พิมพ์ได้ \(typed) → \(web?.title.prefix(40) ?? "")", 60)
            case "webvideo", "webblock", "vrvideo":
                open(.web); let src = "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/360/Big_Buck_Bunny_360_10s_1MB.mp4"
                if name == "webblock" { web?.web.loadHTMLString("<meta name=viewport content='width=device-width'><title>block</title><body style='margin:0;background:#111;color:#fff;font:18px sans-serif'><video src='\(src)' loop muted playsinline style='width:100%;height:300px;background:#000'></video>ทดสอบ", baseURL: URL(string: "https://example.com")) } else { web?.go(src) }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                _ = try? await web?.web.evaluateJavaScript("(()=>{const v=document.querySelector('video');v.muted=true;v.loop=true;v.play();return 1})()")
                try? await Task.sleep(nanoseconds: 3_000_000_000); let a = web?.frames ?? 0; if name == "vrvideo" { setVR(true) }
                try? await Task.sleep(nanoseconds: 3_000_000_000); say("VIDEO เล่น=\(web?.playing ?? false) ถูกกัน=\(web?.blocked ?? false) \(((web?.frames ?? 0) - a) / 3) เฟรม/วิ", 60)
            case "glove": enter(2); view.scene.anchors.filter { $0.name == "room" }.forEach { $0.removeFromParent() }; demoHands = [(HandLogic.sample(view.bounds.size), false)]; drawHands(); say("", 0.01)
            case "palm", "vrpalm": // หงายมือซ้าย มือขวาเอื้อมมาแตะปุ่ม
                if name == "vrpalm" { setVR(true) } else { openMenu(); launcher.panel.root.setPosition(V3(0.1, 1.52, -0.95), relativeTo: nil) }
                let v = view.bounds.size; var t = CACurrentMediaTime()
                while true {
                    let host = HandLogic.pose(CGPoint(x: v.width * 0.36, y: v.height * 0.56), 120, .palm); var other = HandLogic.pose(CGPoint(x: v.width * 0.6, y: v.height * 0.75), 120, .point)
                    if let b = palm.buttons.first { let d = CGPoint(x: b.at.x + b.r * 0.4 - other.points[8].x, y: b.at.y + b.r * 0.3 - other.points[8].y); other.points = other.points.map { CGPoint(x: $0.x + d.x, y: $0.y + d.y) } }
                    demoHands = [(host, false), (other, false)]; t = CACurrentMediaTime(); _ = palm.step([host, other], now: t, canHold: false); drawHands(); try? await Task.sleep(nanoseconds: 33_000_000)
                }
            case "apps", "vrapps": openMenu(); if name == "vrapps" { setVR(true) }
            case "apps2": previous = [SavedWindow(kind: "clock", scale: 1), SavedWindow(kind: "weather", scale: 1), SavedWindow(kind: "script", scale: 0.9)]; openMenu()
            case "reopen": previous = [SavedWindow(kind: "clock", scale: 1), SavedWindow(kind: "weather", scale: 1), SavedWindow(kind: "script", scale: 0.9)]; openMenu(); try? await Task.sleep(nanoseconds: 1_200_000_000); activate(launcher.panel, "reopen", .zero)
            case "coach0", "coach1", "coach2", "coach3", "coach4", "coach5", "coach6", "vrcoach":
                startCoach(); for _ in 0..<(Int(name.suffix(1)) ?? 1) { coach?.skip(CACurrentMediaTime()) }; if name == "coach1" { coachBeat = 1 }; redraw(.coach); if name == "vrcoach" { setVR(true) }
            case "monkey": await monkey()
            case "play": await play()
            case "brain":
                for _ in 0..<150 where brain.phase != .ready { try? await Task.sleep(nanoseconds: 200_000_000) }
                let b = brain, r = await Task.detached { FakeCamera.check(b) }.value; r.forEach { print($0) }; print("เทียบคำตอบอ้างอิง คลาด \(b.drift) px"); say(r.joined(separator: "\n"), 90); print("DONE")
            case "newroom": open(.clock); open(.weather); try? await Task.sleep(nanoseconds: 800_000_000); eye = V3(0.3, 1.4, 0.2); restartRoom(); say("หน้าต่าง \(panels.count) บาน", 60)
            case "appsmove": openMenu(); try? await Task.sleep(nanoseconds: 1_500_000_000); launcher.grab(); launcher.drag(Launcher.pitch * 2.45, CACurrentMediaTime()); demoHands = [(HandLogic.pose(CGPoint(x: view.bounds.width * 0.66, y: view.bounds.height * 0.66), 120, .pinch), true)]; drawHands()
            case "splash": openMenu(); try? await Task.sleep(nanoseconds: 3_000_000_000); if let a = AppItem.find("วิกิพีเดีย") { launch(a); while let p = panel(.web) { p.splash(a, launcher.logos[a.id]); try? await Task.sleep(nanoseconds: 400_000_000) } }
            case "webapp", "webgather":
                if name == "webgather" { open(.clock); open(.weather) }
                openMenu(); try? await Task.sleep(nanoseconds: 1_500_000_000); if let a = AppItem.find("วิกิพีเดีย") { launch(a) }
                if name == "webgather" { try? await Task.sleep(nanoseconds: 1_000_000_000); gather() }
            case "keys2":
                let v = view.bounds.size
                open(.web); openKeys(.address, text: "how to make a ro"); keys?.panel.root.setPosition(V3(0, 1.43, -0.6), relativeTo: nil); keys?.panel.root.setOrientation(facing(V3(0, 1.43, -0.6), eye: eye), relativeTo: nil)
                demoHands = [(HandLogic.pose(CGPoint(x: v.width * 0.34, y: v.height * 0.66), 130, .point, left: true), false), (HandLogic.pose(CGPoint(x: v.width * 0.68, y: v.height * 0.68), 130, .point), false)]; drawHands()
                say(Suggest.next("how to make a ro", thai: false).map { $0.show }.joined(separator: " ") + " | " + Suggest.next("วิธีทำอา", thai: true).map { $0.show }.joined(separator: " "), 60)
            case "vrroom", "vrworld", "vrdepth", "vrtext":
                if name == "vrworld" || name == "vrdepth" { enter(0) }
                for (k, x, y, z) in [(Kind.script, Float(-0.18), Float(1.5), Float(-1.2)), (.clock, 0.3, 1.3, -0.75), (.weather, 0.5, 1.75, -2.2)] { let p = Panel(kind: k, size: k.size) { [weak self] b in self?.draw(b, k) }; pin(p, at: V3(x, y, z)); if k == .script { layoutScript() } }
                setVR(true)
                if name == "vrdepth" { stereo.renderer.change { $0.debug = 1 } }
                if name == "vrtext" { say("ใส่มือถือในแว่น มองปุ่มค้างไว้หรือจีบเพื่อกด", 90) }
                if name == "vrworld" { demoHands = [(HandLogic.sample(view.bounds.size), false)]; drawHands() }
            #endif
            #if targetEnvironment(simulator)
            case "hand": message = HandLogic.selfTest(); print(message)
            #endif
            case "hud": open(.clock); hudHidden = false; say("พร้อมแล้ว มองที่ปุ่มแล้วจีบนิ้ว หรือแตะจอก็ได้", 60)
            case "timer": open(.timer); timerAcc = 83.4; redraw(.timer)
            case "photo": if let c = WorldScene.image("world1_sky", "jpg"), let x = c.cropping(to: CGRect(x: 1400, y: 500, width: 1300, height: 900)) { add(image: UIImage(cgImage: x)); message = "" }
            case "settings": open(.settings)
            case "weather": weather = await Weather.load(); open(.weather)
            case "worlds": open(.worlds)
            case "room":
                for (k, x, z) in [(Kind.script, Float(-0.42), Float(-1.5)), (.clock, 0.22, -2.1), (.weather, 0.62, -1.45)] { let p = Panel(kind: k, size: k.size) { [weak self] b in self?.draw(b, k) }; pin(p, at: V3(x, 1.45, z)); if k == .script { layoutScript() } }
            default: open(.script)
            }
        }
    }
}

extension Engine: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let s = camera.trackingState
        Task { @MainActor in
            switch s {
            case .normal: self.found()
            case .limited(.excessiveMotion): self.say("ขยับช้าลงนิดหนึ่ง ระบบกำลังจำห้อง", 3)
            case .limited(.insufficientFeatures): self.say("ที่นี่มืดหรือผนังเรียบไป หันกล้องไปที่มีของหรือมีแสง", 5)
            case .limited(.relocalizing): if self.lostAt == 0 { self.lostAt = CACurrentMediaTime() }; self.say("กำลังหาห้องเดิม หันกล้องไปมุมที่เคยเห็น", 6)
            default: break
            }
        }
    }
    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { floor(anchors) }
    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { floor(anchors) }
    nonisolated private func floor(_ anchors: [ARAnchor]) {
        let ys = anchors.compactMap { a -> Float? in guard let p = a as? ARPlaneAnchor, p.alignment == .horizontal, p.planeExtent.width * p.planeExtent.height > 0.3 else { return nil }; return p.transform.columns.3.y }
        guard let y = ys.min() else { return }
        Task { @MainActor in if y < self.eye.y - 0.7, !self.haveFloor || y < self.floorY - 0.05 { self.floorY = y; self.haveFloor = true } }
    }
    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let denied = (error as? ARError)?.code == .cameraUnauthorized
        Task { @MainActor in self.failed(denied) }
    }
    nonisolated func sessionWasInterrupted(_ session: ARSession) { Task { @MainActor in self.pause() } }
    nonisolated func sessionInterruptionEnded(_ session: ARSession) { Task { @MainActor in self.run(reset: false) } }
    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }
}

// MARK: ดูแลตัวเอง: กู้กล้อง จำหน้าต่าง บอกใบ้ และหน้าฝึกใช้มือ
extension Engine {
    /// กล้องกลับมารู้ตำแหน่งแล้ว
    private func found() {
        lostAt = 0; retries = 0
        guard regather else { return }
        regather = false; let menu = launcher.isOpen, w = worldIndex
        for p in panels where p.kind == .keys { close(p) }
        let r = resume; gather(quiet: true); resume = r; if menu || panels.isEmpty { openMenu(); resume = resume ?? r } else { comeBack() }; if w >= 0 { enter(w) }
    }
    /// ลืมห้องเดิมแล้วเริ่มนับตำแหน่งใหม่ หน้าต่างที่เปิดอยู่จะมาเรียงตรงหน้าเมื่อกล้องพร้อม
    private func restartRoom() {
        lostAt = 0; haveFloor = false; planes = true; readyAt = CACurrentMediaTime(); carrying = nil; carryHeld = false; held = nil; aim = nil; cursorAt = nil; trail.clear()
        #if targetEnvironment(simulator)
        regather = true; found()
        #else
        regather = true; run(reset: true)
        #endif
    }
    /// กล้องล้มเหลว: ลองเปิดใหม่เองก่อน ถ้าไม่ได้รับอนุญาตค่อยบอกผู้ใช้
    private func failed(_ denied: Bool) {
        if denied { say("ยังไม่ได้อนุญาตกล้อง ไปที่ ตั้งค่า > แว่น AR 2 แล้วเปิดกล้อง", 60); return }
        guard retries < 6 else { say("เปิดกล้องไม่ได้ ปิดแอปแล้วเปิดใหม่อีกครั้ง", 60); return }
        retries += 1; say("กล้องสะดุด กำลังเปิดใหม่ให้", 5)
        let wait = UInt64(retries) * 700_000_000; Task { try? await Task.sleep(nanoseconds: wait); restartRoom() }
    }
    /// มีสายเข้าหรือออกจากแอป: วางของในมือลงก่อน และจำหน้าต่างไว้
    private func pause() {
        if carrying != nil { drop() }
        held = nil; zoomer = nil; endScroll(CACurrentMediaTime()); hands.forEach { $0.reset() }; palm.reset(); dropFingers(); drawHands(); remember()
        brain.forget(); if learned > 0 { prefs.handScale = learned }
    }
    /// หน่วยความจำใกล้เต็ม: ทิ้งของที่สร้างใหม่ได้
    private func slim() { HandArt.trim(); WorldScene.trim(); launcher.trim(); remember() }

    // จำหน้าต่าง
    private func remember() {
        guard ready, !isDemo else { return }
        let keep: Set<Kind> = [.script, .clock, .timer, .weather, .globe, .web, .worlds]; var list: [SavedWindow] = []
        for p in panels where keep.contains(p.kind) { list.append(SavedWindow(kind: p.kind.rawValue, scale: (p.home?.scale ?? (p.close ? p.scale * 1.15 / arm : p.scale)) / bigger, url: p.kind == .web && web?.atHome == false ? web?.web.url?.absoluteString : nil)) }
        if list.isEmpty, !previous.isEmpty { return } // ยังไม่ได้เปิดอะไรเลย อย่าเพิ่งทิ้งรายการครั้งก่อน
        SavedWindow.save(list)
    }
    private func reopen() {
        let list = previous.prefix(6); previous = []; closeMenu()
        for w in list {
            guard let k = Kind(rawValue: w.kind), panel(k) == nil else { continue }
            open(k); if k == .web, let u = w.url, u.hasPrefix("http") { web?.go(u) }
            if w.scale.isFinite { panel(k)?.scale = min(2.6, max(0.45, w.scale * bigger)) }
        }
        gather()
    }
    /// หน้าแอปหลุดไปข้างหลัง: ย้ายมาตรงหน้าให้เอง ไม่ต้องเดินหา
    private func followMenu(_ dt: Float) {
        guard launcher.isOpen, held == nil, carrying == nil, !launcher.moving, !outside else { awayT = 0; return }
        let d = launcher.panel.root.position(relativeTo: nil) - eye, l = max(0.01, simd_length(d)), away = l < 0.22 || l > 2.8 || simd_dot(d / l, fwd) < 0.5
        awayT = away ? awayT + min(dt, 0.1) : 0
        if awayT > 0.9 { awayT = 0; openMenu() }
    }

    // ดูแสงและภาพ
    #if !targetEnvironment(simulator)
    private func watch(_ f: ARFrame) {
        let now = CACurrentMediaTime(); guard now - watchAt > 0.5 else { return }
        let dt = min(1, now - watchAt); watchAt = now
        if let l = f.lightEstimate?.ambientIntensity { light += (l - light) * 0.4 }
        darkFor = light < 170 ? darkFor + dt : 0
        if darkFor > 4, prefs.hands { hint("dark", "แสงน้อยไป กล้องเห็นมือไม่ชัด ลองเปิดไฟเพิ่ม") }
        if finder.failures > 40 { hint("fail", "ตัวจับมือสะดุด กำลังเริ่มใหม่") }
    }
    #endif
    /// แสงพอแล้วให้กล้องเปิดหน้ากล้องสั้นลง (1/100 วิ) มือที่ขยับเร็วจะเบลอน้อยลง ถ้ามืดหรือกล้องหลงทางก็คืนค่าเดิม
    private func sharpen() {
        #if !targetEnvironment(simulator)
        let now = CACurrentMediaTime()
        guard !wideOn, sharp < 2, readyAt > 0, now - readyAt > 4, let d = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
        let f = d.activeFormat, cap = CMTime(value: 1, timescale: 100), top = f.maxISO
        guard top > 0, CMTimeCompare(cap, f.minExposureDuration) > 0, CMTimeCompare(cap, f.maxExposureDuration) < 0 else { sharp = 2; return }
        func set(_ t: CMTime, _ to: Int) { guard (try? d.lockForConfiguration()) != nil else { sharp = 2; return }; d.activeMaxExposureDuration = t; d.unlockForConfiguration(); sharp = to; sharpAt = now }
        if sharp == 0, now - sharpAt > 8, d.iso < top * 0.3, light > 350, lostAt == 0 { set(cap, 1) }
        else if sharp == 1, lostAt > 0, now - sharpAt < 6 { set(.invalid, 2) }
        else if sharp == 1, d.iso > top * 0.7 || light < 220 { set(.invalid, 0) }
        #endif
    }
    /// บอกใบ้สั้นๆ เรื่องละไม่บ่อยกว่า 25 วินาที และไม่ทับข้อความที่ขึ้นอยู่
    private func hint(_ id: String, _ text: String, every: Double = 25) {
        let now = CACurrentMediaTime(); guard message.isEmpty, coach == nil, now - (tipAt[id] ?? -99) > every else { return }
        tipAt[id] = now; say(text, 4)
    }
    private func handHints(_ now: Double, _ r: HandBrain.Report?) {
        guard let h = logic.state else { closeFor = 0; edgeFor = 0; return }
        let dt = 1 / max(10, handRate); closeFor = r?.close ?? (h.far < 0.19) ? closeFor + dt : 0; edgeFor = r?.edge == true ? edgeFor + dt : 0
        if edgeFor > 1.6 { hint("edge", "เลื่อนมือเข้ามากลางภาพอีกนิด") }
        if closeFor > 1.5 { hint("close", "มือใกล้กล้องเกินไป ถอยออกอีกนิดจะแม่นขึ้น") }
    }
    /// จีบแล้วไม่โดนอะไรติดกันหลายครั้ง
    private func missed(_ now: Double) {
        void = now - voidAt < 5 ? void + 1 : 1; voidAt = now
        if void >= 3 { void = 0; hint("void", launcher.isOpen || panels.contains { !$0.bare } ? "เล็งให้จุดขาวอยู่บนปุ่มก่อน แล้วค่อยจีบ" : "ยังไม่มีหน้าต่าง หงายฝ่ามือเข้าหาตัวเพื่อเปิดหน้าแอป") }
    }
    /// สรุปสภาพระบบเป็นคำพูด ไว้ในหน้าตั้งค่า
    private var health: String {
        if !prefs.hands { return "ระบบมือปิดอยู่" }
        if heat > 0 { return heat == 2 ? "เครื่องร้อนมาก พักสักครู่" : "เครื่องเริ่มร้อน ลดงานให้แล้ว" }
        if light < 220 { return "แสงน้อย เปิดไฟเพิ่มแล้วจะจับมือแม่นขึ้น" }
        return logic.state == nil ? "พร้อมใช้ ยกมือขึ้นมาได้เลย" : "เห็นมือชัดดี"
    }

    // หน้าฝึกใช้มือ
    func startCoach() { if let p = panel(.coach) { close(p) }; closeMenu(); hudHidden = true; coach = Coach(now: CACurrentMediaTime(), pokeable: poking); open(.coach) }
    private func stepCoach(_ now: Double) {
        guard coach != nil else { return }
        let old = coach?.step
        if coach?.hand(logic.state ?? hands[1 - active].state, pinching: hands.contains { $0.pinching }, palm: palm.host != nil, now) == true { click(true); redraw(.coach) }
        if old == .pinch, let v = coach?.personal { prefs.personal = Double(v); HandLogic.personal = v }
        if now - coachAt > 0.65 { coachAt = now; coachBeat += 1; if carrying?.kind != .coach { redraw(.coach) } }
    }
}

extension WorldScene {
    private static var thumbs: [Int: UIImage] = [:]
    static func thumb(_ i: Int) -> UIImage? {
        if let t = thumbs[i] { return t }
        guard let cg = image("world\(i)_sky", "jpg") else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height); guard let c = cg.cropping(to: CGRect(x: w * 0.36, y: h * 0.27, width: w * 0.18, height: h * 0.27)) else { return nil }
        let info = all[i], f = UIGraphicsImageRendererFormat(); f.scale = 2
        let img = UIGraphicsImageRenderer(size: CGSize(width: 189, height: 146), format: f).image { x in
            UIImage(cgImage: c).draw(in: CGRect(x: 0, y: -18, width: 189, height: 146)); UIColor(hex: info.ground).setFill()
            let p = UIBezierPath(); p.move(to: CGPoint(x: 0, y: 118)); p.addQuadCurve(to: CGPoint(x: 189, y: 108), controlPoint: CGPoint(x: 90, y: 92)); p.addLine(to: CGPoint(x: 189, y: 146)); p.addLine(to: CGPoint(x: 0, y: 146)); p.close(); p.fill()
        }
        thumbs[i] = img; return img
    }
    static func trim() { thumbs = [:] }
}
