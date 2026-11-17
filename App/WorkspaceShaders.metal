#include <metal_stdlib>
using namespace metal;

// Workspace backgrounds. Each is a SwiftUI colour effect over a flat rectangle and takes
// the same arguments, so the theme supplies the colours and one slider sets the strength:
//   size        pane size in points
//   time        seconds, already scaled by the motion-speed setting
//   strength    0…1, how far the effect lifts off the base colour
//   base        the theme's background
//   tintA/B     the theme's accent and second voice
//
// Everything shares one noise core: a quintic value noise, a rotated five-octave fBm, a
// ridged variant, a domain-warp helper and a fine-grained grain that breaks up banding.
// Structures are anti-aliased with smoothstep rather than hard steps so they hold up at
// Retina scale, and `finish` adds a soft vignette, a gentle highlight shoulder and grain.

static float hash11(float p) {
    return fract(sin(p * 127.1 + 311.7) * 43758.5453123);
}

static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float2 hash22(float2 p) {
    float n = hash21(p);
    return float2(n, hash21(p + n + 17.17));
}

static float3 hash32(float2 p) {
    return float3(hash21(p), hash21(p + 19.19), hash21(p + 47.31));
}

static float quintic(float t) {
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

static float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = float2(quintic(f.x), quintic(f.y));
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

/// Two correlated channels of noise, for warping without doubling the sample count by hand.
static float2 vnoise2(float2 p) {
    return float2(vnoise(p), vnoise(p + float2(31.7, 11.3)));
}

static float2 rotate2(float2 p, float angle) {
    float c = cos(angle), s = sin(angle);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

/// Five octaves, each rotated so the lattice never lines up with itself.
static float fbm(float2 p) {
    float value = 0.0;
    float amplitude = 0.52;
    float2 offset = float2(11.7, 5.3);
    for (int i = 0; i < 5; i++) {
        value += amplitude * vnoise(p);
        p = rotate2(p * 2.02, 0.61) + offset;
        offset = rotate2(offset, 0.37) * 1.13;
        amplitude *= 0.5;
    }
    return value;
}

/// Ridged fBm: folds the noise around its midpoint, which gives filaments rather than blobs.
static float fbmRidged(float2 p) {
    float value = 0.0;
    float amplitude = 0.55;
    for (int i = 0; i < 5; i++) {
        float n = 1.0 - abs(vnoise(p) * 2.0 - 1.0);
        value += amplitude * n * n;
        p = rotate2(p * 2.07, 0.43) + float2(7.1, 3.9);
        amplitude *= 0.52;
    }
    return value;
}

/// Three octaves, for masks that only need a soft edge.
static float fbmLight(float2 p) {
    float value = 0.0;
    float amplitude = 0.55;
    for (int i = 0; i < 3; i++) {
        value += amplitude * vnoise(p);
        p = rotate2(p * 2.01, 0.5) + float2(5.3, 9.1);
        amplitude *= 0.5;
    }
    return value;
}

/// Domain warp: pushes the sample point along a noise field so features fold into each other.
static float2 warped(float2 p, float amount, float2 drift) {
    float2 q = vnoise2(p * 0.85 + drift);
    float2 r = vnoise2(p * 1.6 - drift * 0.7 + q * 1.9);
    return p + amount * (q + 0.5 * r);
}

/// Anti-aliased line coverage for a distance in field units and a width in those same units.
static float lineCoverage(float distance, float width) {
    return 1.0 - smoothstep(0.0, width, abs(distance));
}

/// Fine per-pixel grain, in roughly -0.5…0.5. Keeps large flat areas from banding.
static float grainAt(float2 position, float time) {
    float n = hash21(position * 1.731 + fract(time * 0.37) * 91.7);
    return n - 0.5;
}

// Centred coordinates with the short side spanning -0.5…0.5.
static float2 centred(float2 position, float2 size) {
    return (position - 0.5 * size) / max(min(size.x, size.y), 1.0);
}

static half4 finish(float3 colour, float2 position, float2 size, half4 source) {
    float2 uv = position / max(size, float2(1.0));
    float2 d = (uv - 0.5) * float2(0.90, 0.74);
    float vignette = 1.0 - 0.34 * dot(d, d) * 2.4;
    // A soft shoulder instead of a hard clamp: highlights roll off rather than flattening.
    float3 lifted = saturate(colour * vignette);
    lifted = lifted / (1.0 + lifted * 0.12);
    return half4(half3(lifted), source.a);
}

// 1. Dither: a warped noise field reduced through an 8×8 Bayer matrix, with three tones.
[[ stitchable ]] half4 bgDither(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 cell = floor(position / 3.0);
    float2 p = centred(cell * 3.0, size) * 2.6;
    float field = fbm(warped(p, 1.15, float2(time * 0.045, -time * 0.028)));
    field += 0.22 * fbmLight(p * 3.1 + float2(time * 0.06, time * 0.04));
    field += 0.10 * sin(p.x * 4.0 + p.y * 2.7 + time * 0.12);
    field = field / 1.32 - 0.06;

    const float bayer[64] = {
         0, 32,  8, 40,  2, 34, 10, 42,
        48, 16, 56, 24, 50, 18, 58, 26,
        12, 44,  4, 36, 14, 46,  6, 38,
        60, 28, 52, 20, 62, 30, 54, 22,
         3, 35, 11, 43,  1, 33,  9, 41,
        51, 19, 59, 27, 49, 17, 57, 25,
        15, 47,  7, 39, 13, 45,  5, 37,
        63, 31, 55, 23, 61, 29, 53, 21 };
    int index = (int(cell.x) & 7) + ((int(cell.y) & 7) << 3);
    float threshold = (bayer[index] + 0.5) / 64.0;

    float lit = step(threshold, saturate(field * 1.12 - 0.06));
    float second = step(threshold, saturate(field * 1.45 - 0.46));
    float third = step(threshold, saturate(field * 1.9 - 0.78));
    float bloom = exp(-length(fract(cell * 0.17) - 0.5) * 2.0) * 0.05;

    float3 colour = float3(base.rgb) + float3(tintA.rgb) * (lit * 0.13 + third * 0.10) * strength
                  + float3(tintB.rgb) * (second * 0.10 + third * 0.06) * strength
                  + float3(tintA.rgb) * bloom * strength;
    colour += grainAt(position, time) * 0.010;
    return finish(colour, position, size, source);
}

// 2. Ghost: layered wisps folding through each other, with fainter copies trailing behind.
[[ stitchable ]] half4 bgGhost(float2 position, half4 source, float2 size, float time,
                               float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 2.7;
    float3 colour = float3(base.rgb);
    for (int layer = 0; layer < 3; layer++) {
        float fl = float(layer);
        float lag = fl * 3.4;
        float2 drift = float2(time * 0.030 - lag * 0.006, -time * 0.022);
        float2 q = warped(p + fl * float2(1.7, -2.3), 1.9, drift);
        float body = fbm(q * (1.0 + 0.22 * fl) + float2(time * 0.026, 0.0));
        float echo = fbmRidged(q * 0.8 + float2(-time * 0.014, time * 0.018) + 6.0);
        float wisp = smoothstep(0.40, 0.86, body) * mix(0.55, 1.0, echo);
        float edge = smoothstep(0.30, 0.62, body) - smoothstep(0.58, 0.92, body);
        float3 hue = mix(float3(tintA.rgb), float3(tintB.rgb), fl * 0.45);
        colour += hue * wisp * (0.24 - 0.05 * fl) * strength;
        colour += float3(tintB.rgb) * edge * 0.05 * strength * (1.0 - fl * 0.3);
    }
    colour += grainAt(position, time) * 0.012;
    return finish(colour, position, size, source);
}

// 3. Black hole: lensed starlight, a photon ring and a turning accretion disc with filaments.
[[ stitchable ]] half4 bgBlackHole(float2 position, half4 source, float2 size, float time,
                                   float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) - float2(0.10, -0.02);
    float r = length(p);
    float horizon = 0.084;
    float angle = atan2(p.y, p.x);

    // Light bends toward the hole; stars sample from the displaced position.
    float2 lensed = p * (1.0 + 0.024 / max(r * r, 0.0022));
    float3 stars = float3(0.0);
    for (int layer = 0; layer < 3; layer++) {
        float fl = float(layer);
        float scale = 44.0 + fl * 26.0;
        float2 grid = lensed * scale + fl * 19.7;
        float2 id = floor(grid);
        float3 seed = hash32(id);
        float twinkle = 0.55 + 0.45 * sin(time * (0.5 + seed.y * 1.9) + seed.z * 6.2831);
        float d = length(fract(grid) - 0.5 - (seed.xy - 0.5) * 0.55);
        float core = smoothstep(0.10, 0.0, d) * step(0.90, seed.z);
        float halo = smoothstep(0.20, 0.0, d) * step(0.965, seed.x) * 0.35;
        stars += (core + halo) * twinkle * (1.0 - fl * 0.28);
    }

    // The disc: squash y, swirl two noise layers around the angle for filaments.
    float2 q = float2(p.x, p.y * 2.55 + p.x * 0.30);
    float dr = length(q);
    float swirlAngle = atan2(q.y, q.x) + 1.4 / max(dr, 0.05);
    float filA = fbm(float2(swirlAngle * 2.2 + time * 0.30, dr * 15.0 - time * 0.22));
    float filB = fbmRidged(float2(swirlAngle * 4.6 - time * 0.14, dr * 31.0 + time * 0.16));
    float filaments = saturate(filA * 0.65 + filB * 0.55);
    float disc = smoothstep(horizon * 1.22, horizon * 1.62, dr) * smoothstep(0.52, 0.18, dr);
    float doppler = 0.55 + 0.45 * cos(angle - 1.1);
    float ring = exp(-pow((r - horizon * 1.38) / 0.0075, 2.0));
    float inner = exp(-pow((r - horizon * 1.02) / 0.004, 2.0)) * 0.5;
    float haze = exp(-r * 6.5) * 0.30;
    float hole = smoothstep(horizon * 0.94, horizon * 1.06, r);

    float3 hot = mix(float3(tintB.rgb), float3(tintA.rgb), saturate(1.75 - dr * 4.4));
    float3 colour = float3(base.rgb) * 0.78 + float3(1.0) * stars * 0.36 * strength;
    colour += hot * disc * (0.18 + 1.05 * filaments) * doppler * 0.78 * strength;
    colour += float3(tintA.rgb) * (ring * 1.05 + inner) * strength;
    colour += mix(float3(tintA.rgb), float3(1.0), 0.35) * haze * strength;
    colour *= hole;
    colour += grainAt(position, time) * 0.011;
    return finish(colour, position, size, source);
}

// 4. Starfield: four depths of stars streaming out of the centre, with spikes and haze.
[[ stitchable ]] half4 bgStarfield(float2 position, half4 source, float2 size, float time,
                                   float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size);
    float2 hazeUV = warped(p * 2.2, 1.2, float2(time * 0.01, 0.0));
    float haze = fbm(hazeUV) * 0.5 + fbmRidged(hazeUV * 1.8 + 3.0) * 0.35;
    float3 colour = float3(base.rgb) * 0.86
                  + mix(float3(tintB.rgb), float3(tintA.rgb), haze) * haze * 0.10 * strength;
    for (int layer = 0; layer < 4; layer++) {
        float fl = float(layer);
        float depth = fract(fl / 4.0 + time * 0.030);
        float scale = mix(30.0, 2.6, depth);
        float fade = smoothstep(0.0, 0.22, depth) * smoothstep(1.0, 0.72, depth);
        float2 grid = p * scale + fl * 41.0 + depth * 7.0;
        float2 id = floor(grid);
        float3 seed = hash32(id);
        float2 offset = (seed.xy - 0.5) * 0.7;
        float2 local = fract(grid) - 0.5 - offset;
        float d = length(local);
        float core = smoothstep(0.075, 0.0, d);
        float spike = max(smoothstep(0.02, 0.0, abs(local.y)), smoothstep(0.02, 0.0, abs(local.x)))
                    * smoothstep(0.34, 0.0, d) * 0.5;
        float lit = step(0.70, seed.z) * (core + spike);
        float3 hue = mix(float3(tintA.rgb), float3(tintB.rgb), seed.x);
        hue = mix(hue, float3(1.0), 0.45 + 0.3 * seed.y);
        colour += hue * lit * fade * (0.95 - depth * 0.25) * strength;
    }
    colour += grainAt(position, time) * 0.010;
    return finish(colour, position, size, source);
}

