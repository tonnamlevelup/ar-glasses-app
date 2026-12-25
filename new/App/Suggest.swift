import UIKit

/// เดาคำที่กำลังพิมพ์ จากคำที่ใช้บ่อยก่อน แล้วเสริมด้วยพจนานุกรมภาษาอังกฤษของ iOS
@MainActor enum Suggest {
    struct Pick { let show: String, add: String }
    private static let thai = """
    สวัสดี สวัสดีครับ สวัสดีค่ะ ขอบคุณ ขอบคุณครับ ขอบคุณค่ะ ครับ ค่ะ คะ ขอ ขอโทษ ของ เขา เข้า เข้าใจ ความ ความรู้ ความหมาย คือ คน คนไทย คำ คำแปล คำถาม คำตอบ คิด ค้นหา ใคร ควร ครู ครั้ง ข่าว ข่าววันนี้ ข้อมูล ข้อสอบ
    วิธี วิธีทำ วิธีใช้ วิทยาศาสตร์ วันนี้ วันพรุ่งนี้ วันหยุด วัน เวลา ว่า วีดีโอ วิดีโอ เว็บ
    ทำ ทำไม ทำงาน ทำอย่างไร ที่ ที่ไหน ที่เที่ยว ที่สุด ทาง ทั้ง ทุก ทุกวัน เท่าไหร่ เที่ยว โทรศัพท์ ไทย ท้องฟ้า ทดลอง ทฤษฎี
    อะไร อย่างไร อย่าง อยู่ อยาก อยากรู้ อาหาร อากาศ อากาศวันนี้ อ่าน ออก ออนไลน์ อังกฤษ อีก เอา เอไอ อุปกรณ์ อธิบาย
    การ การบ้าน การทำงาน การเรียน การแข่งขัน การทดลอง กับ กัน ก็ กำลัง กิน กรุงเทพ กีฬา เกม เกี่ยวกับ เก่ง แก้ แก้ไข กล้อง
    เรา เรียน เรื่อง เริ่ม รู้ รู้จัก รูป รูปภาพ รัก รถ ร้าน ร้านอาหาร ราคา ระบบ รายงาน แรก โรงเรียน โรงพยาบาล
    ไป ไหม ไหน ไม่ ไม่รู้ ไม่ได้ ไม่มี ให้ ใช้ ใช้งาน ใช่ ใหม่ ใน ได้ ใจ ใหญ่ ไฟ ไอเดีย
    มา มาก มี มือ มือถือ เมื่อ เมื่อไหร่ แม่ เมือง ม้า ไมโครโฟน มหาวิทยาลัย
    นี้ นี่ นั้น น้ำ น้ำตก น้อย นัก นักเรียน นาน นะ นะครับ นะคะ เนื้อหา นำเสนอ เน็ต
    พูด พิมพ์ เพลง เพลงใหม่ เพื่อ เพื่อน เพราะ พ่อ พี่ พวก พร้อม พรุ่งนี้ พยากรณ์อากาศ แพง โพสต์
    ภาพ ภาษา ภาษาไทย ภาษาอังกฤษ ภูเขา ภายใน
    บ้าน บอก บาง บาท บทพูด บทความ เบอร์ แบบ แบตเตอรี่ บทเรียน
    ประเทศ ประเทศไทย ประวัติ ประโยชน์ ปัญหา ปี เป็น เปิด แปล แปลภาษา ปิด ปลา แปลก โปรแกรม
    ผม ผล ผลไม้ ผู้ ผู้ใช้ ผ่าน แผนที่ ผลการทดลอง ผิด
    ฝน ฟัง ฟรี ฟ้า ฟุตบอล เฟซบุ๊ก
    จะ จาก จริง จำ จำนวน จัด จังหวัด เจอ ใจดี จอ จบ
    ชอบ ช่วย ช่วยด้วย ชื่อ ชีวิต ชั้น ชุด เชียงใหม่ เช้า ช้าง ช่อง
    ซื้อ ซ้าย ซอฟต์แวร์ ซ่อม
    ดู ดูหนัง ดี ดีมาก เด็ก เดิน เดือน ด้วย ดาวน์โหลด ดาว โดย ได้ไหม ดวงอาทิตย์
    ต้อง ต้องการ ตอน ตอนนี้ ตาม ตัว ตัวอย่าง ตลาด ตารางเรียน แต่ เตรียม ตั้งค่า ตอบ ต่อไป ต้นไม้
    ถ้า ถาม ถึง ถูก ถ่ายรูป แถว ถนน
    และ แล้ว แล้วก็ ลอง ลง ลูก เล่น เล่นเกม เลข เลย เล็ก โลก ละคร
    สามารถ สนุก สร้าง สอน สอบ ส่ง สวย สี สุด สุขภาพ สูตร สูตรอาหาร เสียง แสดง แสง เสร็จ ใส่ สมาร์ตโฟน สั่ง
    หา หาย หน้า หน้าต่าง หนัง หนังสือ หลาย หลัง หมา หัวข้อ เห็น เหมือน เหตุผล หรือ หยุด ห้อง หิว
    ยัง ยังไง ยาก ง่าย งาน เงิน แว่น แว่นตา แว่น AR ยูทูบ เย็น
    โครงงาน โครงงานวิทยาศาสตร์ คอมพิวเตอร์ คณิตศาสตร์ คลิป แข่ง แข่งขัน ขาย เขียน ขึ้น ขวา ข้าว ข้าวผัด ใครคือ คำนวณ เครื่อง
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    private static let english = """
    the that this they there then to today tomorrow time think thing things thank thanks thailand translate travel three
    a about after again all also always am an and any app apps are as ask at ai apple android ar
    be because been before best better between big book both but buy by bangkok build browser
    can call camera car change check code come computer could create cheap chat click color
    day did do does done down download dog data design dinner different
    each easy email english even every example explain exam
    facebook fast find first food football for free friend from fun film flight
    game get give go going good google got great glasses github guide
    had hand happy has have he hello help her here hey hi him his home hot hotel how house history
    i if image in instagram into is it its idea information internet install iphone ios
    job just join
    keep key keyboard kind know
    language last late learn let life light like list listen live long look lot love lyrics laptop
    make map math me mean meaning meet message model more most movie much music my mobile make
    name near need never new news next nice night no not now number netflix
    of off ok old on one online only open or order other our out over
    paper part people phone photo picture place play please price problem project put python present presentation
    question questions quick quest quiz
    read really recipe right room run research report robot
    said same say school science search see send she should show simple site sky small so some song start stop story student study sure swift
    table take talk teacher tell test text than use used using up us
    very video view visit vision virtual vr
    wait want was watch water way we weather web website week well were what when where which while who why wifi will with word words work world would write
    year yes you your youtube yesterday
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    private static let checker = UITextChecker()

