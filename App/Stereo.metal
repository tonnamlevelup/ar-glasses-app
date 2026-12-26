#include <metal_stdlib>
using namespace metal;

struct StereoParams {
    float2 size;      // ขนาดจอ (พิกเซล)
    float2 tanHalf;   // tan ครึ่งมุมมองของภาพต้นทาง
    float2 proj;      // P[2][2], P[3][2] ใช้แปลงค่าความลึกเป็นเมตร
    float mmPerPx;
    float lensMM;     // ระยะห่างระหว่างเลนส์
    float eyeMM;      // ระยะจากจอถึงเลนส์
    float zoom;
    float ipd;        // ระยะห่างตา (เมตร) 0 = ไม่มีมิติ
    float encode;     // 1 = ต้นทางเป็นสีเชิงเส้น ต้องแปลงกลับ 2 = เชิงเส้นและเป็นสีของจอ P3
    float hand;       // 1/ระยะมือ, 0 = ไม่มีมือ
    float debug;      // 1 = แสดงความลึก ใช้ตรวจในตัวจำลอง
    int count;        // จำนวนหน้าต่าง
    int ground;       // 1 = มีระนาบพื้นต่อท้ายรายการ
    int scene;        // 1 = มีของที่ไม่ใช่หน้าต่าง (ฉาก ลูกโลก) ต้องอ่านความลึกจากภาพ
    int glue;         // 1 = เส้นขอบมือติดไปกับมือจริงในภาพกล้อง
    float2 bend;      // ความโค้งของเลนส์
    float lift;       // ภาพตาขวาสูงกว่าตาซ้าย (มม.) แก้ภาพเหลื่อมบนล่าง
    float back;       // 1/ระยะ ของภาพห้องจริง
    float tint;       // แก้ขอบรุ้งจากเลนส์พลาสติก เลนส์ยิ่งโค้งยิ่งต้องแก้มาก
    float crisp;      // เร่งความคม
    float4 turn0;     // การหันหัวตั้งแต่ถ่ายภาพจนถึงตอนขึ้นจอ (เมทริกซ์หมุนสามแถว)
    float4 turn1;
    float4 turn2;
    int test;         // ลายสำหรับปรับแว่น: 1 เส้นตั้ง 2 เส้นนอน 3 ตาราง
    float high;       // เลื่อนภาพทั้งสองตาขึ้น (มม.)
};

// หน้าต่างหนึ่งบานในพิกัดของตัวมันเอง: จุดกล้อง และแกนขวา/บน/หน้า ของกล้อง (w = ครึ่งกว้าง, ครึ่งสูง, รัศมีมุมมน, 1 = แผ่นทึบ)
struct StereoPlane { float4 origin, right, up, forward; };

// 1/ระยะ ที่เส้นนี้ชนหน้าต่าง (0 = ไม่ชน) grow = เผื่อขอบซ้ายขวา (หน่วย tan) ตาสองข้างต่างกันแค่แนวนอน ขอบบนล่างจึงไม่ต้องเผื่อ
static float hitPlane(constant StereoPlane &q, float2 t, float eye, float grow, float rim) {
    float3 o = q.origin.xyz + q.right.xyz * eye, v = q.right.xyz * t.x - q.up.xyz * t.y + q.forward.xyz;
    if (abs(v.z) < 1e-5) return 0.0; // เห็นได้ทั้งด้านหน้าและด้านหลัง
    float s = -o.z / v.z, l = s * length(q.right.xyz), pad = q.forward.w * rim * l;
    float2 at = abs(o.xy + v.xy * s) - float2(q.origin.w + grow * l, q.right.w) - pad;
    if (s <= 0.05 || at.x >= 0.0 || at.y >= 0.0) return 0.0;
    float r = q.up.w + pad; float2 c = max(at + r, float2(0.0)); // มุมมนไม่ใช่ของบานนี้ ต้องเห็นบานที่อยู่ข้างหลัง
    return dot(c, c) > r * r ? 0.0 : 1.0 / s;
}
// หน้าต่างบานที่อยู่ใกล้ที่สุดบนเส้นนี้ (-1 = ไม่มี) skip = ข้ามบานนี้
static int topPlane(constant StereoPlane *planes, int count, float2 t, float eye, float grow, float rim, int skip, thread float &inv) {
    int k = -1; inv = 0.0;
    for (int i = 0; i < count; i++) { if (i == skip) continue; float z = hitPlane(planes[i], t, eye, grow, rim); if (z > inv) { inv = z; k = i; } }
    return k;
}
static float3 encoded(float3 c) { return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }
// RealityKit วาดในขอบเขตสีของจอ P3 ส่วนจอของเราเป็น sRGB ถ้าไม่แปลงสีจะซีด (เชิงเส้นทั้งคู่)
static float3 fromP3(float3 c) { return clamp(float3(dot(c, float3(1.2249, -0.2247, 0.0)), dot(c, float3(-0.0420, 1.0419, 0.0)), dot(c, float3(-0.0197, -0.0786, 1.0979))), 0.0, 1.0); }
static float inverseDistance(float d, float2 proj) { return clamp((d + proj.x) / max(proj.y, 1e-6), 0.0, 6.0); }

