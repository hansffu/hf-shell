.pragma library

// Panel shapes as one canonical geometry, so any two states interpolate:
//   { top, bottom, w, aT, bT, cT, aB, bB, cB }
// in bar-panel coordinates (y = screen y, x from the bar's edge). Per side
// (T = top, B = bottom): a = concave tail into the bar (above the top /
// below the bottom), b = convex outer corner, c = concave tail into the
// screen edge (right of the panel). A panel at rest has either b or c on a
// side; mid-transition both may be present.

const K = 0.5523; // cubic quarter-circle control distance

function clamp01(x) {
    return Math.max(0, Math.min(1, x));
}

function lerp(a, b, p) {
    return a + (b - a) * p;
}

function easeOutCubic(p) {
    return 1 - Math.pow(1 - p, 3);
}

function easeInCubic(p) {
    return p * p * p;
}

function easeInOutCubic(p) {
    return p < 0.5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2;
}

// Symmetric ease with exponent n (1 = linear).
function easeInOutN(p, n) {
    return p < 0.5 ? Math.pow(2, n - 1) * Math.pow(p, n) : 1 - Math.pow(-2 * p + 2, n) / 2;
}

const KEYS = ["top", "bottom", "w", "aT", "bT", "cT", "aB", "bB", "cB"];

// At rest: content rect top..bottom (screen y), width w.
function placed(top, bottom, w, screenHeight, tail, radius) {
    const atTop = top <= 0, atBottom = bottom >= screenHeight;
    return {
        top: atTop ? 0 : top,
        bottom: atBottom ? screenHeight : bottom,
        w: w,
        aT: atTop ? 0 : tail,
        bT: atTop ? 0 : radius,
        cT: atTop ? tail : 0,
        aB: atBottom ? 0 : tail,
        bB: atBottom ? 0 : radius,
        cB: atBottom ? tail : 0
    };
}

// Collapsed into the anchor (a touched screen edge stays put).
function collapsed(g, anchorY, screenHeight) {
    return {
        top: g.top <= 0 ? 0 : anchorY,
        bottom: g.bottom >= screenHeight ? screenHeight : anchorY,
        w: 0, aT: 0, bT: 0, cT: 0, aB: 0, bB: 0, cB: 0
    };
}

function mix(a, b, p) {
    const o = {};
    for (const k of KEYS)
        o[k] = lerp(a[k], b[k], p);
    return o;
}

// One continuous "blob" morph from a to b at p (0..1), blob factor f (0 =
// plain morph, 1 = full). s: { stretch, curve, squeeze, plateau, radius }.
// The edge facing the target leads, the other trails; the blob amount
// rises and falls with sin(pi p): screen-edge tails melt into convex
// corners of `radius` and the width narrows by `squeeze`. Bar tails only
// follow their edge.
function blob(a, b, p, f, s) {
    const down = b.top + b.bottom > a.top + a.bottom;
    const ea = 1 - 0.5 * s.stretch * f, eb = 0.5 * s.stretch * f;
    const lead = easeInOutN(clamp01(p / ea), s.curve);
    const trail = easeInOutN(clamp01((p - eb) / (1 - eb)), s.curve);
    const pt = down ? trail : lead, pb = down ? lead : trail;
    const amount = f * Math.min(1, Math.sin(Math.PI * p) / (1 - 0.9 * s.plateau));
    const shape = easeInOutCubic(p);
    const o = { top: lerp(a.top, b.top, pt), bottom: lerp(a.bottom, b.bottom, pb) };
    for (const side of ["T", "B"]) {
        const k = lerp(shape, side === "T" ? pt : pb, 0.5);
        o["a" + side] = lerp(a["a" + side], b["a" + side], k);
        o["c" + side] = lerp(a["c" + side], b["c" + side], k) * (1 - amount);
        o["b" + side] = lerp(lerp(a["b" + side], b["b" + side], k), s.radius, amount);
    }
    o.w = lerp(a.w, b.w, shape) * (1 - s.squeeze * amount);
    return o;
}

