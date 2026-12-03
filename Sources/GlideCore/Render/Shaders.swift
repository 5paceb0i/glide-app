// Metal shader source, compiled at runtime (keeps GlideCore free of bundle-resource lookups so the
// same framework works from the app and from command-line tools).
//
// One full-screen pass per output frame:
//   background (gradient/image) → drop shadow → rounded-rect content mask →
//   content = average over N shutter sub-samples of (screen under camera + cursor sprite) → ripples →
//   linear → sRGB encode + dither.
// All blending happens in linear light. The screen texture is *_srgb so sampling and mip generation
// are linear; the cursor sprite is premultiplied linear rgba16Float.

let glideShaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4 canvas;      // w, h, frameIndex, unused
    float4 content;     // x, y, w, h (output px)
    float4 look;        // cornerRadius, unused, unused, unused
    float4 bgBase;      // sRGB base colour, bgMode (0 mesh gradient, 1 image)
    float4 bgInfo;      // blob/stop count, grain amplitude, look scale (output px per 1080p px), linear?
    float4 bgBlob[4];   // mesh: x, y (canvas fractions), radius (fraction of height); linear: stop pos, dir x, dir y
    float4 bgBlobColor[4]; // sRGB rgb, strength
    float4 bgXform;     // image cover mapping: uv = p * xy + zw
    float4 src;         // srcW, srcH, maxMipLevel, sampleCount
    float4 zoom;        // canvas zoom at the frame time: scale, canvas centre x, y (unzoomed canvas px)
    float4 cursorInfo;  // hasCursor, source corner radius (src px; window recordings), upscale sharpening 0…1, unused
    float4 ripple[4];   // x, y (output px), radius, alpha
    float4 rippleInfo;  // count, ring width (px)
    float4 camRect;     // webcam bubble x, y, w, h (output px)
    float4 camInfo;     // enabled, corner radius (px), shadow radius (px), shadow opacity
    float4 camUV;       // crop: u0, v0, du, dv (du < 0 = mirrored)
    float4 keyRect;     // keystroke pill x, y, w, h (output px)
    float4 keyInfo;     // enabled, opacity
    float4 capRect;     // caption x, y, w, h (output px)
    float4 capInfo;     // enabled, opacity
    float4 shadowA;     // contact shadow: offset x, y, sigma (px), opacity
    float4 shadowB;     // ambient shadow: offset x, y, sigma (px), opacity
};

struct SubSample {
    float4 view;    // viewport origin x, y (source px), k = source px per output px, screen lod
    float4 cursor;  // sprite top-left x, y, w, h (output px)
    float4 extra;   // cursor lod, canvas zoom (1 = none)
    float4 rect;    // the recording's rect on the output: x, y, w, h (px)
};

struct VOut { float4 pos [[position]]; };

vertex VOut glideVertex(uint vid [[vertex_id]]) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
    return o;
}

static float3 srgbToLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

