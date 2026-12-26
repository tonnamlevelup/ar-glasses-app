import UIKit

extension UIColor {
    convenience init(hex: UInt32, _ a: CGFloat = 1) { self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a) }
}

enum Kind: String, CaseIterable {
    case script, worlds, media, globe, clock, timer, weather, settings, photo, video, vr, web, keys, apps, coach
    var title: String {
        switch self {
        case .script: return "บทพูด"
        case .worlds: return "บรรยากาศ"
        case .media, .photo: return "รูปภาพ"
        case .video: return "วิดีโอ"
        case .globe: return "ลูกโลก"
        case .clock: return "นาฬิกา"
        case .timer: return "จับเวลา"
        case .weather: return "อากาศ"
        case .settings: return "ตั้งค่า"
        case .vr: return "แว่น VR"
        case .web: return "เว็บ"
        case .keys: return "แป้นพิมพ์"
        case .apps: return "แอป"
        case .coach: return "ฝึกใช้มือ"
        }
    }
    var icon: String {
        switch self {
        case .script: return "text.alignleft"
        case .worlds: return "mountain.2.fill"
        case .media, .photo: return "photo.fill"
        case .video: return "play.rectangle.fill"
        case .globe: return "globe.asia.australia.fill"
        case .clock: return "clock.fill"
        case .timer: return "stopwatch.fill"
        case .weather: return "cloud.sun.fill"
        case .settings: return "slider.horizontal.3"
        case .vr: return "eyeglasses"
        case .web: return "network"
        case .keys: return "keyboard.fill"
        case .apps: return "circle.hexagongrid.fill"
        case .coach: return "hand.point.up.left.fill"
        }
    }
    var tint: [UIColor] {
        switch self {
        case .script: return [UIColor(hex: 0x4CC38A), UIColor(hex: 0x1F7A5C)]
        case .worlds: return [UIColor(hex: 0xFF8FA3), UIColor(hex: 0x9B3E8C)]
        case .media, .photo, .video: return [UIColor(hex: 0xFFB45C), UIColor(hex: 0xE0533D)]
        case .globe: return [UIColor(hex: 0x4FC9DA), UIColor(hex: 0x1F5FA8)]
        case .clock: return [UIColor(hex: 0xFF9B54), UIColor(hex: 0xC9442E)]
        case .timer: return [UIColor(hex: 0xFF6F7D), UIColor(hex: 0xA92A56)]
        case .weather: return [UIColor(hex: 0x6CB8FF), UIColor(hex: 0x2F5FD0)]
        case .settings: return [UIColor(hex: 0xA7ACC4), UIColor(hex: 0x565B78)]
        case .vr: return [UIColor(hex: 0xB79CFF), UIColor(hex: 0x5B3FB8)]
        case .web: return [UIColor(hex: 0x7FA8FF), UIColor(hex: 0x4A46C9)]
        case .coach: return [UIColor(hex: 0xFFC46B), UIColor(hex: 0xE07A3E)]
        case .keys, .apps: return [UIColor(hex: 0x7F8CB8), UIColor(hex: 0x3D4668)]
        }
    }
    var size: CGSize {
        switch self {
        case .script: return CGSize(width: 640, height: 440)
        case .worlds: return CGSize(width: 640, height: 430)
        case .clock: return CGSize(width: 440, height: 270)
        case .timer: return CGSize(width: 440, height: 320)
        case .weather: return CGSize(width: 540, height: 390)
        case .settings: return CGSize(width: 640, height: 572)
        case .vr: return CGSize(width: 640, height: 578)
        case .web: return CGSize(width: 860, height: 560)
        case .keys: return CGSize(width: 820, height: 420)
        case .apps: return CGSize(width: 652, height: 398)
        case .coach: return CGSize(width: 640, height: 430)
        case .globe: return CGSize(width: 440, height: 84)
        case .media, .photo, .video: return CGSize(width: 640, height: 480)
        }
    }
}