// เฉลี่ยสี่จุดในพื้นที่ของหนึ่งพิกเซล ตัวหนังสือจะเรียบไม่เป็นหยัก
static float3 soft(texture2d<float, access::sample> src, float2 uv, float2 e) {
    constexpr sampler smooth(coord::normalized, address::clamp_to_zero, filter::linear);
    float2 a = float2(e.x, e.y * 0.4), b = float2(-e.x * 0.4, e.y);
    return (src.sample(smooth, uv + a).rgb + src.sample(smooth, uv - a).rgb + src.sample(smooth, uv + b).rgb + src.sample(smooth, uv - b).rgb) * 0.25;
}
// เส้นสว่างขอบนุ่ม หนาครึ่งหนึ่ง = w
static float bar(float d, float w, float px) { return 1.0 - smoothstep(w - px, w + px, abs(d)); }

// แบ่งจอเป็นสองตา: ดัดภาพชดเชยเลนส์ หมุนตามหัว แล้วเลื่อนแต่ละจุดตามความลึกจริง
kernel void stereoWarp(texture2d<float, access::sample> src [[texture(0)]],
                       depth2d<float, access::sample> depth [[texture(1)]],
                       texture2d<float, access::sample> hand [[texture(2)]],
                       texture2d<float, access::write> out [[texture(3)]],
                       constant StereoParams &p [[buffer(0)]],
                       constant StereoPlane *planes [[buffer(1)]],
                       uint2 id [[thread_position_in_grid]])
{
    if (float(id.x) >= p.size.x || float(id.y) >= p.size.y) return;
    constexpr sampler smooth(coord::normalized, address::clamp_to_zero, filter::linear);
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 xy = float2(id) + 0.5;
    float side = xy.x >= p.size.x * 0.5 ? 1.0 : -1.0;
    float2 lens = float2(p.size.x * 0.5 + side * p.lensMM * 0.5 / p.mmPerPx, p.size.y * 0.5 - (side * p.lift * 0.5 + p.high) / p.mmPerPx);
    float2 d = (xy - lens) * p.mmPerPx / p.eyeMM;
    float r2 = dot(d, d), bow = 1.0 + p.bend.x * r2 + p.bend.y * r2 * r2;
    float2 look = d * bow / p.zoom;                               // ทิศที่ตาข้างนี้มองผ่านเลนส์
    float px = p.mmPerPx / p.eyeMM * bow / p.zoom;                // ความกว้างของหนึ่งพิกเซลในหน่วยเดียวกัน
    float eye = side * p.ipd * 0.5;

    // ลายสำหรับปรับแว่น แต่ละตาเห็นคนละครึ่ง จะได้รู้ว่าสองภาพตรงกันหรือยัง
    if (p.test > 0) {
        float2 a = float2(look.x + eye * p.back, look.y); float v = 0.0;
        if (p.test == 1) v = side * a.y > 0.015 && abs(a.y) < 0.24 ? bar(a.x, 0.006, px) : 0.0;
        if (p.test == 2) v = side * a.x > 0.015 && abs(a.x) < 0.34 ? bar(a.y, 0.006, px) : 0.0;
        if (p.test == 3) { float2 g = abs(fract(a / 0.12 + 0.5) - 0.5) * 0.12; v = abs(a.x) < 0.605 && abs(a.y) < 0.485 ? max(bar(g.x, 0.0024, px), bar(g.y, 0.0024, px)) : 0.0; }
        float3 c = p.test == 3 ? float3(v) : (side < 0.0 ? float3(1.0, 0.72, 0.25) : float3(0.35, 0.85, 1.0)) * v;
        // คำแนะนำขึ้นตาซ้ายข้างเดียวตอนวัดเส้น ถ้าขึ้นสองตา ตาจะรวมภาพจากตัวหนังสือแทน แล้ววัดไม่ได้
        if (p.hand > 0.0 && (p.test == 3 || side < 0.0)) { float4 g = hand.sample(smooth, 0.5 + a / (2.0 * p.tanHalf)); c = c * (1.0 - g.a) + g.rgb; }
        out.write(float4(c, 1.0), id);
        return;
    }

    // หัวหันไปแล้วตั้งแต่ตอนถ่ายภาพ: หมุนกลับ ห้องจะอยู่นิ่ง ไม่ไหลตามหัว
    float3 ray = float3(look.x, look.y, 1.0), now = float3(dot(p.turn0.xyz, ray), dot(p.turn1.xyz, ray), dot(p.turn2.xyz, ray));
    float2 t = now.xy / max(now.z, 0.05);

    // หาว่าจุดนี้ของตาข้างนี้ตรงกับจุดไหนในภาพกลาง ไล่จากใกล้ไปไกล
    float inv = 0.0;
    // หน้าต่าง: ยิงเส้นจากตาข้างนี้ไปหาระนาบโดยตรง ได้ความลึกเป๊ะและขอบคม
    int own = topPlane(planes, p.count, t, eye, 0.0, 0.0, -1, inv);
    // ของอื่น (พื้น ต้นไม้ ลูกโลก): ใช้ค่าความลึกที่เรนเดอร์ไว้
    if (p.ipd > 0.0 && own < 0 && p.scene == 1) {
        const int N = 14; const float top = 3.6, stepv = top / float(N);
        for (int i = 0; i < N; i++) {
            float guess = top - stepv * (float(i) + 0.5);
            float2 g = float2(t.x + eye * guess, t.y);
            if (any(abs(g) > p.tanHalf)) continue;
            float z = inverseDistance(depth.sample(point, 0.5 + g / (2.0 * p.tanHalf)), p.proj);
            if (z >= guess - stepv * 0.5) { inv = min(z, guess + stepv * 0.5); break; }
        }
    }
    if (own < 0 && inv <= 0.0 && p.ground == 1) inv = hitPlane(planes[p.count], t, eye, 0.0, 0.0);
    if (own < 0 && inv <= 0.0) inv = p.back; // ภาพห้องจริงจากกล้อง: วางไว้ระยะใกล้เคียงหน้าต่าง ตาไม่ต้องสลับโฟกัส
    float2 at = float2(t.x + eye * inv, t.y);
    // จุดที่ตาข้างนี้เห็นแต่ภาพกลางถูกบานอื่นบัง: หาขอบบานนั้น แล้วสะท้อนสีข้างๆ มาเติม รอยต่อจะเรียบ
    if (p.count > 0 && p.ipd > 0.0) {
        float z, grow = own < 0 ? 0.0025 : 0.0;
        if (topPlane(planes, p.count, at, 0.0, grow, 0.0, -1, z) != own) {
            float way = 0.0; const float hop = 0.008;
            for (int i = 1; i <= 16; i++) {
                float h = hop * float(i);
                if (topPlane(planes, p.count, float2(at.x + h, at.y), 0.0, grow, 0.0, -1, z) == own) { way = h; break; }
                if (topPlane(planes, p.count, float2(at.x - h, at.y), 0.0, grow, 0.0, -1, z) == own) { way = -h; break; }
            }
            if (way != 0.0) {
                float near = way - sign(way) * hop;
                for (int i = 0; i < 5; i++) { float m = (near + way) * 0.5; if (topPlane(planes, p.count, float2(at.x + m, at.y), 0.0, grow, 0.0, -1, z) == own) way = m; else near = m; }
                at.x += own < 0 ? way * 2.0 : way;
            }
        }
    }
    float2 k = 1.0 / (2.0 * p.tanHalf), uv = 0.5 + at * k, e = px * 0.3 * k;
    // เลนส์พลาสติกหักเหแสงแดงน้อยกว่าน้ำเงิน ขอบภาพจึงเป็นรุ้ง: เลื่อนสองสีนี้สวนไว้ก่อน
    float2 red = -0.0058 * p.tint * t * k, blue = 0.0100 * p.tint * t * k;
    float3 c = soft(src, uv, e);
    float3 wide = (src.sample(smooth, uv + float2(e.x * 3.6, 0.0)).rgb + src.sample(smooth, uv - float2(e.x * 3.6, 0.0)).rgb + src.sample(smooth, uv + float2(0.0, e.y * 3.6)).rgb + src.sample(smooth, uv - float2(0.0, e.y * 3.6)).rgb) * 0.25;
    float3 gain = (c - wide) * p.crisp;
    if (p.tint > 0.0) { c.r = soft(src, uv + red, e).r; c.b = soft(src, uv + blue, e).b; }
    c = clamp(c + gain, 0.0, 1.0);
    float2 edge = smoothstep(float2(0.0), float2(0.03), uv) * smoothstep(float2(0.0), float2(0.03), 1.0 - uv);
    c *= edge.x * edge.y;
    if (p.debug > 0.5) c = float3(inv / 2.0, inverseDistance(depth.sample(point, uv), p.proj) / 2.0, c.b * 0.3);
    if (p.encode > 1.5) c = fromP3(c);
    if (p.encode > 0.5) c = encoded(c);
    if (p.hand > 0.0) {
        float2 h = p.glue == 1 ? uv : 0.5 + float2(t.x + eye * p.hand, t.y) * k;
        float4 g = hand.sample(smooth, h), gr = hand.sample(smooth, h + red), gb = hand.sample(smooth, h + blue);
        c = c * (1.0 - float3(gr.a, g.a, gb.a)) + float3(gr.r, g.g, gb.b);
    }
    out.write(float4(c, 1.0), id);
}

