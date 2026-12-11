#include <metal_stdlib>
using namespace metal;

struct BeautifyShaderUniforms {
    uint2 size;
    float4 baseLab;        // L, a, b, warpAmp
    float4 lobePosRad[5];  // x, y, rx, ry in top-left UV [0, 1]
    float4 lobeLab[5];     // L, a, b, weight
    float4 fxParams;       // grainAmp, vignetteAmp, ditherAmp, seed
    float4 keyLight;       // x, y, intensity, radius
};

// Display P3 / sRGB OETF (linear -> encoded)
static inline float3 linearToDisplayP3(float3 c) {
    float3 clamped = max(c, float3(0.0));
    float3 low = 12.92 * clamped;
    float3 high = 1.055 * pow(clamped, float3(1.0 / 2.4)) - 0.055;
    return select(high, low, clamped <= float3(0.0031308));
}

// OKLab -> CIE XYZ (D65) -> Linear Display P3
static inline float3 oklabToLinearDisplayP3(float3 lab) {
    float l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
    float m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
    float s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;

    float l = l_ * l_ * l_;
    float m = m_ * m_ * m_;
    float s = s_ * s_ * s_;

    // LMS -> Linear sRGB (Björn Ottosson's exact OKLab inverse)
    float3 linSRGB = float3(
        +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
    );

    // Linear sRGB -> Linear Display P3 (exact inverse of Swift M_p3_to_srgb)
    float3 linP3 = float3(
        0.8225927 * linSRGB.x + 0.1775340 * linSRGB.y,
        0.0331996 * linSRGB.x + 0.9667835 * linSRGB.y,
        0.0170853 * linSRGB.x + 0.0723957 * linSRGB.y + 0.9103014 * linSRGB.z
    );

    return linP3;
}

// Interleaved Gradient Noise (Jimenez 2014) — high-frequency blue-noise-like pattern
static inline float interleavedGradientNoise(float2 coord) {
    return fract(52.9829189 * fract(dot(coord, float2(0.06711056, 0.00583715))));
}

// Fast decorrelated hash for organic micro-grain
static inline float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

kernel void beautifyOKLabGradient(
    texture2d<float, access::write> outTex [[texture(0)]],
    constant BeautifyShaderUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.size.x || gid.y >= u.size.y) {
        return;
    }

    float2 fSize = float2(max(u.size.x, 1u), max(u.size.y, 1u));
    float2 coord = float2(gid) + 0.5;
    float2 uv = coord / fSize;

    // Smooth dual-octave harmonic domain warp breaks linear edges into silk-like contours
    float warp = u.baseLab.w;
    float2 wuv = uv;
    wuv.x += warp * sin(uv.y * 3.6 + 0.55) + warp * 0.42 * cos((uv.x + uv.y) * 4.3);
    wuv.y += warp * cos(uv.x * 3.4 - 0.45) + warp * 0.42 * sin((uv.x - uv.y) * 3.9);

    // Perimeter-weighted Gaussian lobes in OKLab space
    float3 labSum = u.baseLab.xyz * 0.26;
    float wSum = 0.26;

    for (int i = 0; i < 5; ++i) {
        float2 d = (wuv - u.lobePosRad[i].xy) / max(u.lobePosRad[i].zw, float2(0.05));
        float w = u.lobeLab[i].w * exp(-1.65 * dot(d, d));
        labSum += u.lobeLab[i].xyz * w;
        wSum += w;
    }

    float3 lab = labSum / max(wSum, 0.0001);

    // Optional soft studio key-light sheen
    if (u.keyLight.z != 0.0) {
        float2 kd = (uv - u.keyLight.xy) / max(u.keyLight.w, 0.1);
        float kw = exp(-1.8 * dot(kd, kd));
        lab.x += u.keyLight.z * kw;
    }

    // Subtle edge vignette for natural optical framing
    float2 centered = uv - float2(0.5, 0.5);
    lab.x -= u.fxParams.y * dot(centered, centered);

    // Convert OKLab -> Linear Display P3 -> Display P3 OETF
    float3 linP3 = oklabToLinearDisplayP3(lab);
    float3 p3 = linearToDisplayP3(linP3);

    // Apply triangular IGN dither (eliminates 8-bit banding) + subtle film grain
    float2 np = coord + float2(u.fxParams.w, u.fxParams.w * 1.37);
    float ign1 = interleavedGradientNoise(np);
    float ign2 = interleavedGradientNoise(np + float2(17.0, 31.0));
    float triDither = (ign1 + ign2 - 1.0) * u.fxParams.z;

    // Slightly soft-filtered micro grain so it feels like matte glass rather than harsh salt-and-pepper
    float g0 = hash12(np);
    float g1 = hash12(np + float2(1.0, 0.0));
    float g2 = hash12(np + float2(0.0, 1.0));
    float grain = ((g0 * 0.5 + g1 * 0.25 + g2 * 0.25) - 0.5) * 2.0 * u.fxParams.x;

    // Gentle shadow/highlight taper on grain so deep blacks and pure whites stay clean
    float lumaMask = smoothstep(0.02, 0.14, lab.x) * (1.0 - 0.35 * smoothstep(0.88, 1.0, lab.x));
    p3 = clamp(p3 + float3(triDither + grain * lumaMask), 0.0, 1.0);

    outTex.write(float4(p3, 1.0), gid);
}
