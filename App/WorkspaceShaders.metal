#include <metal_stdlib>
using namespace metal;

// Workspace backgrounds. Each is a SwiftUI colour effect over a flat rectangle and takes
// the same arguments, so the theme supplies the colours and one slider sets the strength:
//   size        pane size in points
//   time        seconds, already scaled by the motion-speed setting
//   strength    0…1, how far the effect lifts off the base colour
//   base        the theme's background
//   tintA/B     the theme's accent and second voice

static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float2 hash22(float2 p) {
    float n = hash21(p);
    return float2(n, hash21(p + n + 17.17));
}

static float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float fbm(float2 p) {
    float value = 0.0;
    float amplitude = 0.5;
    for (int i = 0; i < 4; i++) {
        value += amplitude * vnoise(p);
        p = p * 2.03 + float2(11.7, 5.3);
        amplitude *= 0.5;
    }
    return value;
}

// Centred coordinates with the short side spanning -0.5…0.5.
static float2 centred(float2 position, float2 size) {
    return (position - 0.5 * size) / max(min(size.x, size.y), 1.0);
}

static half4 finish(float3 colour, float2 position, float2 size, half4 source) {
    float2 uv = position / max(size, float2(1.0));
    float vignette = 1.0 - 0.35 * length((uv - 0.5) * float2(0.9, 0.75));
    return half4(half3(saturate(colour * vignette)), source.a);
}

// 1. Dither: a slow noise field reduced to two tones through a 4×4 Bayer matrix.
[[ stitchable ]] half4 bgDither(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 cell = floor(position / 3.0);
    float2 p = cell * 3.0 / max(min(size.x, size.y), 1.0);
    float field = fbm(p * 2.2 + float2(time * 0.05, -time * 0.03))
                + 0.35 * sin(p.x * 3.0 + p.y * 2.0 + time * 0.12);
    int index = (int(cell.x) & 3) + ((int(cell.y) & 3) << 2);
    const float bayer[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
    float threshold = (bayer[index] + 0.5) / 16.0;
    float lit = step(threshold, saturate(field * 0.95 - 0.12));
    float second = step(threshold, saturate(field * 1.3 - 0.62));
    float3 colour = float3(base.rgb) + lit * float3(tintA.rgb) * 0.20 * strength
                  + second * float3(tintB.rgb) * 0.16 * strength;
    return finish(colour, position, size, source);
}

// 2. Ghost: warped wisps with a fainter copy trailing behind, like an afterimage.
[[ stitchable ]] half4 bgGhost(float2 position, half4 source, float2 size, float time,
                               float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 2.4;
    float2 warp = float2(fbm(p + float2(0.0, time * 0.06)), fbm(p + float2(5.2, -time * 0.05)));
    float wisp = fbm(p + 2.2 * warp + float2(time * 0.03, 0.0));
    float2 warpLate = float2(fbm(p + float2(0.0, (time - 6.0) * 0.06)), fbm(p + float2(5.2, -(time - 6.0) * 0.05)));
    float echo = fbm(p + 2.2 * warpLate + float2((time - 6.0) * 0.03, 0.0));
    float body = smoothstep(0.42, 0.78, wisp);
    float trail = smoothstep(0.48, 0.82, echo);
    float3 colour = float3(base.rgb) + body * float3(tintA.rgb) * 0.30 * strength
                  + trail * float3(tintB.rgb) * 0.16 * strength;
    return finish(colour, position, size, source);
}

// 3. Black hole: a lensed star field, a turning accretion disc and a dark horizon.
[[ stitchable ]] half4 bgBlackHole(float2 position, half4 source, float2 size, float time,
                                   float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) - float2(0.12, -0.02);
    float r = length(p);
    float horizon = 0.085;
    // Light bends toward the hole: sample the star field from a displaced point.
    float2 lensed = p * (1.0 + 0.022 / max(r * r, 0.0025));
    float2 grid = lensed * 46.0;
    float2 id = floor(grid);
    float2 star = hash22(id);
    float twinkle = 0.6 + 0.4 * sin(time * (0.6 + star.x * 1.6) + star.y * 6.28);
    float stars = step(0.93, star.x) * smoothstep(0.16, 0.0, length(fract(grid) - 0.5 - (star - 0.5) * 0.5)) * twinkle;
    // The disc is a tilted ring: squash y, then swirl noise around the angle.
    float2 q = float2(p.x, p.y * 2.6 + p.x * 0.35);
    float dr = length(q);
    float angle = atan2(q.y, q.x);
    float swirl = fbm(float2(angle * 2.5 + time * 0.35 + 3.0 / max(dr, 0.05), dr * 16.0 - time * 0.2));
    float disc = smoothstep(horizon * 1.25, horizon * 1.9, dr) * smoothstep(0.46, 0.17, dr);
    float ring = exp(-pow((r - horizon * 1.42) / 0.006, 2.0));
    float glow = exp(-r * 7.5) * 0.35;
    float hole = smoothstep(horizon * 0.96, horizon * 1.08, r);
    float3 hot = mix(float3(tintB.rgb), float3(tintA.rgb), saturate(1.6 - dr * 4.2));
    float3 colour = float3(base.rgb) * 0.8 + float3(1.0) * stars * 0.34 * strength;
    colour += hot * disc * (0.25 + 0.95 * swirl) * 0.72 * strength;
    colour += float3(tintA.rgb) * (ring * 0.85 + glow) * strength;
    colour *= hole;
    return finish(colour, position, size, source);
}