/// ค่าที่ผู้ใช้ตั้งไว้ เก็บในเครื่อง
final class Prefs {
    static let shared = Prefs()
    private let d = UserDefaults.standard
    static let sample = "บทตัวอย่าง: สวัสดีครับคุณครูและกรรมการทุกท่าน\n\nวันนี้พวกเราขอนำเสนอแว่น AR ที่ช่วยให้ผู้พูดอ่านบทได้โดยไม่ต้องก้มมองกระดาษ\n\nหน้าต่างบทพูดปักอยู่กับที่ในห้อง ผู้พูดเดินไปมาได้ แล้วหันกลับมาอ่านต่อที่เดิม\n\nระบบใช้กล้องกับเซนเซอร์ร่วมกันเพื่อรู้ตำแหน่งของตัวเรา และดูมือจากภาพกล้องเพื่อรับคำสั่ง\n\nขอบคุณครับ"
    var script: String { get { d.string(forKey: "script") ?? Prefs.sample } set { d.set(newValue, forKey: "script") } }
    var speed: Double { get { d.object(forKey: "speed") as? Double ?? 22 } set { d.set(min(60, max(8, newValue)), forKey: "speed") } }
    var gaze: Bool { get { d.object(forKey: "gaze") as? Bool ?? false } set { d.set(newValue, forKey: "gaze") } }
    var hands: Bool { get { d.object(forKey: "hands") as? Bool ?? true } set { d.set(newValue, forKey: "hands") } }
    /// หน้าต่างเปิดมาในระยะเอื้อมให้แตะด้วยนิ้ว และเคยบอกวิธีไปแล้วกี่ครั้ง
    var touch: Bool { get { d.object(forKey: "touch") as? Bool ?? true } set { d.set(newValue, forKey: "touch") } }
    var touchTold: Int { get { d.integer(forKey: "touchTold") } set { d.set(newValue, forKey: "touchTold") } }
    /// วาดแยกให้ตาซ้ายขวาคนละภาพ ปิดเองถ้าเคยทำให้แอปล้ม
    var pair: Bool { get { d.object(forKey: "pair") as? Bool ?? true } set { d.set(newValue, forKey: "pair") } }
    var occlusion: Bool { get { d.object(forKey: "occlusion") as? Bool ?? true } set { d.set(newValue, forKey: "occlusion") } }
    var sens: Double { get { d.object(forKey: "sens") as? Double ?? 1 } set { d.set(newValue, forKey: "sens") } }
    /// เคยผ่านหน้าฝึกใช้มือแล้ว และแต้มต่อเวลาจีบของคนนี้
    var coached: Bool { get { d.bool(forKey: "coached") } set { d.set(newValue, forKey: "coached") } }
    var personal: Double { get { min(2, max(0, d.double(forKey: "personal"))) } set { d.set(newValue, forKey: "personal") } }
    /// ใช้ตัวจับมือ AI (ปิด = ใช้ของ Apple) จำนวนครั้งที่เปิดแล้วแอปดับ และขนาดมือที่เรียนรู้ไว้
    var brain: Bool { get { d.object(forKey: "brain") as? Bool ?? true } set { d.set(newValue, forKey: "brain") } }
    var brainTries: Int { get { d.integer(forKey: "brainTries") } set { d.set(newValue, forKey: "brainTries") } }
    var handScale: Double { get { min(1.2, max(0.8, d.object(forKey: "handScale") as? Double ?? 1)) } set { d.set(newValue, forKey: "handScale") } }
    /// ทุกค่าในหน้าตั้งค่าแว่น เก็บรวมกันเป็นก้อนเดียว
    var look: Fit.Look {
        get { if let l = lookNow { return l }; let l = d.data(forKey: "vrLook").flatMap { try? JSONDecoder().decode(Fit.Look.self, from: $0) } ?? Fit.Look(); lookNow = l; return l }
        set { lookNow = newValue; if let x = try? JSONEncoder().encode(newValue) { d.set(x, forKey: "vrLook") } }
    }
    private var lookNow: Fit.Look?
    /// จังหวะกล้องอัลตร้าไวด์ที่วัดไว้ (วินาที)
    var beat: Double? { get { d.object(forKey: "vrBeat") as? Double } set { d.set(newValue, forKey: "vrBeat") } }
    /// รุ่นที่เคยเปิดกล้องอัลตร้าไวด์กลับให้เองแล้ว
    var wideTry: Int { get { d.integer(forKey: "wideTry") } set { d.set(newValue, forKey: "wideTry") } }
    var dwell: Bool { get { d.object(forKey: "dwell") as? Bool ?? true } set { d.set(newValue, forKey: "dwell") } }
    var stride: Double { get { d.object(forKey: "stride") as? Double ?? 1 } set { d.set(newValue, forKey: "stride") } }
    /// ความมืดของห้องจริง 0 = ปกติ
    var dim: Double { get { d.object(forKey: "dim") as? Double ?? 0.3 } set { d.set(newValue, forKey: "dim") } }
    var safe: Double { get { d.object(forKey: "safe") as? Double ?? 2 } set { d.set(newValue, forKey: "safe") } }
}

