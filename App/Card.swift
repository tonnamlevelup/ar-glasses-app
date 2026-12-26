import simd

/// ภาพทดสอบของตัววาด: แผ่นเทากลางภาพ จุดขาวมุมขวาบน และช่องแดงในแผ่นเทาค่อนไปซ้ายล่าง
/// อ่านกลับมาแล้วรู้ว่าเครื่องนี้วาดขึ้นจริงไหม สีออกมาถูกไหม มุมกว้างเท่าที่สั่งไหม และภาพกลับด้านไหม
struct Card: Sendable, Equatable {
    static let width = 256, height = 192
    /// แผ่นเทากินครึ่งภาพทั้งสองแกน จุดขาวอยู่สามในสี่ของทางไปมุมขวาบน
    static let share: Float = 0.5, dot: Float = 0.75, red: Float = -0.25
    /// มุมที่ได้จริงเทียบกับที่สั่ง (tan) ติดลบ = ภาพกลับด้านในแกนนั้น
    var scale = SIMD2<Float>(1, 1)
    /// ตัววาดแปลงสีเป็นของจอมาให้แล้วชั้นหนึ่ง ไม่ต้องแปลงซ้ำ
    var raw = false
    /// สีออกมาเป็นของจอ P3 (แดงล้วนมีเขียวปน) ต้องแปลงกลับ ไม่อย่างนั้นสีจะซีด
    var p3 = false
    /// พื้นหลังโปร่งใสจริง
    var clear = true

    /// px = สี bgra เรียงจากมุมซ้ายบน strict = ต้องเห็นจุดขาวด้วย (เฟรมแรกๆ ของอาจยังโหลดไม่ครบ) nil = ยังวาดไม่ขึ้น
    init?(_ px: UnsafePointer<UInt8>, _ w: Int, _ h: Int, strict: Bool) {
        func at(_ x: Int, _ y: Int) -> Int { Int(px[(min(h - 1, max(0, y)) * w + min(w - 1, max(0, x))) * 4 + 1]) }
        let grey = at(w / 2, h / 2); guard grey > 24 else { return nil }
        func run(_ dx: Int, _ dy: Int) -> Int { var n = 0, x = w / 2, y = h / 2; while x >= 0, y >= 0, x < w, y < h, abs(at(x, y) - grey) < 30 { n += 1; x += dx; y += dy }; return n }
        let across = Float(run(1, 0) + run(-1, 0) - 1) / Float(w), down = Float(run(0, 1) + run(0, -1) - 1) / Float(h)
        if across > 0.2, across < 0.95, down > 0.2, down < 0.95 { scale = SIMD2(Card.share / across, Card.share / down) }
        if abs(scale.x - 1) < 0.02 { scale.x = 1 }; if abs(scale.y - 1) < 0.02 { scale.y = 1 } // คลาดแค่ขอบพิกเซล
        raw = grey > 160; clear = px[(4 * w + 4) * 4 + 3] < 40
        let x = Int(Float(w) * (0.5 + 0.5 * Card.dot / scale.x)), y = Int(Float(h) * (0.5 - 0.5 * Card.dot / scale.y)), l = w - 1 - x, b = h - 1 - y
        let seen = [(at(x, y), Float(1), Float(1)), (at(x, b), 1, -1), (at(l, y), -1, 1), (at(l, b), -1, -1)].max { $0.0 < $1.0 }!
        if seen.0 > 200, seen.0 > grey + 30 { scale *= SIMD2(seen.1, seen.2) } else if strict { return nil }
        let i = (Int(Float(h) * (0.5 - 0.5 * Card.red / scale.y)) * w + Int(Float(w) * (0.5 + 0.5 * Card.red / scale.x))) * 4, green = Int(px[i + 1])
        if px[i + 2] > 150, green < 150 { p3 = green > 25 } else if strict { return nil }
    }
}