// ───────────── โหมดกล้องอัลตร้าไวด์ ─────────────
// ห้องจริงมาจากกล้องโดยตรง ของในแอป (หน้าต่าง ฉาก) มาจาก RealityKit แบบพื้นหลังโปร่งใส
// สองชั้นนี้มีเวลาของตัวเอง จึงหมุนตามหัวแยกกัน ทั้งห้องและหน้าต่างจะนิ่ง
struct StereoRoom {
    float4 cam0;      // ทิศตอนขึ้นจอ -> ทิศตอนกล้องถ่ายภาพห้อง (เมทริกซ์หมุนสามแถว)
    float4 cam1;
    float4 cam2;
    float4 han0;      // ทิศตอนขึ้นจอ -> ทิศตอนที่เห็นมือ
    float4 han1;
    float4 han2;
    float2 k;         // ทิศ (tan) -> ตำแหน่งในภาพกล้อง ติดลบเมื่อถือกลับด้าน
    float2 mid;       // แกนเลนส์กล้องอยู่ตรงไหนของภาพ
    float2 off;       // กล้องเยื้องจากตา (เมตร)
    float light;      // ความสว่างของห้อง
    float fine;       // ความกว้างหนึ่งจุดของภาพกล้อง
    int hd;           // 1 = สูตรสี BT.709
    int clear;        // 1 = ภาพของแอปมีช่องโปร่งใส 0 = ไม่มี ต้องเดาจากความสว่าง
    int cut;          // 1 = เจาะหน้าต่างเป็นรูปมือ ให้เห็นมือจริง
    int full;         // 1 = อยู่ในฉากเสมือน ของในแอปทึบทั้งจอ
    float4 own0;      // มือแรกวางตามความลึกจริง: 1/ระยะ ของแต่ละจุดในภาพ = x + y·ขวา + z·ล่าง (w = 1 เปิดใช้)
    float4 own1;      // มือที่สอง
    float4 move;      // มือสองข้างเลื่อนไปแล้วเท่าไรตั้งแต่ภาพที่ตัดมา จนถึงภาพห้องล่าสุด (tan)
    int pair;         // 1 = ภาพของแอปวาดแยกให้ตาแต่ละข้างแล้ว ไม่ต้องเลื่อนหรือเติมอะไร
};
static float3 turned(float4 a, float4 b, float4 c, float3 v) { return float3(dot(a.xyz, v), dot(b.xyz, v), dot(c.xyz, v)); }
// ความทึบของหน้าต่างจากรูปทรงของมันเอง (มุมมน ขอบนุ่มหนึ่งจุด) ไม่ต้องพึ่งช่องโปร่งใสของภาพ ซึ่งบางเครื่องไม่มีให้ -1 = ไม่ใช่แผ่นทึบ
static float inside(constant StereoPlane &q, float2 t, float eye, float px) {
    if (q.forward.w < 0.5) return -1.0;
    float3 o = q.origin.xyz + q.right.xyz * eye, v = q.right.xyz * t.x - q.up.xyz * t.y + q.forward.xyz;
    float s = -o.z / v.z, r = q.up.w; float2 a = abs(o.xy + v.xy * s) - float2(q.origin.w, q.right.w) + r;
    float past = length(max(a, float2(0.0))) + min(max(a.x, a.y), 0.0) - r;
    return clamp(0.5 - past / max(px * s * length(q.right.xyz), 1e-6), 0.0, 1.0);
}
// ใกล้ขอบแผ่นให้อ่านสีจากข้างในหนึ่งพิกเซล ขอบจะไม่ดูดสีดำข้างนอกเข้ามา (หน่วย tan)
static float2 inward(constant StereoPlane &q, float2 t, float eye, float px) {
    float3 o = q.origin.xyz + q.right.xyz * eye, v = q.right.xyz * t.x - q.up.xyz * t.y + q.forward.xyz;
    float s = -o.z / v.z, l = length(q.right.xyz), m = px * 1.2 * s * l, r = max(q.up.w - m, 0.0);
    float2 at = o.xy + v.xy * s, c = abs(at) - float2(q.origin.w, q.right.w) + m + r, n = max(c, float2(0.0)); float over = length(n) - r;
    if (over <= 0.0) return float2(0.0);
    float2 go = -n / max(length(n), 1e-6) * over * sign(at); return float2(go.x * q.right.x, -go.y * q.up.y) / (s * l * l);
}
// สีของแอปหนึ่งจุด: แปลงเป็นสีของจอโดยไม่ให้ขอบโปร่งใสเพี้ยน body = ความทึบที่รู้แน่แล้ว
static float4 app(float4 q, float encode, int clear, float body) {
    float top = max(q.r, max(q.g, q.b));
    q.a = body >= 0.0 ? 1.0 : clear == 0 ? clamp(top * 24.0, 0.0, 1.0) : clamp(max(q.a, top), 0.0, 1.0);
    if (encode > 0.5 && q.a > 0.002) { float3 c = clamp(q.rgb / q.a, 0.0, 1.0); if (encode > 1.5) c = fromP3(c); q.rgb = encoded(c) * q.a; }
    return body >= 0.0 ? q * body : q;
}