/// อากาศจริงจาก Open-Meteo (ไม่ต้องสมัคร) ของกรุงเทพฯ
struct Weather {
    var temp = 0.0, code = 0, high = 0.0, low = 0.0, rain = 0, hours: [(String, Double, Int)] = []
    static func text(_ c: Int) -> String {
        switch c { case 0: return "ท้องฟ้าแจ่มใส"; case 1, 2: return "มีเมฆบางส่วน"; case 3: return "เมฆมาก"; case 45, 48: return "มีหมอก"; case 51...57: return "ฝนปรอย"; case 61...67, 80...82: return "ฝนตก"; case 95...99: return "พายุฝนฟ้าคะนอง"; default: return "มีเมฆ" }
    }
    static func dark(_ hour: Int) -> Bool { hour < 6 || hour >= 18 }
    static func icon(_ c: Int, night: Bool = false) -> String {
        switch c { case 0: return night ? "moon.stars.fill" : "sun.max.fill"; case 1, 2: return night ? "cloud.moon.fill" : "cloud.sun.fill"; case 3: return "cloud.fill"; case 45, 48: return "cloud.fog.fill"; case 51...67, 80...82: return "cloud.rain.fill"; case 95...99: return "cloud.bolt.rain.fill"; default: return "cloud.fill" }
    }
    private struct R: Decodable {
        struct C: Decodable { let temperature_2m: Double; let weather_code: Int }
        struct H: Decodable { let time: [String]; let temperature_2m: [Double]; let weather_code: [Int] }
        struct D: Decodable { let temperature_2m_max: [Double]; let temperature_2m_min: [Double]; let precipitation_probability_max: [Int?] }
        let current: C; let hourly: H; let daily: D
    }
    static func load() async -> Weather? {
        guard let u = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=13.7563&longitude=100.5018&current=temperature_2m,weather_code&hourly=temperature_2m,weather_code&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=Asia%2FBangkok&forecast_days=2") else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(from: u), let r = try? JSONDecoder().decode(R.self, from: data) else { return nil }
        var w = Weather(temp: r.current.temperature_2m, code: r.current.weather_code, high: r.daily.temperature_2m_max.first ?? 0, low: r.daily.temperature_2m_min.first ?? 0, rain: (r.daily.precipitation_probability_max.first ?? 0) ?? 0)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Bangkok") ?? .current
        let now = cal.component(.hour, from: Date())
        for k in stride(from: now + 1, to: min(now + 16, r.hourly.time.count), by: 3) where w.hours.count < 5 { w.hours.append((String(r.hourly.time[k].suffix(5)), r.hourly.temperature_2m[k], r.hourly.weather_code[k])) }
        return w
    }
}