// 4. Starfield: three depths of stars streaming out of the centre.
[[ stitchable ]] half4 bgStarfield(float2 position, half4 source, float2 size, float time,
                                   float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size);
    float3 colour = float3(base.rgb) * 0.85;
    for (int layer = 0; layer < 3; layer++) {
        float depth = fract(float(layer) / 3.0 + time * 0.035);
        float scale = mix(26.0, 2.5, depth);
        float fade = smoothstep(0.0, 0.25, depth) * smoothstep(1.0, 0.75, depth);
        float2 grid = p * scale + float(layer) * 37.0;
        float2 id = floor(grid);
        float2 star = hash22(id);
        float d = length(fract(grid) - 0.5 - (star - 0.5) * 0.7);
        float lit = step(0.72, star.y) * smoothstep(0.07, 0.0, d);
        float3 hue = mix(float3(tintA.rgb), float3(tintB.rgb), star.x);
        colour += mix(float3(1.0), hue, 0.55) * lit * fade * 0.9 * strength;
    }
    colour += float3(tintA.rgb) * exp(-length(p) * 5.0) * 0.07 * strength;
    return finish(colour, position, size, source);
}

// 5. Aurora: hanging curtains of light that sway along the top of the pane.
[[ stitchable ]] half4 bgAurora(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 uv = position / max(size, float2(1.0));
    float3 colour = float3(base.rgb);
    for (int band = 0; band < 3; band++) {
        float fb = float(band);
        float sway = fbm(float2(uv.x * (2.0 + fb) + time * (0.035 + 0.012 * fb), fb * 4.1));
        float edge = 0.12 + 0.16 * fb + 0.22 * sway;
        float curtain = smoothstep(edge + 0.42, edge, uv.y) * smoothstep(edge - 0.10, edge + 0.02, uv.y);
        float rays = 0.55 + 0.45 * sin(uv.x * (70.0 + 22.0 * fb) + sway * 16.0 + time * 0.25);
        float3 hue = mix(float3(tintA.rgb), float3(tintB.rgb), fb * 0.5);
        colour += hue * curtain * rays * 0.26 * strength;
    }
    return finish(colour, position, size, source);
}

// 6. Grid horizon: a floor grid running toward a low sun.
[[ stitchable ]] half4 bgGridHorizon(float2 position, half4 source, float2 size, float time,
                                     float strength, half4 base, half4 tintA, half4 tintB) {
    float2 uv = position / max(size, float2(1.0));
    float horizon = 0.56;
    float3 colour = float3(base.rgb);
    float2 sunCentre = (uv - float2(0.5, horizon)) * float2(size.x / max(size.y, 1.0), 1.0);
    float sun = smoothstep(0.17, 0.165, length(sunCentre)) * step(uv.y, horizon);
    float bars = step(0.42, fract((horizon - uv.y) * 26.0 - time * 0.05));
    colour += mix(float3(tintA.rgb), float3(tintB.rgb), saturate((horizon - uv.y) * 5.0)) * sun * bars * 0.34 * strength;
    colour += float3(tintA.rgb) * exp(-abs(uv.y - horizon) * 22.0) * 0.22 * strength;
    if (uv.y > horizon) {
        float depth = 1.0 / max(uv.y - horizon, 0.004);
        float2 floorPoint = float2((uv.x - 0.5) * depth * 0.55, depth * 0.11 + time * 0.22);
        float2 lines = abs(fract(floorPoint) - 0.5);
        float width = 0.012 * depth * 0.11 + 0.012;
        float grid = max(smoothstep(width, 0.0, lines.x), smoothstep(width, 0.0, lines.y));
        float fade = smoothstep(horizon, horizon + 0.42, uv.y);
        colour += float3(tintB.rgb) * grid * (0.10 + 0.34 * fade) * strength;
    }
    return finish(colour, position, size, source);
}

