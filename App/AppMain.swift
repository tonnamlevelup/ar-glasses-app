import SwiftUI
import PhotosUI
import RealityKit
import WebKit

@main
struct ARGlassesApp: App {
    init() { Trace.start() }
    var body: some SwiftUI.Scene { WindowGroup { RootView().preferredColorScheme(.dark).persistentSystemOverlays(.hidden).statusBarHidden() } }
}

struct ARHost: UIViewRepresentable {
    let engine: Engine
    func makeUIView(context: Context) -> Stage { engine.stage }
    func updateUIView(_ v: Stage, context: Context) {}
}

/// ยืมเว็บตัวเดียวกันมาแสดงเต็มจอ เพื่อให้พิมพ์ด้วยคีย์บอร์ดของระบบได้
struct WebHost: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> UIView { let v = UIView(); web.frame = v.bounds; web.autoresizingMask = [.flexibleWidth, .flexibleHeight]; v.addSubview(web); return v }
    func updateUIView(_ v: UIView, context: Context) {}
}

struct Movie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { f in
            let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + f.file.pathExtension)
            try FileManager.default.copyItem(at: f.file, to: to); return Movie(url: to)
        }
    }
}

struct RootView: View {
    @StateObject private var engine = Engine()
    @State private var item: PhotosPickerItem?
    @State private var text = ""
    @State private var address = ""
    @State private var fell = Trace.past != nil

    var body: some View {
        ZStack {
            ARHost(engine: engine).ignoresSafeArea()
            if engine.vr { VROverlay(engine: engine) } else { VStack(spacing: 10) {
                if !engine.message.isEmpty {
                    Text(engine.message).font(.callout.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 18).padding(.vertical, 10).modifier(Glassy()).padding(.top, 14).padding(.horizontal, 20).transition(.opacity).allowsHitTesting(false)
                }
                Spacer()
                if !engine.hudHidden {
                    HStack(spacing: 6) {
                        bar("เมนู", "square.grid.2x2.fill") { engine.toggleMenu() }
                        bar("รูปภาพ", "photo.on.rectangle") { engine.wantPicker = true }
                        bar("โหมด VR", "eyeglasses") { engine.setVR(true) }
                        bar("ฝึกมือ", "hand.point.up.left") { engine.startCoach() }
                        bar("ซ่อน", "chevron.down") { engine.hudHidden = true; engine.say("แตะที่ว่างเพื่อเรียกแถบปุ่มกลับมา", 3) }
                    }.padding(6).modifier(Glassy()).padding(.bottom, 16).transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: engine.hudHidden).animation(.easeOut(duration: 0.25), value: engine.message) }
        }
        .photosPicker(isPresented: $engine.wantPicker, selection: $item, matching: .any(of: [.images, .videos]))
        .onChange(of: item) { _, new in
            guard let new else { return }
            item = nil
            Task {
                if let m = try? await new.loadTransferable(type: Movie.self) { engine.add(video: m.url) }
                else if let d = try? await new.loadTransferable(type: Data.self), let i = UIImage(data: d) { engine.add(image: i) }
                else { engine.say("เปิดไฟล์นี้ไม่ได้ ลองเลือกไฟล์อื่น") }
            }
        }
        .alert("รอบก่อนแอปปิดเอง", isPresented: $fell) {
            Button("คัดลอกรายงาน") { UIPasteboard.general.string = Trace.past }
            Button("ปิด", role: .cancel) {}
        } message: { Text(Trace.wideFell ? "ล้มตอนเปิดกล้องอัลตร้าไวด์ รอบนี้โหมดแว่นจะใช้กล้องปกติให้ก่อน กดคัดลอกรายงานแล้ววางส่งให้คนทำแอปได้เลย" : "กดคัดลอกรายงานแล้ววางส่งให้คนทำแอปได้เลย") }
        .alert("ไปที่เว็บ", isPresented: $engine.wantAddress) {
            TextField("ค้นหา หรือพิมพ์ชื่อเว็บ", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("ไป") { engine.web?.go(address); address = "" }
            Button("ยกเลิก", role: .cancel) { address = "" }
        }
        .fullScreenCover(isPresented: $engine.wantTyping, onDismiss: { engine.parkWeb() }) {
            NavigationStack {
                Group { if let w = engine.web { WebHost(web: w.web).ignoresSafeArea(edges: .bottom) } }
                    .navigationTitle("พิมพ์บนจอ แล้วกดเสร็จ").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("เสร็จ") { engine.wantTyping = false } } }
            }
        }
        .sheet(isPresented: $engine.wantEditor) {
            NavigationStack {
                TextEditor(text: $text).font(.title3).padding(.horizontal, 12).navigationTitle("แก้บทพูด").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("ยกเลิก") { engine.wantEditor = false } }
                        ToolbarItem(placement: .confirmationAction) { Button("บันทึก") { Prefs.shared.script = text; engine.wantEditor = false; engine.scriptChanged() } }
                    }
            }.onAppear { text = Prefs.shared.script }
        }
        .task {
            #if targetEnvironment(simulator)
            engine.demo(ProcessInfo.processInfo.environment["DEMO"] ?? "menu")
            #endif
        }
    }
    private func bar(_ t: String, _ i: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Label(t, systemImage: i).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize().padding(.horizontal, 11).frame(height: 44).contentShape(Capsule()) }.buttonStyle(.plain).foregroundStyle(.white)
    }
}

/// ข้อความในแว่นต้องขึ้นทั้งสองตา และมีปุ่มออกตรงกลางระหว่างเลนส์
struct VROverlay: View {
    @ObservedObject var engine: Engine
    var body: some View {
        ZStack(alignment: .top) {
            // วางตรงกลางเลนส์พอดี ไม่ใช่กลางครึ่งจอ ไม่อย่างนั้นสองตาจะเห็นเป็นภาพซ้อน
            GeometryReader { g in
                let native = Double(UIScreen.main.nativeScale), mm = 25.4 * native / (native > 2.5 ? 460 : 326), look = Prefs.shared.look
                let near = look.deep ? look.gap / 2000 * look.eye * look.zoom : 0, half = (look.lens / 2 - near) / mm, lift = look.lift / 2 / mm // เท่ากับลอยอยู่ห่าง 1 เมตร
                let x = Double(g.size.width) / 2, y = Double(g.size.height) * 0.74 - look.high / mm
                if !engine.message.isEmpty { ForEach([-1.0, 1.0], id: \.self) { s in note.position(x: x + s * half, y: y - s * lift) } }
            }.ignoresSafeArea().allowsHitTesting(false)
            Button { engine.setVR(false) } label: { Label("ออก", systemImage: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.9)).padding(.horizontal, 12).frame(height: 36).background(.white.opacity(0.16), in: Capsule()).padding(8).contentShape(Rectangle()) }.buttonStyle(.plain)
        }
    }
    private var note: some View {
        Text(engine.message).font(.system(size: 12, weight: .semibold)).multilineTextAlignment(.center).padding(.horizontal, 10).padding(.vertical, 6).background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 12)).frame(width: 190)
    }
}

/// กระจกของระบบ: iOS 26 ใช้แบบใหม่ รุ่นก่อนหน้าใช้แบบฝ้า
struct Glassy: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.glassEffect(.regular, in: .capsule) }
        else { content.background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.7)) }
    }
}