// ของในแอปหนึ่งจุด: สีที่คูณความทึบแล้ว ความทึบแยกตามสี (ขอบรุ้งของเลนส์) เป็นของบานไหน และขอบบานกินจุดนี้แค่ไหน
struct AppLayer { float3 u; float3 a; int own; float body; };
static AppLayer layer(texture2d<float, access::sample> src, constant StereoParams &p, constant StereoRoom &m, constant StereoPlane *planes, float2 t, float eye, float px, int skip) {
    constexpr sampler smooth(coord::normalized, address::clamp_to_zero, filter::linear);
    AppLayer w; w.u = float3(0.0); w.a = float3(0.0);
    float inv = 0.0, fill = 0.0; bool see = true; float2 k = 1.0 / (2.0 * p.tanHalf);
    int own = topPlane(planes, p.count, t, eye, 0.0, px * 0.5, skip, inv);
    w.own = own; w.body = own >= 0 ? inside(planes[own], t, eye, px) : -1.0; bool solid = w.body >= 0.0; if (!solid && m.full == 1) w.body = 1.0;
    if (own < 0 && p.ground == 1) inv = hitPlane(planes[p.count], t, eye, 0.0, 0.0);
    if (own < 0 && inv <= 0.0) inv = p.back;
    float2 at = m.pair == 1 ? t : float2(t.x + eye * inv, t.y);
    if (m.pair == 0 && p.count > 0 && p.ipd > 0.0) {
        float z, grow = own < 0 ? 0.0025 : 0.0;
        if (topPlane(planes, p.count, at, 0.0, grow, 0.0, -1, z) != own) {
            float way = 0.0; const float hop = 0.006;
            for (int i = 1; i <= 16; i++) {
                float h = hop * float(i);
                if (topPlane(planes, p.count, float2(at.x + h, at.y), 0.0, grow, 0.0, -1, z) == own) { way = h; break; }
                if (topPlane(planes, p.count, float2(at.x - h, at.y), 0.0, grow, 0.0, -1, z) == own) { way = -h; break; }
            }
            if (way != 0.0) { // หาขอบให้ตรงเป๊ะ จุดที่ติดกันจะได้สีต่อเนื่องกัน
                float near = way - sign(way) * hop;
                for (int i = 0; i < 5; i++) { float c = (near + way) * 0.5; if (topPlane(planes, p.count, float2(at.x + c, at.y), 0.0, grow, 0.0, -1, z) == own) way = c; else near = c; }
            }
            // ข้างหลังเป็นห้องจริงซึ่งมีครบอยู่แล้ว เติมแค่เงาให้ต่อเนื่อง ถ้าไกลเกินไปก็ไม่ต้องเติม
            if (own < 0) { if (way == 0.0) see = false; else at.x += way * 2.0; } else { at.x += way; fill = way; }
        }
    }
    float2 uv = 0.5 + at * k, e = px * 0.3 * k, fr = -0.0058 * p.tint * t * k, fb = 0.0100 * p.tint * t * k;
    if (solid) uv += inward(planes[own], t, eye, px) * k;
    if (!see || (own < 0 && m.full == 0 && src.sample(smooth, uv).a <= 0.0)) return w;
    if (fill != 0.0) { // ส่วนของบานหลังที่บานหน้าบังไว้ ภาพกลางไม่มี ใช้สีเฉลี่ยของข้างๆ ดีกว่าลากตัวหนังสือเป็นเส้น
        float4 sum = float4(0.0); float side = fill > 0.0 ? 1.0 : -1.0;
        for (int i = 0; i < 20; i++) sum += app(src.sample(smooth, uv + float2(side * (float(i % 4) * 0.011 + 0.004), (float(i / 4) - 2.0) * 0.0075) * k), p.encode, m.clear, w.body);
        w.u = sum.rgb / 20.0; w.a = float3(sum.a / 20.0); return w;
    }
    float2 e1 = float2(e.x, e.y * 0.4), e2 = float2(-e.x * 0.4, e.y), far = e * 3.6;
    float4 q = app((src.sample(smooth, uv + e1) + src.sample(smooth, uv - e1) + src.sample(smooth, uv + e2) + src.sample(smooth, uv - e2)) * 0.25, p.encode, m.clear, w.body);
    float4 r = app((src.sample(smooth, uv + fr + e1) + src.sample(smooth, uv + fr - e1)) * 0.5, p.encode, m.clear, w.body), b = app((src.sample(smooth, uv + fb + e2) + src.sample(smooth, uv + fb - e2)) * 0.5, p.encode, m.clear, w.body);
    float4 v = app((src.sample(smooth, uv + float2(far.x, 0.0)) + src.sample(smooth, uv - float2(far.x, 0.0)) + src.sample(smooth, uv + float2(0.0, far.y)) + src.sample(smooth, uv - float2(0.0, far.y))) * 0.25, p.encode, m.clear, w.body);
    w.u = clamp(float3(r.r, q.g, b.b) + (q.rgb - v.rgb) * p.crisp * q.a, 0.0, 1.0); w.a = float3(r.a, q.a, b.a);
    if (m.full == 1) { float2 rim = smoothstep(float2(0.0), float2(0.03), uv) * smoothstep(float2(0.0), float2(0.03), 1.0 - uv); w.u *= rim.x * rim.y; }
    return w;
}