// Clamped so the outline never inverts: bar tails fit in the width and on
// screen (no tail above y 0 or below screenHeight: one cannot grow while
// its edge is still at the screen edge); per side, edge tail + corner fit in
// half the height; the top/bottom line runs left to right (w - b + c >= a).
function normalize(g, screenHeight) {
    const h = Math.max(0, g.bottom - g.top), w = Math.max(0, g.w);
    const o = { top: g.top, bottom: Math.max(g.top, g.bottom), w: w };
    for (const side of ["T", "B"]) {
        const room = side === "T" ? g.top : screenHeight - o.bottom;
        const a = Math.max(0, Math.min(g["a" + side], w, room));
        const c = Math.max(0, Math.min(g["c" + side], h / 2));
        const b = Math.max(0, Math.min(g["b" + side], h / 2 - c, w - a + c, w));
        o["a" + side] = a;
        o["b" + side] = b;
        o["c" + side] = c;
    }
    return o;
}

// SVG path (cubic quarter circles), "" when nothing is drawn.
function outline(g) {
    if (!g || g.w < 0.5 || g.bottom - g.top < 0.5)
        return "";
    const f = n => n.toFixed(2);
    const { top, bottom, w, aT, bT, cT, aB, bB, cB } = g;
    return `M 0 ${f(top - aT)} C 0 ${f(top - aT + K * aT)} ${f(aT - K * aT)} ${f(top)} ${f(aT)} ${f(top)} `
        + `L ${f(w - bT + cT)} ${f(top)} C ${f(w + (cT - bT) * (1 - K))} ${f(top)} ${f(w)} ${f(top + (bT + cT) * (1 - K))} ${f(w)} ${f(top + bT + cT)} `
        + `L ${f(w)} ${f(bottom - bB - cB)} C ${f(w)} ${f(bottom - (bB + cB) * (1 - K))} ${f(w + (cB - bB) * (1 - K))} ${f(bottom)} ${f(w - bB + cB)} ${f(bottom)} `
        + `L ${f(aB)} ${f(bottom)} C ${f(aB - K * aB)} ${f(bottom)} 0 ${f(bottom + aB - K * aB)} 0 ${f(bottom + aB)} Z`;
}

// Background blur parts, x offset by ox (bar coordinates): the panel rect
// with its outer corner radii, plus each tail as a square minus the circle
// its curve follows (index: 0 bar above, 1 bar below, 2 top edge, 3 bottom
// edge; absent = nulls). Where a corner and an edge tail coexist
// (mid-morph) this approximates the painted curve.
function blurParts(g, ox) {
    if (!g || Math.round(g.w) <= 0 || Math.round(g.bottom) <= Math.round(g.top))
        return null;
    const r = Math.round;
    const top = r(g.top), b = r(g.bottom), w = r(g.w);
    const part = (t, sx, sy, cx, cy) => r(t) > 0 ? {
        square: { x: ox + r(sx), y: r(sy), width: r(t), height: r(t) },
        circle: { x: ox + r(cx - t), y: r(cy - t), width: r(2 * t), height: r(2 * t) }
    } : { square: null, circle: null };
    return {
        panel: { x: ox, y: top, width: w, height: b - top },
        topRightRadius: g.cT >= 0.5 ? 0 : r(g.bT),
        bottomRightRadius: g.cB >= 0.5 ? 0 : r(g.bB),
        tails: [
            part(g.aT, 0, g.top - g.aT, g.aT, g.top - g.aT),
            part(g.aB, 0, g.bottom, g.aB, g.bottom + g.aB),
            part(g.cT, g.w, g.top, g.w + g.cT, g.top + g.cT),
            part(g.cB, g.w, g.bottom - g.cB, g.w + g.cB, g.bottom - g.cB)
        ]
    };
}

// Horizontal extent (panel plus a screen-edge tail).
function extent(g) {
    return g ? g.w + Math.max(g.cT, g.cB) : 0;
}
