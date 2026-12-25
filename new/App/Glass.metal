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