// 5. Aurora: five curtains of light swaying along the top, with vertical rays and glow.
[[ stitchable ]] half4 bgAurora(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 uv = position / max(size, float2(1.0));
    float3 colour = float3(base.rgb);
    for (int band = 0; band < 5; band++) {
        float fb = float(band);
        float sway = fbm(float2(uv.x * (1.6 + fb * 0.6) + time * (0.030 + 0.010 * fb), fb * 3.7));
        float folds = fbm(float2(uv.x * 4.2 + sway * 2.4, fb * 1.9 + time * 0.02));
        float edge = 0.10 + 0.13 * fb + 0.24 * sway + 0.10 * folds;
        float curtain = smoothstep(edge + 0.44, edge, uv.y) * smoothstep(edge - 0.12, edge + 0.03, uv.y);
        float rays = 0.35 + 0.65 * pow(0.5 + 0.5 * sin(uv.x * (74.0 + 26.0 * fb) + sway * 19.0 + time * 0.22), 1.6);
        float glow = exp(-abs(uv.y - edge) * 9.0) * 0.22;
        float3 hue = mix(float3(tintA.rgb), float3(tintB.rgb), fb * 0.32);
        colour += hue * curtain * rays * (0.20 - 0.022 * fb) * strength;
        colour += hue * glow * 0.16 * strength;
    }
    colour += grainAt(position, time) * 0.010;
    return finish(colour, position, size, source);
}