static float3 linearToSrgb(float3 c) {
    c = clamp(c, 0.0, 1.0);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

static float roundedRectSDF(float2 p, float4 r, float rad) {
    float2 h = r.zw * 0.5;
    float2 q = abs(p - (r.xy + h)) - h + rad;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - rad;
}

/// Signed distance (px, first-order) to a superellipse |x|^n + |y|^n = 1 filling rect `r`:
/// a squircle when the rect is square.
static float squircleSDF(float2 p, float4 r, float n) {
    float2 h = r.zw * 0.5;
    float2 a = max(abs(p - (r.xy + h)) / h, 1e-4);
    float2 an = pow(a, float2(n));
    float N = pow(an.x + an.y, 1.0 / n);
    // |grad N| in px: (a^(n-1) / N^(n-1)) / h per axis.
    float2 g = pow(a / N, float2(n - 1.0)) / h;
    return (N - 1.0) / max(length(g), 1e-6);
}

/// Webcam bubble outline: a negative radius means squircle.
static float camSDF(float2 p, float4 r, float rad) {
    return rad < 0.0 ? squircleSDF(p, r, 5.0) : roundedRectSDF(p, r, rad);
}

static float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Catmull-Rom bicubic with 9 bilinear taps (needs a linear-filtering sampler).
static float4 catmullRom(texture2d<float> tex, sampler s, float2 uv, uint lvl) {
    float2 size = float2(tex.get_width(lvl), tex.get_height(lvl));
    float2 samplePos = uv * size;
    float2 texPos1 = floor(samplePos - 0.5) + 0.5;
    float2 f = samplePos - texPos1;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    float2 w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2;
    float2 off12 = w2 / w12;
    float2 t0 = (texPos1 - 1.0) / size;
    float2 t3 = (texPos1 + 2.0) / size;
    float2 t12 = (texPos1 + off12) / size;
    float l = float(lvl);
    float4 r = 0.0;
    r += tex.sample(s, float2(t0.x,  t0.y),  level(l)) * w0.x  * w0.y;
    r += tex.sample(s, float2(t12.x, t0.y),  level(l)) * w12.x * w0.y;
    r += tex.sample(s, float2(t3.x,  t0.y),  level(l)) * w3.x  * w0.y;
    r += tex.sample(s, float2(t0.x,  t12.y), level(l)) * w0.x  * w12.y;
    r += tex.sample(s, float2(t12.x, t12.y), level(l)) * w12.x * w12.y;
    r += tex.sample(s, float2(t3.x,  t12.y), level(l)) * w3.x  * w12.y;
    r += tex.sample(s, float2(t0.x,  t3.y),  level(l)) * w0.x  * w3.y;
    r += tex.sample(s, float2(t12.x, t3.y),  level(l)) * w12.x * w3.y;
    r += tex.sample(s, float2(t3.x,  t3.y),  level(l)) * w3.x  * w3.y;
    return r;
}

// Magnifying: bicubic on level 0. Minifying: bicubic on the two nearest mip levels, blended
// (a sharper "tri-cubic" alternative to trilinear).
// Magnifying: bicubic plus contrast-adaptive sharpening (after AMD CAS), stronger the more the
// source is enlarged. Upscaled 1× sources (non-Retina displays) otherwise look soft; the adaptive
// weight keeps it from ringing on edges that are already high-contrast.
static float3 sampleMagnified(texture2d<float> tex, sampler s, float2 uv, float lod, float sharpen) {
    float3 c = clamp(catmullRom(tex, s, uv, 0).rgb, 0.0, 1.0);
    float strength = sharpen * clamp((-lod) / 1.2, 0.0, 1.0); // full at ≥ ~2.3× enlargement
    if (strength <= 0.001) return c;
    float2 texel = 1.0 / float2(tex.get_width(0), tex.get_height(0));
    float3 n = tex.sample(s, uv + float2(0.0, -texel.y), level(0.0)).rgb;
    float3 so = tex.sample(s, uv + float2(0.0, texel.y), level(0.0)).rgb;
    float3 e = tex.sample(s, uv + float2(texel.x, 0.0), level(0.0)).rgb;
    float3 w = tex.sample(s, uv + float2(-texel.x, 0.0), level(0.0)).rgb;
    float3 mn = min(c, min(min(n, so), min(e, w)));
    float3 mx = max(c, max(max(n, so), max(e, w)));
    float3 amp = sqrt(clamp(min(mn, 1.0 - mx) / max(mx, 1e-4), 0.0, 1.0));
    float3 wgt = -amp * strength / mix(8.0, 5.0, strength);
    return clamp((c + wgt * (n + so + e + w)) / (1.0 + 4.0 * wgt), 0.0, 1.0);
}

static float3 sampleScreen(texture2d<float> tex, sampler s, float2 uv, float lod, float maxLevel, float sharpen) {
    if (lod <= 0.0) return sampleMagnified(tex, s, uv, lod, sharpen);
    float l0 = min(floor(lod), maxLevel);
    float l1 = min(l0 + 1.0, maxLevel);
    float f = lod - floor(lod);
    float3 a = clamp(catmullRom(tex, s, uv, uint(l0)).rgb, 0.0, 1.0);
    if (f < 0.002 || l1 == l0) return a;
    float3 b = clamp(catmullRom(tex, s, uv, uint(l1)).rgb, 0.0, 1.0);
    return mix(a, b, f);
}

static float4 sampleCursor(texture2d<float> tex, sampler s, float2 uv, float lod) {
    if (lod <= 0.0) {
        float4 c = clamp(catmullRom(tex, s, uv, 0), 0.0, 1.0);
        c.rgb = min(c.rgb, c.a);
        return c;
    }
    return tex.sample(s, uv, level(lod));
}

fragment float4 glideFragment(VOut in [[stage_in]],
                              constant Uniforms& u [[buffer(0)]],
                              constant SubSample* subs [[buffer(1)]],
                              texture2d<float> screen [[texture(0)]],
                              texture2d<float> cursorTex [[texture(1)]],
                              texture2d<float> bgTex [[texture(2)]],
                              texture2d<float> camTex [[texture(3)]],
                              texture2d<float> keyTex [[texture(4)]],
                              texture2d<float> capTex [[texture(5)]],
                              sampler screenSampler [[sampler(0)]],
                              sampler mipSampler [[sampler(1)]]) {
    float2 p = in.pos.xy;
    // The point on the unzoomed canvas (background) under this output pixel.
    float2 q = u.zoom.yz + (p - 0.5 * u.canvas.xy) / max(u.zoom.x, 1.0);

    // Background (zoomed with the canvas; the grain stays at output-pixel size).
    float3 col;
    if (u.bgBase.w > 0.5) {
        col = bgTex.sample(mipSampler, q * u.bgXform.xy + u.bgXform.zw).rgb;
    } else {
        // Mesh gradient: soft gaussian glows over the base (blended in sRGB, like design tools),
        // then static film grain at 1080p-pixel size so it looks the same at any output size.
        float2 uv = float2(q.x / u.canvas.y, q.y / u.canvas.y); // height-normalised: round glows
        float aspect = u.canvas.x / u.canvas.y;
        float3 c = u.bgBase.rgb;
        int nb = int(u.bgInfo.x);
        if (u.bgInfo.w > 0.5) {
            // Linear gradient, CSS-style: the line spans corner to corner along the direction.
            float2 f = q / u.canvas.xy - 0.5;
            float2 dir = u.bgBlob[0].yz;
            float t = clamp(0.5 + dot(f, dir) / max(abs(dir.x) + abs(dir.y), 1e-3), 0.0, 1.0);
            c = u.bgBlobColor[0].rgb;
            for (int i = 1; i < nb; i++) {
                float a = u.bgBlob[i - 1].x, b = u.bgBlob[i].x;
                float k = clamp((t - a) / max(b - a, 1e-4), 0.0, 1.0);
                if (t >= a) c = mix(u.bgBlobColor[i - 1].rgb, u.bgBlobColor[i].rgb, k);
            }
        } else {
            for (int i = 0; i < nb; i++) {
                float2 d = uv - float2(u.bgBlob[i].x * aspect, u.bgBlob[i].y);
                float r = max(u.bgBlob[i].z, 1e-3);
                float w = exp(-dot(d, d) / (r * r) * 2.2) * u.bgBlobColor[i].w;
                c = mix(c, u.bgBlobColor[i].rgb, clamp(w, 0.0, 1.0));
            }
        }
        float2 g = floor(p / max(u.bgInfo.z, 0.25));
        float grain = (hash12(g) + hash12(g * 1.73 + 11.0) - 1.0) * u.bgInfo.y;
        col = srgbToLinear(clamp(c + grain, 0.0, 1.0));
    }

    float3 bgCol = col;

    // Per shutter sub-sample: drop shadow, rounded-rect content mask, screen + cursor. The rect
    // moves and scales with a canvas zoom, so its edge and shadow are motion-blurred too.
    int n = int(u.src.w);
    bool hasCursor = u.cursorInfo.x > 0.5;
    float srcRadius = u.cursorInfo.y;
    float2 srcSize = u.src.xy;
    float3 acc = 0.0;
    float covSum = 0.0;
    for (int i = 0; i < n; i++) {
        SubSample ss = subs[i];
        float z = max(ss.extra.y, 1.0);
        float rad = u.look.x * z;
        // Two shadow layers, each the rect's edge blurred by a gaussian (logistic approximation
        // of the gaussian CDF), multiplied into the background.
        float3 c = bgCol;
        for (int l = 0; l < 2; l++) {
            float4 L = l == 0 ? u.shadowA : u.shadowB;
            if (L.w <= 0.0) continue;
            float sd = roundedRectSDF(p - L.xy * z, ss.rect, rad);
            float sh = 1.0 / (1.0 + exp(min(1.702 * sd / max(L.z * z, 0.5), 60.0)));
            // Opacity as in design tools (black over the background in sRGB), applied in linear light.
            c *= pow(1.0 - L.w * sh, 2.2);
        }
        float cov = clamp(0.5 - roundedRectSDF(p, ss.rect, rad), 0.0, 1.0);
        if (cov > 0.0) {
            float2 srcPx = ss.view.xy + (p - ss.rect.xy) * ss.view.z;
            float3 sc = sampleScreen(screen, screenSampler, srcPx / srcSize, ss.view.w, u.src.z, u.cursorInfo.z);
            if (srcRadius > 0.0) {
                // A recorded window's rounded corners are transparent (black) in the capture: show the
                // background there, anti-aliased over ~1 output px.
                float wd = roundedRectSDF(srcPx, float4(0.0, 0.0, srcSize), srcRadius) / max(ss.view.z, 1e-3);
                sc = mix(bgCol, sc, clamp(0.5 - wd, 0.0, 1.0));
            }
            if (hasCursor) {
                float2 cuv = (p - ss.cursor.xy) / ss.cursor.zw;
                if (all(cuv >= 0.0) && all(cuv <= 1.0)) {
                    float4 cc = sampleCursor(cursorTex, mipSampler, cuv, ss.extra.x);
                    sc = cc.rgb + sc * (1.0 - cc.a);
                }
            }
            c = mix(c, sc, cov);
            covSum += cov;
        }
        acc += c;
    }
    col = acc / float(max(n, 1));

    // Click ripples, on the recording only.
    float covAvg = covSum / float(max(n, 1));
    if (covAvg > 0.0) {
        int rc = int(u.rippleInfo.x);
        for (int i = 0; i < rc; i++) {
            float4 r = u.ripple[i];
            float dist = abs(length(p - r.xy) - r.z);
            float ring = 1.0 - smoothstep(u.rippleInfo.y * 0.5 - 0.75, u.rippleInfo.y * 0.5 + 0.75, dist);
            col = mix(col, float3(1.0), ring * r.w * covAvg);
        }
    }

    // Webcam bubble (over everything; not motion-blurred: it doesn't move with the camera).
    if (u.camInfo.x > 0.5) {
        float CR = max(u.camInfo.z, 1.0);
        float csd = camSDF(p - float2(0.0, CR * 0.25), u.camRect, u.camInfo.y);
        float csh = 1.0 - smoothstep(-0.35 * CR, CR, csd);
        col *= 1.0 - u.camInfo.w * csh * csh;
        float cd = camSDF(p, u.camRect, u.camInfo.y);
        float ccov = clamp(0.5 - cd, 0.0, 1.0);
        if (ccov > 0.0) {
            float2 q = (p - u.camRect.xy) / u.camRect.zw;
            float2 uv = u.camUV.xy + q * u.camUV.zw;
            float lod = log2(max(u.camRect.z > 0.0 ? abs(u.camUV.z) * float(camTex.get_width()) / u.camRect.z : 1.0, 1.0));
            float3 cc = camTex.sample(mipSampler, uv, level(lod)).rgb;
            col = mix(col, cc, ccov);
        }
    }

    // Caption (premultiplied, like the keystroke pill), over the video.
    if (u.capInfo.x > 0.5) {
        float2 q = (p - u.capRect.xy) / u.capRect.zw;
        if (all(q >= 0.0) && all(q <= 1.0)) {
            float4 kc = capTex.sample(mipSampler, q);
            float a = kc.a * u.capInfo.y;
            if (kc.a > 0.0) col = mix(col, srgbToLinear(clamp(kc.rgb / kc.a, 0.0, 1.0)), a);
        }
    }

    // Keystroke pill (premultiplied), on top of everything.
    if (u.keyInfo.x > 0.5) {
        float2 q = (p - u.keyRect.xy) / u.keyRect.zw;
        if (all(q >= 0.0) && all(q <= 1.0)) {
            // sRGB-encoded premultiplied: un-premultiply, linearize, blend.
            float4 kc = keyTex.sample(mipSampler, q);
            float a = kc.a * u.keyInfo.y;
            if (kc.a > 0.0) col = mix(col, srgbToLinear(clamp(kc.rgb / kc.a, 0.0, 1.0)), a);
        }
    }

    // Encode to sRGB with ±1 LSB triangular dither (avoids gradient banding).
    float noise = hash12(p + u.canvas.z * 17.0) + hash12(p.yx * 1.37 + u.canvas.z * 7.0) - 1.0;
    return float4(linearToSrgb(col) + noise / 255.0, 1.0);
}
"""#
