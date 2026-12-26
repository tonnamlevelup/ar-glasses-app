#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

constexpr sampler glassSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear, max_anisotropy(8));

// ตัวหนังสือเลื่อน: custom = (จุดเริ่ม v, ช่วง v ที่เห็น, 0, 0) ขอบบนล่างจางหาย
[[visible]]
void scrollSurface(realitykit::surface_parameters params)
{
    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float4 k = params.uniforms().custom_parameter();
    float v = k.x + uv.y * k.y;
    half4 t = params.textures().base_color().sample(glassSampler, float2(uv.x, clamp(v, 0.0, 1.0)));
    half a = t.a * half(step(0.0, v) * step(v, 1.0));
    a *= half(smoothstep(0.0, 0.10, uv.y) * smoothstep(1.0, 0.82, uv.y));
    params.surface().set_base_color(half3(0.0h));
    params.surface().set_emissive_color(t.rgb);
    params.surface().set_opacity(a);
}

// หน้าเว็บที่กำลังเลื่อน: ภาพถ่ายหน้าเว็บมาช้ากว่าจอ จึงเลื่อนภาพใหม่กับภาพก่อนหน้ามาต่อกันให้ขยับทุกเฟรม
// custom = (เลื่อนภาพใหม่, เลื่อนภาพก่อน, แถบบนที่ตรึง, แถบล่างที่ตรึง) เป็นสัดส่วนของความสูง
[[visible]]
void pageSurface(realitykit::surface_parameters params)
{
    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float4 k = params.uniforms().custom_parameter();
    float2 dx = dfdx(uv), dy = dfdy(uv);
    float top = k.z, low = 1.0 - k.w, a = uv.y + k.x, b = uv.y + k.y;
    bool pinned = uv.y < top || uv.y > low, inNow = a >= top && a <= low, inOld = b >= top && b <= low;
    float now = pinned ? uv.y : clamp(a, top, low), old = clamp(b, top, low);
    half3 c = params.textures().base_color().sample(glassSampler, float2(uv.x, now), gradient2d(dx, dy)).rgb;
    half3 p = params.textures().custom().sample(glassSampler, float2(uv.x, old), gradient2d(dx, dy)).rgb;
    params.surface().set_base_color(half3(0.0h));
    params.surface().set_emissive_color(pinned || inNow || !inOld ? c : p);
    params.surface().set_opacity(1.0h);
}

// ไอคอนแอป: custom = (ความทึบ, ความเบลอ) ใช้ให้ไอคอนจางและเบลอตอนเลื่อนพ้นขอบ
[[visible]]
void iconSurface(realitykit::surface_parameters params)
{
    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float4 k = params.uniforms().custom_parameter();
    half4 t = params.textures().base_color().sample(glassSampler, uv, bias(k.y));
    params.surface().set_base_color(half3(0.0h));
    params.surface().set_emissive_color(t.rgb);
    params.surface().set_opacity(t.a * half(k.x));
}

// เฟรมวิดีโอในหน้าเว็บ: ตัดส่วนที่เลื่อนพ้นหน้าต่างออก custom = (เริ่มเห็น, สิ้นสุดที่เห็น)
[[visible]]
void filmSurface(realitykit::surface_parameters params)
{
    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float4 k = params.uniforms().custom_parameter();
    if (uv.y < k.x || uv.y > k.y) { discard_fragment(); }
    params.surface().set_base_color(half3(0.0h));
    params.surface().set_emissive_color(params.textures().base_color().sample(glassSampler, uv).rgb);
    params.surface().set_opacity(1.0h);
}

// รอยนิ้วบนหน้าต่าง: custom = (ระยะนิ้วถึงแผ่นเป็นเมตร, แรงกด, ทิศของนิ้ว, คลื่นตอนแตะ) แผ่นนี้กว้าง 200 มม.
[[visible]]
void haloSurface(realitykit::surface_parameters params)
{
    float2 uv = params.geometry().uv0();
    float4 k = params.uniforms().custom_parameter();
    float2 q = (uv - 0.5) * 200.0; // มิลลิเมตร แกน y ขึ้น
    float g = clamp(k.x / 0.15, 0.0, 1.0), soft = max(fwidth(q.x), 0.12), r = length(q);
    // เงานิ้ว: แสงมาจากซ้ายบน นิ้วยิ่งห่างเงายิ่งเลื่อนออก เบลอ และจาง
    float2 dir = float2(cos(k.z), sin(k.z)), s = q - float2(0.22, -0.38) * k.x * 1000.0;
    float along = clamp(dot(s, dir), 0.0, 75.0), blur = 3.0 + k.x * 190.0;
    float d = length(s - dir * along) - 7.5;
    float shade = (1.0 - smoothstep(-blur, blur, d)) * 0.55 * pow(1.0 - g, 1.3) * (1.0 - smoothstep(30.0, 75.0, along)) * (1.0 - smoothstep(70.0, 98.0, r)) * (k.z < 50.0 ? 1.0 : 0.0);
    // วงแหวน: กว้างแล้วหดลงมาพอดีปลายนิ้ว มีขอบเข้มให้เห็นบนหน้าเว็บสีขาว
    float R = mix(9.5, 30.0, pow(g, 0.8)) - k.y * 0.8, w = mix(0.95, 0.6, g) + k.y * 0.55, a = pow(1.0 - g, 0.9);
    float ring = (1.0 - smoothstep(w - soft, w + soft, abs(r - R))) * a, rim = (1.0 - smoothstep(w, w + 1.6, abs(r - R))) * a * 0.45;
    float disc = (1.0 - smoothstep(R - soft, R + soft, r)) * (0.10 * a + 0.30 * k.y);
    float W = 9.5 + 26.0 * k.w, wave = k.w < 1.0 ? (1.0 - smoothstep(1.4 - k.w - soft, 1.4 - k.w + soft, abs(r - W))) * (1.0 - k.w) * 0.8 : 0.0;
    float white = max(max(ring, disc), wave), dark = max(shade, rim), alpha = 1.0 - (1.0 - white) * (1.0 - dark);
    params.surface().set_base_color(half3(0.0h));
    params.surface().set_emissive_color(half3(half(white / max(alpha, 1e-4))));
    params.surface().set_opacity(half(alpha));
}

// ปุ่มที่กำลังจม: ตัดเฉพาะกรอบของปุ่มจากแผ่นมาวาดซ้ำ custom = (ซ้าย, บน, กว้าง, สูง) เป็นสัดส่วนของแผ่น
[[visible]]
void pieceSurface(realitykit::surface_parameters params)
{
    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float4 k = params.uniforms().custom_parameter();
    params.surface().set_base_color(half3(0.0h));
    params.surface().set_emissive_color(params.textures().base_color().sample(glassSampler, k.xy + uv * k.zw).rgb);
    params.surface().set_opacity(1.0h);
}