// ── มือจริงที่มีความลึกของตัวเอง ใช้ตอนนิ้วอยู่ใกล้หน้าต่าง ตาสองข้างจะเห็นนิ้วลอยเข้าหาแผ่นและแตะตรงกันพอดี
// มือเป็นแผ่นเรียบเอียงได้ แผ่นเรียบมี 1/ระยะ เป็นเส้นตรงในภาพ จึงย้อนหาจุดบนภาพมือได้ตรงๆ โดยไม่ต้องค้นหา
static float2 handSpot(float4 own, float2 t, float eye) { return float2((t.x + eye * (own.x + own.z * t.y)) / max(1.0 - eye * own.y, 0.3), t.y); }
// ทิศจากกล้อง -> จุดบนภาพมือ
static float2 ghostSpot(float4 own, float2 cam, float2 off) { return cam - off * ((own.x + dot(own.yz, cam)) / max(1.0 + dot(own.yz, off), 0.3)); }
// ภาพห้องก็มีมือติดมาด้วย ตรงนี้เป็นมือไหม (ช่องที่สามของภาพรูปมือกว้างกว่ามือจริงเล็กน้อย)
static float ghost(texture2d<float, access::sample> mask, constant StereoRoom &m, float2 cam, float2 k) {
    constexpr sampler smooth(coord::normalized, address::clamp_to_zero, filter::linear);
    float v = 0.0;
    if (m.own0.w > 0.5) v = max(v, mask.sample(smooth, 0.5 + ghostSpot(m.own0, cam - m.move.xy, m.off) * k).b);
    if (m.own1.w > 0.5) v = max(v, mask.sample(smooth, 0.5 + ghostSpot(m.own1, cam - m.move.zw, m.off) * k).b);
    return v;
}
// สีจากภาพกล้องหนึ่งจุด t = ทิศบนจอ ใช้แก้ขอบรุ้งของเลนส์ (นอกขอบภาพ = ดำ)
static float3 camera(texture2d<float, access::sample> luma, texture2d<float, access::sample> tone, constant StereoParams &p, constant StereoRoom &m, float2 uw, float2 t, float px) {
    constexpr sampler clampy(coord::normalized, address::clamp_to_edge, filter::linear);
    if (abs(uw.x - 0.5) >= 0.5 || abs(uw.y - 0.5) >= 0.5) return float3(0.0);
    float2 cr = -0.0058 * p.tint * t * m.k, cb = 0.0100 * p.tint * t * m.k, f = max(abs(px * 1.02 * m.k), float2(m.fine));
    float y = luma.sample(clampy, uw).r, yr = luma.sample(clampy, uw + cr).r, yb = luma.sample(clampy, uw + cb).r;
    float around = (luma.sample(clampy, uw + float2(f.x, 0.0)).r + luma.sample(clampy, uw - float2(f.x, 0.0)).r + luma.sample(clampy, uw + float2(0.0, f.y)).r + luma.sample(clampy, uw - float2(0.0, f.y)).r) * 0.25;
    float2 cc = tone.sample(clampy, uw).rg - 0.5;
    float3 c = m.hd == 1 ? float3(yr + 1.5748 * cc.y, y - 0.1873 * cc.x - 0.4681 * cc.y, yb + 1.8556 * cc.x) : float3(yr + 1.402 * cc.y, y - 0.344136 * cc.x - 0.714136 * cc.y, yb + 1.772 * cc.x);
    float2 rim = smoothstep(float2(0.0), float2(0.03), uw) * smoothstep(float2(0.0), float2(0.03), 1.0 - uw);
    return clamp(c + (y - around) * p.crisp, 0.0, 1.0) * (rim.x * rim.y * m.light);
}