// 7. Glyph rain: columns of flickering cells falling at their own speeds.
[[ stitchable ]] half4 bgGlyphRain(float2 position, half4 source, float2 size, float time,
                                   float strength, half4 base, half4 tintA, half4 tintB) {
    float2 cellSize = float2(11.0, 17.0);
    float2 cell = floor(position / cellSize);
    float2 inner = fract(position / cellSize);
    float column = hash21(float2(cell.x, 3.7));
    float speed = 2.5 + column * 7.0;
    float rows = size.y / cellSize.y;
    float head = fract(time * speed / (rows + 22.0) + column * 9.0) * (rows + 22.0);
    float behind = head - cell.y;
    float trail = behind > 0.0 ? exp(-behind * 0.17) : 0.0;
    float lead = smoothstep(1.0, 0.0, abs(behind - 0.5));
    // Each cell shows a 3×5 bit pattern that changes a few times a second.
    float frame = floor(time * (2.0 + column * 3.0));
    float2 bit = floor(inner * float2(3.0, 5.0));
    float glyph = step(0.48, hash21(cell * 7.3 + bit * 1.7 + frame * 0.37));
    float2 pad = smoothstep(float2(0.06), float2(0.2), inner) * smoothstep(float2(0.94), float2(0.8), inner);
    float mark = glyph * pad.x * pad.y;
    float3 colour = float3(base.rgb) + float3(tintA.rgb) * mark * trail * 0.42 * strength
                  + float3(1.0) * mark * lead * 0.30 * strength;
    return finish(colour, position, size, source);
}

// 8. Static: coarse analogue snow with a slow rolling bar.
[[ stitchable ]] half4 bgStatic(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 uv = position / max(size, float2(1.0));
    float frame = floor(time * 9.0);
    float grain = hash21(floor(position / 2.0) + frame * 13.1);
    float coarse = vnoise(float2(position.x / 90.0, position.y / 6.0 + frame * 3.0));
    float bar = smoothstep(0.10, 0.0, abs(fract(uv.y - time * 0.045) - 0.5));
    float lines = 0.75 + 0.25 * step(0.5, fract(position.y / 3.0));
    float snow = (grain * 0.55 + coarse * 0.45) * lines;
    float3 colour = float3(base.rgb) + mix(float3(tintA.rgb), float3(1.0), 0.25) * snow * (0.10 + 0.10 * bar) * strength
                  + float3(tintB.rgb) * bar * 0.07 * strength;
    return finish(colour, position, size, source);
}

// 9. Halftone: a dot screen whose dot size follows a moving wave.
[[ stitchable ]] half4 bgHalftone(float2 position, half4 source, float2 size, float time,
                                  float strength, half4 base, half4 tintA, half4 tintB) {
    float pitch = 9.0;
    float c = 0.8660254, s = 0.5;
    float2 rotated = float2(c * position.x - s * position.y, s * position.x + c * position.y);
    float2 cell = floor(rotated / pitch);
    float2 inner = fract(rotated / pitch) - 0.5;
    float2 centre = (cell + 0.5) * pitch / max(min(size.x, size.y), 1.0);
    float wave = 0.5 + 0.5 * sin(centre.x * 5.0 + time * 0.22) * cos(centre.y * 4.0 - time * 0.17);
    wave = mix(wave, fbm(centre * 2.0 + time * 0.04), 0.5);
    float radius = 0.06 + 0.40 * wave;
    float dot = smoothstep(radius, radius - 0.07, length(inner));
    float3 colour = float3(base.rgb) + mix(float3(tintB.rgb), float3(tintA.rgb), wave) * dot * 0.20 * strength;
    return finish(colour, position, size, source);
}