// 6. Grid horizon: an anti-aliased floor grid running to a banded sun, with haze and stars.
[[ stitchable ]] half4 bgGridHorizon(float2 position, half4 source, float2 size, float time,
                                     float strength, half4 base, half4 tintA, half4 tintB) {
    float2 uv = position / max(size, float2(1.0));
    float horizon = 0.56;
    float3 colour = float3(base.rgb);

    // Sky: stars and a faint nebula above the horizon.
    if (uv.y < horizon) {
        float2 sky = uv * float2(size.x / max(size.y, 1.0), 1.0);
        float2 grid = sky * 220.0;
        float3 seed = hash32(floor(grid));
        float star = smoothstep(0.06, 0.0, length(fract(grid) - 0.5)) * step(0.985, seed.z);
        colour += mix(float3(tintA.rgb), float3(1.0), 0.6) * star * 0.25 * strength;
    }

    // Sun: banded gradient disc with a soft bloom.
    float aspect = size.x / max(size.y, 1.0);
    float2 sunCentre = (uv - float2(0.5, horizon)) * float2(aspect, 1.0);
    float sunDistance = length(sunCentre);
    float sun = smoothstep(0.175, 0.170, sunDistance) * step(uv.y, horizon);
    float bands = smoothstep(0.35, 0.5, fract((horizon - uv.y) * 42.0 - time * 0.05));
    float3 sunColour = mix(float3(tintB.rgb), float3(tintA.rgb), saturate((horizon - uv.y) * 6.0));
    colour += sunColour * sun * mix(0.55, 1.0, bands) * 0.36 * strength;
    colour += float3(tintA.rgb) * exp(-abs(uv.y - horizon) * 20.0) * 0.24 * strength;

    // Floor: perspective grid with depth-scaled line widths.
    if (uv.y > horizon) {
        float depth = 1.0 / max(uv.y - horizon, 0.0035);
        float2 floorPoint = float2((uv.x - 0.5) * depth * 0.55, depth * 0.105 + time * 0.20);
        float2 derivative = fwidth(floorPoint) * 1.2;
        float2 lines = abs(fract(floorPoint) - 0.5);
        float gridX = lineCoverage(lines.x, max(0.010, derivative.x));
        float gridY = lineCoverage(lines.y, max(0.010, derivative.y));
        float grid = max(gridX, gridY * 0.9);
        float fade = smoothstep(horizon, horizon + 0.40, uv.y);
        colour += mix(float3(tintB.rgb), float3(tintA.rgb), fade) * grid * (0.08 + 0.36 * fade) * strength;
        colour += float3(tintA.rgb) * pow(fade, 3.0) * 0.05 * strength;
    }
    colour += grainAt(position, time) * 0.009;
    return finish(colour, position, size, source);
}