kernel void stereoWide(texture2d<float, access::sample> src [[texture(0)]],
                       depth2d<float, access::sample> depth [[texture(1)]],
                       texture2d<float, access::sample> hand [[texture(2)]],
                       texture2d<float, access::write> out [[texture(3)]],
                       texture2d<float, access::sample> luma [[texture(4)]],
                       texture2d<float, access::sample> tone [[texture(5)]],
                       texture2d<float, access::sample> mask [[texture(6)]],
                       texture2d<float, access::sample> lumaH [[texture(7)]],
                       texture2d<float, access::sample> toneH [[texture(8)]],
                       texture2d<float, access::sample> srcR [[texture(9)]],
                       constant StereoParams &p [[buffer(0)]],
                       constant StereoPlane *planes [[buffer(1)]],
                       constant StereoRoom &m [[buffer(2)]],
                       device uint *probe [[buffer(3)]],
                       uint2 id [[thread_position_in_grid]])
{
    if (float(id.x) >= p.size.x || float(id.y) >= p.size.y) return;
    constexpr sampler smooth(coord::normalized, address::clamp_to_zero, filter::linear);
    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
    // บอกแอปว่าภาพนี้มีช่องโปร่งใสจริงไหม (1 = มี) ดูแค่ 48 จุด ทำครั้งเดียวต่อเฟรม
    if (id.x == 0 && id.y == 0) {
        float low = 1.0;
        for (int i = 0; i < 48; i++) low = min(low, src.sample(point, float2((float(i % 8) + 0.5) / 8.0, (float(i / 8) + 0.5) / 6.0)).a);
        probe[0] = low < 0.5 ? 1 : 2;
    }
    float2 xy = float2(id) + 0.5;
    float side = xy.x >= p.size.x * 0.5 ? 1.0 : -1.0;
    float2 lens = float2(p.size.x * 0.5 + side * p.lensMM * 0.5 / p.mmPerPx, p.size.y * 0.5 - (side * p.lift * 0.5 + p.high) / p.mmPerPx);
    float2 d = (xy - lens) * p.mmPerPx / p.eyeMM;
    float r2 = dot(d, d), bow = 1.0 + p.bend.x * r2 + p.bend.y * r2 * r2;
    float2 look = d * bow / p.zoom;
    float px = p.mmPerPx / p.eyeMM * bow / p.zoom, eye = side * p.ipd * 0.5;
    float3 ray = float3(look.x, look.y, 1.0);

    // ── หน้าต่างและของในแอป
    float3 now = turned(p.turn0, p.turn1, p.turn2, ray), u = float3(0.0), a = float3(0.0); float2 k = 1.0 / (2.0 * p.tanHalf);
    if (now.z > 0.05) {
        float2 t = now.xy / now.z; bool other = m.pair == 1 && side > 0.0; AppLayer top;
        if (other) top = layer(srcR, p, m, planes, t, eye, px, -1); else top = layer(src, p, m, planes, t, eye, px, -1);
        u = top.u; a = top.a;
        if (top.own >= 0 && top.body >= 0.0 && top.body < 1.0) {
            AppLayer low; if (other) low = layer(srcR, p, m, planes, t, eye, px, top.own); else low = layer(src, p, m, planes, t, eye, px, top.own); u += low.u * (1.0 - a); a += low.a * (1.0 - a); } // ขอบแผ่น: ผสมกับบานที่อยู่ข้างหลังจริงๆ
    }

    // ── มือ: เส้นขอบที่วาดทับ และช่องที่เจาะให้เห็นมือจริงหน้าหน้าต่าง (มือที่มีความลึกของตัวเองวาดทีหลังสุด)
    float4 over = float4(0.0); float3 h = turned(m.han0, m.han1, m.han2, ray); float2 ht = h.xy / max(h.z, 0.05); bool deep = p.hand > 0.0 && m.cut == 1 && m.own0.w + m.own1.w > 0.5;
    if (p.hand > 0.0) {
        float2 uh = 0.5 + (ht + float2(eye * (p.glue == 1 ? p.back : p.hand), 0.0)) * k;
        over = hand.sample(smooth, uh);
        if (m.cut == 1) {
            float3 g = mask.sample(smooth, uh).rgb; float hole = 1.0 - max(m.own0.w > 0.5 ? 0.0 : g.r, m.own1.w > 0.5 ? 0.0 : g.g); u *= hole; a *= hole;
            if (deep && g.b > 0.02) over = float4(0.0);
        }
    }

    // ── ห้องจริง (ข้ามถ้าหน้าต่างบังทึบอยู่แล้ว)
    float3 room = float3(0.0);
    float3 c0 = turned(m.cam0, m.cam1, m.cam2, ray); float2 rt = c0.xy / max(c0.z, 0.05);
    if (min(a.r, min(a.g, a.b)) < 0.995 && c0.z > 0.05) {
        float2 qc = rt + float2(eye * p.back, 0.0) + m.off * p.back, q0 = qc + ht - rt;
        // มือที่ติดมากับภาพห้องต้องหายไป เพราะวาดมือไว้ที่ความลึกจริงแล้ว สะท้อนฉากข้างๆ มาเติม
        if (deep && ghost(mask, m, q0, k) > 0.04) {
            float way = 0.0; const float hop = 0.013;
            for (int i = 1; i <= 26; i++) {
                float w = hop * float(i);
                if (ghost(mask, m, float2(q0.x + w, q0.y), k) <= 0.04) { way = w; break; }
                if (ghost(mask, m, float2(q0.x - w, q0.y), k) <= 0.04) { way = -w; break; }
            }
            qc.x += ghost(mask, m, float2(q0.x + way * 2.0, q0.y), k) <= 0.04 ? way * 2.0 : way;
        }
        room = camera(luma, tone, p, m, m.mid + qc * m.k, rt, px);
    }
    float3 c = clamp(room, 0.0, 1.0) * (1.0 - a) + u;
    c = c * (1.0 - over.a) + over.rgb;
    // ── มือจริงตามความลึก: มือที่ไกลกว่าก่อน
    if (deep && h.z > 0.05) {
        for (int i = 0; i < 2; i++) {
            bool one = (m.own0.x < m.own1.x) == (i == 0); float4 own = one ? m.own0 : m.own1; if (own.w < 0.5) continue;
            float2 q = handSpot(own, ht - (one ? m.move.xy : m.move.zw), eye), uh = 0.5 + q * k; float3 g = mask.sample(smooth, uh).rgb; float on = one ? g.r : g.g;
            if (on > 0.004) c = mix(c, camera(lumaH, toneH, p, m, m.mid + (q + m.off * (own.x + dot(own.yz, q))) * m.k, ht, px), on);
            if (g.b > 0.02) { float4 e = hand.sample(smooth, uh); c = c * (1.0 - e.a) + e.rgb; }
        }
    }
    out.write(float4(c, 1.0), id);
}