// 10. Hex pulse: a honeycomb with rings of light travelling out across it.
[[ stitchable ]] half4 bgHexPulse(float2 position, half4 source, float2 size, float time,
                                  float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = position / 34.0;
    float2 r = float2(1.0, 1.7320508);
    float2 a = fmod(p, r) - r * 0.5;
    float2 b = fmod(p - r * 0.5, r) - r * 0.5;
    float2 g = dot(a, a) < dot(b, b) ? a : b;
    float2 id = p - g;
    float2 ag = abs(g);
    float edgeDistance = 0.5 - max(ag.x, dot(ag, normalize(r)));
    float edge = smoothstep(0.045, 0.0, edgeDistance);
    float2 origin = size / 34.0 * float2(0.3, 0.6);
    float wave = fract(length(id - origin) * 0.07 - time * 0.11);
    float pulse = smoothstep(0.0, 0.08, wave) * smoothstep(0.30, 0.08, wave);
    float spark = step(0.965, hash21(id + floor(time * 0.6))) * 0.5;
    float3 colour = float3(base.rgb) + float3(tintA.rgb) * edge * (0.08 + 0.40 * pulse) * strength
                  + float3(tintB.rgb) * (pulse * 0.06 + spark * 0.14) * (1.0 - edge) * strength;
    return finish(colour, position, size, source);
}

// 11. Cells: drifting Voronoi cells with glowing membranes.
[[ stitchable ]] half4 bgCells(float2 position, half4 source, float2 size, float time,
                               float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 5.5;
    float2 cell = floor(p);
    float2 inner = fract(p);
    float nearest = 8.0, second = 8.0;
    float2 nearestID = float2(0.0);
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float2 offset = float2(float(x), float(y));
            float2 seed = hash22(cell + offset);
            float2 point = offset + 0.5 + 0.38 * sin(time * 0.25 + 6.2831 * seed);
            float d = length(point - inner);
            if (d < nearest) { second = nearest; nearest = d; nearestID = cell + offset; }
            else if (d < second) { second = d; }
        }
    }
    float membrane = smoothstep(0.09, 0.0, second - nearest);
    float core = hash21(nearestID) * smoothstep(0.75, 0.0, nearest);
    float3 colour = float3(base.rgb) + float3(tintA.rgb) * membrane * 0.26 * strength
                  + float3(tintB.rgb) * core * 0.12 * strength;
    return finish(colour, position, size, source);
}

// 12. Contours: the level lines of a slowly shifting height map.
[[ stitchable ]] half4 bgContours(float2 position, half4 source, float2 size, float time,
                                  float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 2.0;
    float height = fbm(p + float2(time * 0.025, time * 0.018)) * 9.0;
    float line = abs(fract(height) - 0.5);
    float width = 0.06;
    float thin = smoothstep(width, 0.0, line);
    float major = thin * step(fract(height / 4.0), 0.25);
    float3 colour = float3(base.rgb) + float3(tintA.rgb) * thin * 0.12 * strength
                  + float3(tintB.rgb) * major * 0.26 * strength;
    return finish(colour, position, size, source);
}

// 13. Nebula: two colours of cloud folding into each other, with a few stars.
[[ stitchable ]] half4 bgNebula(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 2.0;
    float2 q = float2(fbm(p + time * 0.02), fbm(p + float2(3.1, 1.7) - time * 0.015));
    float cloudA = smoothstep(0.35, 0.85, fbm(p * 1.3 + 1.8 * q));
    float cloudB = smoothstep(0.40, 0.90, fbm(p * 1.1 - 1.6 * q + 4.0));
    float2 grid = position / 5.0;
    float2 star = hash22(floor(grid));
    float stars = step(0.985, star.x) * (0.5 + 0.5 * sin(time * (1.0 + star.y * 2.0) + star.y * 40.0));
    float3 colour = float3(base.rgb) * 0.9 + float3(tintA.rgb) * cloudA * 0.24 * strength
                  + float3(tintB.rgb) * cloudB * 0.20 * strength
                  + float3(1.0) * stars * 0.32 * strength * (1.0 - 0.6 * cloudA);
    return finish(colour, position, size, source);
}

// 14. Liquid: folded sine waves that read as slow molten metal.
[[ stitchable ]] half4 bgLiquid(float2 position, half4 source, float2 size, float time,
                                float strength, half4 base, half4 tintA, half4 tintB) {
    float2 p = centred(position, size) * 3.0;
    for (int i = 1; i < 5; i++) {
        float fi = float(i);
        p.x += 0.55 / fi * sin(fi * 1.6 * p.y + time * 0.14 + fi * 1.3);
        p.y += 0.55 / fi * cos(fi * 1.4 * p.x - time * 0.11 + fi * 0.7);
    }
    float sheen = 0.5 + 0.5 * sin(p.x * 1.7 + p.y * 1.3);
    float ridge = pow(sheen, 6.0);
    float3 colour = float3(base.rgb) + mix(float3(tintB.rgb), float3(tintA.rgb), sheen) * sheen * 0.14 * strength
                  + float3(1.0) * ridge * 0.13 * strength;
    return finish(colour, position, size, source);
}
