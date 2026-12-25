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
    float encode;     // 1 = ต้นทางเป็นสีเชิงเส้น ต้องแปลงกลับ
    float hand;       // 1/ระยะมือ, 0 = ไม่มีมือ
    float debug;      // 1 = แสดงความลึก ใช้ตรวจในตัวจำลอง
    int count;        // จำนวนหน้าต่าง
    int ground;       // 1 = มีระนาบพื้นต่อท้ายรายการ
    int scene;        // 1 = มีของที่ไม่ใช่หน้าต่าง (ฉาก ลูกโลก) ต้องอ่านความลึกจากภาพ
    int pad2;
};

// หน้าต่างหนึ่งบานในพิกัดของตัวมันเอง: จุดกล้อง และแกนขวา/บน/หน้า ของกล้อง (w = ครึ่งกว้าง, ครึ่งสูง)
struct StereoPlane { float4 origin, right, up, forward; };

// 1/ระยะ ที่เส้นนี้ชนหน้าต่าง (0 = ไม่ชน)
static float hitPlane(constant StereoPlane &q, float2 t, float eye) {
    float3 o = q.origin.xyz + q.right.xyz * eye, v = q.right.xyz * t.x - q.up.xyz * t.y + q.forward.xyz;
    if (abs(v.z) < 1e-5) return 0.0; // เห็นได้ทั้งด้านหน้าและด้านหลัง
    float s = -o.z / v.z; float2 at = o.xy + v.xy * s;
    return s > 0.05 && abs(at.x) < q.origin.w && abs(at.y) < q.right.w ? 1.0 / s : 0.0;
}
// หน้าต่างบานที่อยู่ใกล้ที่สุดบนเส้นนี้ (-1 = ไม่มี)
static int topPlane(constant StereoPlane *planes, int count, float2 t, float eye, thread float &inv) {
    int k = -1; inv = 0.0;
    for (int i = 0; i < count; i++) { float z = hitPlane(planes[i], t, eye); if (z > inv) { inv = z; k = i; } }
    return k;
}
static float inverseDistance(float d, float2 proj) { return clamp((d + proj.x) / max(proj.y, 1e-6), 0.0, 6.0); }

// แบ่งจอเป็นสองตา: ดัดภาพชดเชยเลนส์ แล้วเลื่อนแต่ละจุดตามความลึกจริง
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
    float2 lens = float2(p.size.x * 0.5 + side * p.lensMM * 0.5 / p.mmPerPx, p.size.y * 0.5);
    float2 d = (xy - lens) * p.mmPerPx / p.eyeMM;
    float r2 = dot(d, d);
    float2 t = d * (1.0 + 0.34 * r2 + 0.55 * r2 * r2) / p.zoom;   // ค่าความโค้งของแว่นแบบ Cardboard รุ่น 2
    float eye = side * p.ipd * 0.5;

    // หาว่าจุดนี้ของตาข้างนี้ตรงกับจุดไหนในภาพกลาง ไล่จากใกล้ไปไกล
    float inv = 0.0;
    // หน้าต่าง: ยิงเส้นจากตาข้างนี้ไปหาระนาบโดยตรง ได้ความลึกเป๊ะและขอบคม
    int own = topPlane(planes, p.count, t, eye, inv);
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
    if (own < 0 && inv <= 0.0 && p.ground == 1) inv = hitPlane(planes[p.count], t, eye);
    float2 at = float2(t.x + eye * inv, t.y);
    // จุดที่ตาข้างนี้เห็นแต่ภาพกลางถูกบานอื่นบัง: เลื่อนไปหยิบสีข้างๆ ที่เป็นของชิ้นเดียวกัน จะได้ไม่เกิดขอบซ้อน
    if (p.count > 0 && p.ipd > 0.0) {
        float z; const float hop = 0.006;
        if (topPlane(planes, p.count, at, 0.0, z) != own) {
            for (int i = 1; i <= 24; i++) {
                float2 a = float2(at.x + hop * float(i), at.y), b = float2(at.x - hop * float(i), at.y);
                if (topPlane(planes, p.count, a, 0.0, z) == own) { float2 far = float2(a.x + 0.035, a.y); at = own < 0 && topPlane(planes, p.count, far, 0.0, z) < 0 ? far : a; break; }
                if (topPlane(planes, p.count, b, 0.0, z) == own) { float2 far = float2(b.x - 0.035, b.y); at = own < 0 && topPlane(planes, p.count, far, 0.0, z) < 0 ? far : b; break; }
            }
        }
    }
    float2 uv = 0.5 + at / (2.0 * p.tanHalf);
    float2 edge = smoothstep(float2(0.0), float2(0.035), uv) * smoothstep(float2(0.0), float2(0.035), 1.0 - uv);
    float3 c = src.sample(smooth, uv).rgb * edge.x * edge.y;
    c = clamp(c, 0.0, 1.0);
    if (p.debug > 0.5) c = float3(inv / 2.0, inverseDistance(depth.sample(point, uv), p.proj) / 2.0, c.b * 0.3);
    if (p.encode > 0.5) c = select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
    if (p.hand > 0.0) {
        float2 h = 0.5 + float2(t.x + eye * p.hand, t.y) / (2.0 * p.tanHalf);
        float4 g = hand.sample(smooth, h);
        c = c * (1.0 - g.a) + g.rgb;
    }
    out.write(float4(c, 1.0), id);
}