// 7. Glyph rain: two depths of columns, each cell a small rounded glyph with a trailing glow.
[[ stitchable ]] half4 bgGlyphRain(float2 position, half4 source, float2 size, float time,
                                   float strength, half4 base, half4 tintA, half4 tintB) {
    float3 colour = float3(base.rgb);
    for (int layer = 0; layer < 2; layer++) {
        float fl = float(layer);
        float2 cellSize = layer == 0 ? float2(11.0, 17.0) : float2(5.5, 8.5);
        float2 cell = floor(position / cellSize);
        float2 inner = fract(position / cellSize);
        float column = hash21(float2(cell.x, 3.7 + fl * 7.3));
        float speed = 2.0 + column * 6.5 + fl * 2.0;
        float rows = size.y / cellSize.y;
        float head = fract(time * speed / (rows + 26.0) + column * 9.0) * (rows + 26.0);
        float behind = head - cell.y;
        float trail = behind > 0.0 ? exp(-behind * (0.15 + 0.05 * fl)) : 0.0;
        float lead = smoothstep(1.2, 0.0, abs(behind - 0.6));

        float frame = floor(time * (1.8 + column * 2.6));
        float2 bit = floor(inner * float2(3.0, 5.0));
        float glyph = step(0.46, hash21(cell * 7.3 + bit * 1.7 + frame * 0.37 + fl));
        float2 pad = smoothstep(float2(0.05), float2(0.18), inner)
                   * smoothstep(float2(0.95), float2(0.82), inner);
        float mark = glyph * pad.x * pad.y * (1.0 - 0.35 * fl);
        colour += float3(tintA.rgb) * mark * trail * 0.44 * strength
                + float3(1.0) * mark * lead * 0.26 * strength;
        colour += float3(tintB.rgb) * trail * 0.035 * strength;
    }
    colour += grainAt(position, time) * 0.011;
    return finish(colour, position, size, source);
}