    static func next(_ text: String, thai isThai: Bool, limit: Int = 4) -> [Pick] {
        var out: [Pick] = [], used = Set<String>()
        func put(_ show: String, _ add: String) { if out.count < limit, !add.isEmpty, used.insert(show.lowercased()).inserted { out.append(Pick(show: show, add: add)) } }
        let token = String(text.reversed().prefix { $0.isASCII && $0.isLetter }.reversed())
        if !token.isEmpty {
            let low = token.lowercased()
            for w in english where w.count > low.count && w.hasPrefix(low) { put(token + w.dropFirst(low.count), String(w.dropFirst(low.count)) + " ") }
            if out.count < limit, low.count > 1 {
                for w in checker.completions(forPartialWordRange: NSRange(location: 0, length: (low as NSString).length), in: low, language: "en_US") ?? [] where w.lowercased().hasPrefix(low) && !w.contains(" ") { put(token + w.dropFirst(low.count), String(w.dropFirst(low.count)) + " ") }
            }
            return out
        }
        // ภาษาไทยไม่เว้นวรรค: หาท้ายข้อความที่ยาวที่สุดซึ่งเป็นต้นคำของคำที่รู้จัก
        let tail = Array(text.unicodeScalars.suffix(14))
        if let l = tail.last, l.value >= 0x0E00, l.value < 0x0E80 {
            for n in stride(from: tail.count, to: 0, by: -1) {
                let part = Array(tail.suffix(n))
                for w in thai { let u = Array(w.unicodeScalars); if u.count > n, u.starts(with: part) { var rest = ""; rest.unicodeScalars.append(contentsOf: u.dropFirst(n)); put(w, rest) } }
                if !out.isEmpty { return out }
            }
        }
        for w in isThai ? ["วิธีทำ", "คือ", "วันนี้", "ภาษาอังกฤษ"] : ["how ", "what ", "the ", "best "] { put(w.trimmingCharacters(in: .whitespaces), w) }
        return out
    }
}