// 8. Static: fine analogue snow with chroma split, a rolling band and scanlines.
[[ stitchable ]] half4 bgStatic(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 uv = position / max(size, float2(1.0));
    float frame = floor(time * 12.0);
    float fine = hash21(position + frame * 17.3);
    float fineB = hash21(position + float2(3.1, 7.7) + frame * 23.1);
    float coarse = vnoise(float2(position.x / 62.0, position.y / 4.5 + frame * 2.7));
    float coarse2 = vnoise(float2(position.x / 24.0 + 5.0, position.y / 2.0 - frame * 1.3));
    float band = smoothstep(0.09, 0.0, abs(fract(uv.y - time * 0.05) - 0.5));
    float scan = 0.82 + 0.18 * step(0.5, fract(position.y / 3.0));
    float snow = (fine * 0.42 + fineB * 0.24 + coarse * 0.24 + coarse2 * 0.10) * scan;

    float3 colour = float3(base.rgb);
    colour += mix(float3(tintA.rgb), float3(1.0), 0.30) * snow * (0.13 + 0.09 * band) * strength;
    colour += float3(tintB.rgb) * band * (0.05 + 0.03 * fine) * strength;
    // Slight chroma separation on the brightest grain, like a mistuned signal.
    colour.r += fine * band * 0.03 * strength;
    colour.b -= fineB * band * 0.03 * strength;
    return finish(colour, position, size, source);
}

// 9. Halftone: a rotated dot screen whose dot size follows a warped field, with paper grain.
[[ stitchable ]] half4 bgHalftone(float2 position, half4 source, float2 size, float time,
                                  float strength, half4 base, half4 tintA, half4 tintB) {
    float pitch = 7.5;
    float c = 0.8660254, s = 0.5;
    float2 rotated = float2(c * position.x - s * position.y, s * position.x + c * position.y);
    float2 cell = floor(rotated / pitch);
    float2 inner = fract(rotated / pitch) - 0.5;
    float2 centre = (cell + 0.5) * pitch / max(min(size.x, size.y), 1.0);

    float field = fbm(warped(centre * 2.1, 1.4, float2(time * 0.03, -time * 0.02)));
    field += 0.25 * fbmLight(centre * 5.0 - float2(time * 0.04, 0.0));
    float wave = 0.5 + 0.5 * sin(centre.x * 4.4 + time * 0.20) * cos(centre.y * 3.6 - time * 0.15);
    float level = saturate(mix(wave, field, 0.65) * 1.15 - 0.05);

    float radius = 0.055 + 0.42 * level;
    float aa = 0.055;
    float dot = smoothstep(radius, radius - aa, length(inner));
    float3 colour = float3(base.rgb)
                  + mix(float3(tintB.rgb), float3(tintA.rgb), level) * dot * (0.10 + 0.16 * level) * strength;
    colour += float3(1.0) * smoothstep(0.10, 0.0, length(inner)) * pow(level, 3.0) * 0.06 * strength;
    colour += grainAt(position, time) * 0.014;
    return finish(colour, position, size, source);
}

// 10. Hex pulse: an anti-aliased honeycomb with layered pulses and inner glow.
[[ stitchable ]] half4 bgHexPulse(float2 position, half4 source, float2 size, float time,
                                  float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = position / 30.0;
    float2 r = float2(1.0, 1.7320508);
    float2 a = fmod(p, r) - r * 0.5;
    float2 b = fmod(p - r * 0.5, r) - r * 0.5;
    float2 g = dot(a, a) < dot(b, b) ? a : b;
    float2 id = p - g;
    float2 ag = abs(g);
    float edgeDistance = 0.5 - max(ag.x, dot(ag, normalize(r)));
    float edge = lineCoverage(edgeDistance, 0.05);
    float innerGlow = exp(-edgeDistance * 9.0) * 0.20;

    float2 origin = size / 30.0 * float2(0.28, 0.62);
    float distanceToOrigin = length(id - origin);
    float wave = fract(distanceToOrigin * 0.065 - time * 0.10);
    float pulse = smoothstep(0.0, 0.07, wave) * smoothstep(0.34, 0.07, wave);
    float wave2 = fract(distanceToOrigin * 0.11 - time * 0.17 + 0.4);
    float pulse2 = smoothstep(0.0, 0.05, wave2) * smoothstep(0.22, 0.05, wave2) * 0.5;
    float spark = step(0.972, hash21(id + floor(time * 0.7))) * (0.5 + 0.5 * sin(time * 2.0 + id.x));

    float3 colour = float3(base.rgb)
                  + float3(tintA.rgb) * edge * (0.06 + 0.42 * (pulse + pulse2)) * strength
                  + float3(tintA.rgb) * innerGlow * (0.35 + pulse) * strength
                  + float3(tintB.rgb) * (pulse * 0.07 + spark * 0.13) * (1.0 - edge) * strength;
    colour += grainAt(position, time) * 0.010;
    return finish(colour, position, size, source);
}

// 11. Cells: drifting Voronoi with glowing membranes, nuclei and a hint of chromatic edge.
[[ stitchable ]] half4 bgCells(float2 position, half4 source, float2 size, float time,
                               float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 6.0;
    float2 cell = floor(p);
    float2 inner = fract(p);
    float nearest = 8.0, second = 8.0;
    float2 nearestID = float2(0.0);
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float2 offset = float2(float(x), float(y));
            float2 seed = hash22(cell + offset);
            float2 point = offset + 0.5 + 0.40 * sin(time * 0.22 + 6.2831 * seed + float2(seed.y, seed.x) * 2.0);
            float d = length(point - inner);
            if (d < nearest) { second = nearest; nearest = d; nearestID = cell + offset; }
            else if (d < second) { second = d; }
        }
    }
    float separation = second - nearest;
    float membrane = smoothstep(0.075, 0.0, separation);
    float halo = exp(-separation * 16.0) * 0.25;
    float nucleus = smoothstep(0.62, 0.0, nearest) * hash21(nearestID);
    float shimmer = 0.7 + 0.3 * sin(time * 0.6 + hash11(hash21(nearestID) * 12.0) * 6.2831);

    float3 colour = float3(base.rgb)
                  + float3(tintA.rgb) * (membrane * 0.24 + halo * 0.10) * shimmer * strength
                  + float3(tintB.rgb) * nucleus * 0.13 * strength;
    // A touch of separation on the membranes reads as depth rather than flat lines.
    colour.r += membrane * 0.02 * strength;
    colour.b += halo * 0.03 * strength;
    colour += grainAt(position, time) * 0.011;
    return finish(colour, position, size, source);
}

// 12. Contours: level lines of a shifting terrain, with hill shading and major/minor lines.
[[ stitchable ]] half4 bgContours(float2 position, half4 source, float2 size, float time,
                                  float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 2.1;
    float2 q = warped(p, 1.3, float2(time * 0.020, time * 0.014));
    float height = fbm(q) * 6.0 + fbmRidged(q * 1.7 + 4.0) * 3.0;
    height += 0.35 * sin(q.x * 1.6 + time * 0.03);

    float cyclic = height / 4.0;
    float line = abs(fract(cyclic) - 0.5);
    float gradient = max(fwidth(cyclic) * 4.0, 0.02);
    float thin = lineCoverage(line - 0.5, max(0.055, gradient));
    float major = thin * step(fract(cyclic * 0.25), 0.28);
    float shade = saturate(0.5 + (fbm(q + 0.05) - fbm(q - 0.05)) * 6.0);

    float3 colour = float3(base.rgb) * (0.92 + 0.12 * shade)
                  + float3(tintA.rgb) * thin * 0.10 * strength
                  + float3(tintB.rgb) * major * 0.24 * strength
                  + float3(1.0) * major * pow(shade, 3.0) * 0.05 * strength;
    colour += grainAt(position, time) * 0.010;
    return finish(colour, position, size, source);
}

// 13. Nebula: two cloud systems folding into each other, dust lanes and a field of stars.
[[ stitchable ]] half4 bgNebula(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 2.2;
    float2 q = warped(p, 1.7, float2(time * 0.016, -time * 0.013));
    float cloudA = smoothstep(0.34, 0.86, fbm(q * 1.25 + 1.4));
    float cloudB = smoothstep(0.38, 0.90, fbm(warped(p * 1.05 - 1.5, 1.5, float2(-time * 0.012, time * 0.017)) + 4.0));
    float filaments = fbmRidged(q * 2.4 + 8.0);
    float dust = smoothstep(0.52, 0.86, fbmRidged(p * 1.9 - 2.0));

    float stars = 0.0;
    for (int layer = 0; layer < 2; layer++) {
        float fl = float(layer);
        float2 grid = position / (5.0 + fl * 3.0) + fl * 11.0;
        float3 seed = hash32(floor(grid));
        float d = length(fract(grid) - 0.5);
        float twinkle = 0.5 + 0.5 * sin(time * (0.9 + seed.y * 2.2) + seed.z * 40.0);
        stars += smoothstep(0.14, 0.0, d) * step(0.982, seed.x) * twinkle * (1.0 - fl * 0.35);
    }

    float3 colour = float3(base.rgb) * 0.90
                  + float3(tintA.rgb) * cloudA * 0.22 * strength
                  + float3(tintB.rgb) * cloudB * 0.18 * strength
                  + mix(float3(tintA.rgb), float3(1.0), 0.4) * filaments * cloudA * 0.06 * strength
                  + float3(1.0) * stars * 0.30 * strength * (1.0 - 0.55 * dust);
    colour *= 1.0 - 0.35 * dust * strength;
    colour += grainAt(position, time) * 0.012;
    return finish(colour, position, size, source);
}

// 14. Liquid: folded sine waves reading as slow molten metal, with sheen and caustics.
[[ stitchable ]] half4 bgLiquid(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 3.2;
    for (int i = 1; i < 6; i++) {
        float fi = float(i);
        p.x += 0.52 / fi * sin(fi * 1.55 * p.y + time * 0.13 + fi * 1.3);
        p.y += 0.52 / fi * cos(fi * 1.35 * p.x - time * 0.10 + fi * 0.7);
    }
    float sheen = 0.5 + 0.5 * sin(p.x * 1.7 + p.y * 1.3);
    float ridge = pow(sheen, 7.0);
    float detail = fbm(p * 1.4 + float2(time * 0.03, -time * 0.02));
    float caustic = fbmRidged(p * 2.3 - time * 0.04);
    float sharp = pow(saturate(caustic * 1.25 - 0.35), 3.0);

    float3 colour = float3(base.rgb)
                  + mix(float3(tintB.rgb), float3(tintA.rgb), sheen) * (sheen * 0.12 + detail * 0.08) * strength
                  + float3(1.0) * ridge * 0.14 * strength
                  + mix(float3(tintA.rgb), float3(1.0), 0.5) * sharp * 0.10 * strength;
    colour += grainAt(position, time) * 0.009;
    return finish(colour, position, size, source);
}
