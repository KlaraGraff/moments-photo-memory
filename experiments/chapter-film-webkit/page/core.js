/* 篇章动画样片 · core
   Everything is a pure function of time: renderAt(t) builds one SVG frame, so any frame can be
   rendered on its own (contact sheets, parallel rendering, re-rendering one shot after a fix).
   One drawing, four looks: shapes ask paint() for their attributes and the active style decides
   fills, outlines and texture; whole-frame filters add paper, ink wobble or crayon boil. */
'use strict';
const W = 1920, H = 1080;
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const lerp = (a, b, t) => a + (b - a) * t;
const seg = (t, a, b) => clamp((t - a) / (b - a));
const E = {
  inOut: u => u < .5 ? 2 * u * u : 1 - Math.pow(-2 * u + 2, 2) / 2,
  out: u => 1 - Math.pow(1 - u, 3),
  in: u => u * u * u,
  back: u => { const c1 = 1.70158, c3 = c1 + 1; return 1 + c3 * Math.pow(u - 1, 3) + c1 * Math.pow(u - 1, 2); },
  sine: u => -(Math.cos(Math.PI * u) - 1) / 2,
};
const f = v => Math.round(v * 10) / 10;
function rng(seed) { return function () { seed |= 0; seed = seed + 0x6D2B79F5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; }; }
const hex2rgb = h => [parseInt(h.slice(1, 3), 16), parseInt(h.slice(3, 5), 16), parseInt(h.slice(5, 7), 16)];
const rgb2hex = (r, g, b) => '#' + [r, g, b].map(v => Math.round(clamp(v, 0, 255)).toString(16).padStart(2, '0')).join('');
const mixc = (a, b, t) => { const A = hex2rgb(a), B = hex2rgb(b); return rgb2hex(lerp(A[0], B[0], t), lerp(A[1], B[1], t), lerp(A[2], B[2], t)); };
const shade = (c, k) => k < 0 ? mixc(c, '#1d1a17', -k) : mixc(c, '#ffffff', k);

/* ---------- styles ----------
   A style is one plain object. The drawing never changes; a style only decides how shapes are painted
   and what is laid over the picture. The presets below and a custom style written from someone's own
   description are the same kind of object, registered with addStyle(). Every hook is optional:
     name, bg, fps     label, paper colour, frames drawn per second (12 = drawn on twos)
     pal(c)            colour mapping for every fill and line
     grad(c)           colour mapping for gradient stops (skies), if it should differ from pal
     ink               eyes, mouths and other small marks
     outline(col, o)   extra attributes for a closed shape's outline (none if missing)
     line(c, o)        colour of an open line
     layer(inner, d)   wraps one depth layer (paper cut: shadows + stop-motion jitter)
     defs()            extra <filter>/<pattern> elements
     wrap(scene)       treatment of the drawn scene, inside the camera (paper edge, ink wobble, crayon grain)
     screen(pic)       treatment of the picture in screen space, outside the camera (pixels, colour grade, gate weave)
     grain             {op, freq, a}: paper grain multiplied over the frame
     over()            drawn over the whole frame (vignette, light leaks, grid paper)
     solidUnder        colour slid under a foreground layer when the style paints see-through
     noFade, slide     shot transition in the first sample's film mode */
const STYLES = {};
function addStyle(s) { STYLES[s.id] = Object.assign({ fps: 24, pal: c => c, ink: '#2a2420' }, s); return STYLES[s.id]; }
const strokeA = (col, w, extra = '') => ` stroke="${col}" stroke-width="${f(w)}" stroke-linejoin="round" stroke-linecap="round"${extra}`;
const boilSeed = (k = 7) => 3 + (Math.floor(FRAME / 2) % 3) * k;   // on twos: the texture changes every other frame

addStyle({ id: 'paper', name: '剪纸定格', bg: '#e6d9c3', fps: 12, slide: true,
  outline: (col, o) => ` stroke="${shade(col, .42)}" stroke-width="${f((o.sw || 3.4) * .75)}" stroke-linejoin="round"`,
  /* stop motion: every paper piece sits a hair differently each frame, and casts a shadow on the one below */
  layer: (inner, depth) => {
    const r = rng(FRAME * 131 + (LAYER_N++) * 17 + 3), jx = (r() - .5) * 3.2, jy = (r() - .5) * 3.2, ja = (r() - .5) * .5;
    return `<g filter="url(#cut${depth > 1 ? 2 : 1})"><g transform="translate(${f(jx)},${f(jy)}) rotate(${f(ja * 100) / 100} 960 540)">${inner}</g></g>`;
  },
  wrap: sc => `<g filter="url(#paperF)">${sc}</g>`, grain: { op: .5 } });
addStyle({ id: 'flat', name: '扁平绘本', bg: '#f5efe3' });
addStyle({ id: 'brush', name: '毛笔线描', bg: '#f2ecdf', ink: '#2a2622', pal: c => mixc(c, '#f2ecdf', .38),
  outline: (col, o) => strokeA('#2a2622', o.sw || 3.4),
  line: (c, o) => o.keep ? ST.pal(c) : mixc(ST.pal(c), '#2a2622', .7),
  wrap: sc => `<g filter="url(#brushF)">${sc}</g>`, grain: { op: .3, freq: '.012 .09', a: .9 } });
/* crayon grain runs diagonally: the filter works in a rotated frame and the drawing is turned back inside it */
addStyle({ id: 'crayon', name: '蜡笔手绘', bg: '#f6f0e2', fps: 12, noFade: true, solidUnder: '#fff8ea', pal: c => mixc(c, '#fff8ea', .06),
  outline: (col, o) => strokeA(shade(col, -.4), o.sw || 4.6),
  wrap: sc => `<g transform="rotate(-30 960 540)"><g filter="url(#crayonF)"><g transform="rotate(30 960 540)">${sc}</g></g></g>`, grain: { op: .35 } });
let ST = STYLES.paper;
let FRAME = 0;           // frame index, for crayon boil and paper jitter
let LAYER_N = 0;         // layer counter within a frame (paper cut: each piece jitters on its own)

/* paint(): fill + outline for a closed shape in the active style.
   o.bare: no outline in any style (skies, glows, shadows). o.op: opacity. o.sw: outline width. */
function paint(c, o = {}) {
  const col = ST.pal(c);
  let a = `fill="${col}"`;
  if (o.op != null) a += ` opacity="${o.op}"`;
  if (!o.bare && ST.outline) a += ST.outline(col, o);
  return a;
}
const P = (d, c, o) => `<path d="${d}" ${paint(c, o)}/>`;
const C = (x, y, r, c, o) => `<circle cx="${f(x)}" cy="${f(y)}" r="${f(Math.max(0, r))}" ${paint(c, o)}/>`;
const EL = (x, y, rx, ry, c, o) => `<ellipse cx="${f(x)}" cy="${f(y)}" rx="${f(Math.max(0, rx))}" ry="${f(Math.max(0, ry))}" ${paint(c, o)}/>`;
const R = (x, y, w, h, r, c, o) => `<rect x="${f(x)}" y="${f(y)}" width="${f(w)}" height="${f(h)}" rx="${f(r)}" ${paint(c, o)}/>`;
/* L(): an open line. In the brush style lines are ink unless o.keep. */
const L = (d, c, w, o = {}) => `<path d="${d}" fill="none" stroke="${ST.line ? ST.line(c, o) : ST.pal(c)}" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"${o.op != null ? ` opacity="${o.op}"` : ''}${o.dash ? ` stroke-dasharray="${o.dash}"` : ''}/>`;
const G = (inner, tr = '', extra = '') => `<g${tr ? ` transform="${tr}"` : ''}${extra ? ' ' + extra : ''}>${inner}</g>`;
/* a depth layer: the style decides (paper cut: shadow + jitter) */
const layer = (inner, depth = 1) => ST.layer ? ST.layer(inner, depth) : `<g>${inner}</g>`;
function capsule(x1, y1, x2, y2, w) {
  const dx = x2 - x1, dy = y2 - y1, len = Math.hypot(dx, dy) || 1, r = w / 2, nx = -dy / len * r, ny = dx / len * r;
  return `M${f(x1 + nx)},${f(y1 + ny)} L${f(x2 + nx)},${f(y2 + ny)} A${f(r)},${f(r)} 0 0 0 ${f(x2 - nx)},${f(y2 - ny)} L${f(x1 - nx)},${f(y1 - ny)} A${f(r)},${f(r)} 0 0 0 ${f(x1 + nx)},${f(y1 + ny)} Z`;
}
/* smooth closed blob through points (Catmull-Rom -> cubic) */
function blob(pts, closed = true) {
  const n = pts.length; let d = `M${f(pts[0][0])},${f(pts[0][1])}`;
  const get = i => closed ? pts[(i + n) % n] : pts[clamp(i, 0, n - 1)];
  for (let i = 0; i < (closed ? n : n - 1); i++) {
    const p0 = get(i - 1), p1 = get(i), p2 = get(i + 1), p3 = get(i + 2);
    d += ` C${f(p1[0] + (p2[0] - p0[0]) / 6)},${f(p1[1] + (p2[1] - p0[1]) / 6)} ${f(p2[0] - (p3[0] - p1[0]) / 6)},${f(p2[1] - (p3[1] - p1[1]) / 6)} ${f(p2[0])},${f(p2[1])}`;
  }
  return d + (closed ? ' Z' : '');
}
/* sample a smooth open path, for routes and flights */
function spline(pts, steps = 24) {
  const out = []; const n = pts.length; const get = i => pts[clamp(i, 0, n - 1)];
  for (let i = 0; i < n - 1; i++) for (let s = 0; s < steps; s++) {
    const t = s / steps, p0 = get(i - 1), p1 = get(i), p2 = get(i + 1), p3 = get(i + 2), t2 = t * t, t3 = t2 * t;
    const q = k => .5 * ((2 * p1[k]) + (-p0[k] + p2[k]) * t + (2 * p0[k] - 5 * p1[k] + 4 * p2[k] - p3[k]) * t2 + (-p0[k] + 3 * p1[k] - 3 * p2[k] + p3[k]) * t3);
    out.push([q(0), q(1)]);
  }
  out.push(pts[n - 1]);
  const len = [0]; for (let i = 1; i < out.length; i++) len.push(len[i - 1] + Math.hypot(out[i][0] - out[i - 1][0], out[i][1] - out[i - 1][1]));
  return { pts: out, len, total: len[len.length - 1],
    at(u) { const L = clamp(u) * this.total; let i = 1; while (i < this.len.length - 1 && this.len[i] < L) i++; const a = this.len[i - 1], b = this.len[i], k = b > a ? (L - a) / (b - a) : 0; return [lerp(this.pts[i - 1][0], this.pts[i][0], k), lerp(this.pts[i - 1][1], this.pts[i][1], k)]; },
    d(u = 1) { const L = clamp(u) * this.total; let d = `M${f(this.pts[0][0])},${f(this.pts[0][1])}`; for (let i = 1; i < this.pts.length && this.len[i] <= L; i++) d += ` L${f(this.pts[i][0])},${f(this.pts[i][1])}`; const e = this.at(u); return d + ` L${f(e[0])},${f(e[1])}`; } };
}

/* ---------- characters (fictional A and B) ---------- */
const CH = {
  A: { skin: '#f0cdae', hair: '#2f2a27', top: '#3e5a8a', top2: '#334b74', pants: '#3b3b46', shoe: '#5a4433', ink: '#2f5a96' },
  B: { skin: '#f6d8c2', hair: '#4b3027', top: '#efe1c8', top2: '#e2d0b2', pants: '#7a6352', shoe: '#8c4a38', scarf: '#d4573f', ink: '#c24a35' },
};
/* person(who, p): feet at (p.x, p.y). p.s scale, p.face 1 right / -1 left, p.walk phase (radians) or null,
   p.aL/p.aR arm angles in degrees from straight down (outward positive, 180 = straight up), p.eL/p.eR elbow bend,
   p.eyes: dot|happy|glare|closed|wide|sparkle|side, p.mouth: smile|open|flat|frown|o|smug|grin|wave, p.look -1..1,
   p.sweat 0..1, p.blush, p.tilt degrees, p.bob px, p.hold: svg drawn at the right hand (local coords) */
function person(who, p) {
  const c = CH[who], s = p.s || 1, face = p.face || 1, ph = p.walk;
  const swing = ph != null ? Math.sin(ph) * 26 : (p.stance || 0);
  const tt = p.t || 0, breath = ph == null ? Math.sin(tt * 2.3 + (who === 'A' ? 0 : 1.7)) * 1.6 : 0;
  const bob = (ph != null ? -Math.abs(Math.cos(ph)) * 7 : 0) + (p.bob || 0) + breath;
  const hipY = -84 + bob;
  let back = '', legs = '', front = '';
  // legs
  for (const k of [-1, 1]) {
    const a = (k * swing) * Math.PI / 180, hx = k * 15, fx = hx + Math.sin(a) * 84, fy = hipY + Math.cos(a) * 84 - bob * .6;
    legs += P(capsule(hx, hipY, fx, fy - 4, 24), c.pants);
    legs += EL(fx + 9, fy - 4, 19, 10, c.shoe);
  }
  // arms: shoulder, elbow, hand
  const arm = (k, ang, bend) => {
    const sx = k * 31, sy = -176 + bob, a = ang * Math.PI / 180, l1 = 42, l2 = 40;
    const ex = sx + k * Math.sin(a) * l1, ey = sy + Math.cos(a) * l1;
    const a2 = a + (bend || 0) * Math.PI / 180, hx = ex + k * Math.sin(a2) * l2, hy = ey + Math.cos(a2) * l2;
    return { d: P(capsule(sx, sy, ex, ey, 22), c.top2, { sw: 3 }) + P(capsule(ex, ey, hx, hy, 20), c.top2, { sw: 3 }) + C(hx, hy, 12, c.skin), hx, hy };
  };
  const armL = arm(-1, p.aL ?? 12, p.eL), armR = arm(1, p.aR ?? 12, p.eR);
  // body
  const by = bob;
  let body = '';
  if (who === 'A') {
    body += P(`M-41,${-78 + by} Q-47,${-148 + by} -33,${-188 + by} Q0,${-201 + by} 33,${-188 + by} Q47,${-148 + by} 41,${-78 + by} Q0,${-70 + by} -41,${-78 + by} Z`, c.top);
    body += L(`M-22,${-112 + by} Q0,${-106 + by} 22,${-112 + by}`, shade(c.top, -.25), 3);
    body += L(`M-9,${-186 + by} L-11,${-158 + by} M9,${-186 + by} L11,${-158 + by}`, '#e8e2d6', 3, { keep: true });
  } else {
    body += P(`M-52,${-76 + by} Q-44,${-150 + by} -30,${-188 + by} Q0,${-199 + by} 30,${-188 + by} Q44,${-150 + by} 52,${-76 + by} Q0,${-68 + by} -52,${-76 + by} Z`, c.top);
    body += C(0, -140 + by, 3.5, shade(c.top, -.35), { bare: true }) + C(0, -112 + by, 3.5, shade(c.top, -.35), { bare: true });
    body += P(`M-34,${-193 + by} Q0,${-176 + by} 34,${-193 + by} L34,${-178 + by} Q0,${-160 + by} -34,${-178 + by} Z`, c.scarf);
    const sw = Math.sin((p.t || 0) * 5) * 4 + (ph != null ? Math.sin(ph) * 5 : 0);
    body += P(`M12,${-180 + by} L${24 + sw},${-132 + by} L${10 + sw},${-128 + by} L2,${-176 + by} Z`, c.scarf);
  }
  // head
  const hx0 = face * 0, hy = -256 + bob;
  let head = '';
  if (who === 'B') head += P(`M-73,${hy + 50} Q-86,${hy - 36} -50,${hy - 66} Q0,${hy - 92} 50,${hy - 66} Q86,${hy - 36} 73,${hy + 50} Q62,${hy + 58} 54,${hy + 44} L-54,${hy + 44} Q-62,${hy + 58} -73,${hy + 50} Z`, c.hair);
  head += C(0, hy, 63, c.skin);
  if (p.blush !== 0) head += EL(-36, hy + 22, 12, 7, '#f19c8b', { bare: true, op: (p.blush ?? .45) }) + EL(36, hy + 22, 12, 7, '#f19c8b', { bare: true, op: (p.blush ?? .45) });
  const lk = (p.look || 0) * 7, ey = hy + 2;
  const ink = ST.ink;
  const eye = (x) => {
    const blink = p.t != null && (p.eyes || 'dot') === 'dot' && ((tt * .31 + (who === 'A' ? .2 : .6)) % 1) < .035;
    switch (blink ? 'closed' : (p.eyes || 'dot')) {
      case 'happy': return `<path d="M${f(x - 10)},${f(ey + 4)} Q${f(x)},${f(ey - 9)} ${f(x + 10)},${f(ey + 4)}" fill="none" stroke="${ink}" stroke-width="4.5" stroke-linecap="round"/>`;
      case 'closed': return `<path d="M${f(x - 10)},${f(ey + 1)} Q${f(x)},${f(ey + 6)} ${f(x + 10)},${f(ey + 1)}" fill="none" stroke="${ink}" stroke-width="4" stroke-linecap="round"/>`;
      case 'glare': return `<circle cx="${f(x + lk)}" cy="${f(ey + 2)}" r="5" fill="${ink}"/><path d="M${f(x - 13)},${f(ey - 9 + (x < 0 ? -4 : 4))} L${f(x + 13)},${f(ey - 9 + (x < 0 ? 4 : -4))}" stroke="${ink}" stroke-width="4.5" stroke-linecap="round"/>`;
      case 'wide': return `<circle cx="${f(x)}" cy="${f(ey)}" r="11" fill="#fffdf8" stroke="${ink}" stroke-width="2.5"/><circle cx="${f(x + lk)}" cy="${f(ey)}" r="5.5" fill="${ink}"/>`;
      case 'sparkle': return `<circle cx="${f(x + lk)}" cy="${f(ey)}" r="8.5" fill="${ink}"/><circle cx="${f(x + lk + 3)}" cy="${f(ey - 3)}" r="3" fill="#fffdf8"/><circle cx="${f(x + lk - 2.5)}" cy="${f(ey + 3)}" r="1.5" fill="#fffdf8"/>`;
      default: return `<circle cx="${f(x + lk)}" cy="${f(ey)}" r="6" fill="${ink}"/>`;
    }
  };
  head += eye(-22) + eye(22);
  if (p.brows) head += `<path d="M-32,${f(ey - 20)} L-12,${f(ey - 15)} M32,${f(ey - 20)} L12,${f(ey - 15)}" stroke="${ink}" stroke-width="4" stroke-linecap="round"/>`;
  const my = hy + 30;
  switch (p.mouth || 'smile') {
    case 'open': head += `<path d="M-14,${f(my - 4)} Q0,${f(my - 2)} 14,${f(my - 4)} Q12,${f(my + 14)} 0,${f(my + 15)} Q-12,${f(my + 14)} -14,${f(my - 4)} Z" fill="#8c3a2e" stroke="${ink}" stroke-width="3" stroke-linejoin="round"/>`; break;
    case 'flat': head += `<path d="M-9,${f(my)} L9,${f(my)}" stroke="${ink}" stroke-width="4" stroke-linecap="round"/>`; break;
    case 'frown': head += `<path d="M-10,${f(my + 4)} Q0,${f(my - 5)} 10,${f(my + 4)}" fill="none" stroke="${ink}" stroke-width="4" stroke-linecap="round"/>`; break;
    case 'o': head += `<ellipse cx="0" cy="${f(my + 2)}" rx="6" ry="8" fill="#8c3a2e" stroke="${ink}" stroke-width="3"/>`; break;
    case 'smug': head += `<path d="M-10,${f(my + 1)} Q4,${f(my + 6)} 14,${f(my - 5)}" fill="none" stroke="${ink}" stroke-width="4" stroke-linecap="round"/>`; break;
    case 'grin': head += `<path d="M-15,${f(my - 2)} Q0,${f(my + 14)} 15,${f(my - 2)} Z" fill="#fffdf8" stroke="${ink}" stroke-width="3.5" stroke-linejoin="round"/>`; break;
    case 'wave': head += `<path d="M-12,${f(my + 2)} q4,-5 8,0 q4,5 8,0 q4,-5 8,0" fill="none" stroke="${ink}" stroke-width="3.5" stroke-linecap="round"/>`; break;
    default: head += `<path d="M-10,${f(my)} Q0,${f(my + 9)} 10,${f(my)}" fill="none" stroke="${ink}" stroke-width="4" stroke-linecap="round"/>`;
  }
  // hair front
  if (who === 'A') {
    head += P(`M-65,${hy - 6} Q-66,${hy - 70} 0,${hy - 70} Q66,${hy - 70} 65,${hy - 6} Q52,${hy - 36} 18,${hy - 34} Q-12,${hy - 46} -40,${hy - 30} Q-56,${hy - 24} -65,${hy - 6} Z`, c.hair);
    head += P(`M-2,${hy - 66} Q8,${hy - 100} 26,${hy - 88} Q12,${hy - 84} 8,${hy - 66} Z`, c.hair);
    // glasses
    head += `<g fill="#ffffff" fill-opacity=".18" stroke="${ink}" stroke-width="4"><circle cx="-22" cy="${f(ey)}" r="19"/><circle cx="22" cy="${f(ey)}" r="19"/><path d="M-3,${f(ey - 2)} Q0,${f(ey - 6)} 3,${f(ey - 2)}" fill="none"/></g>`;
  } else {
    head += P(`M-62,${hy - 8} Q-60,${hy - 68} 0,${hy - 69} Q60,${hy - 68} 62,${hy - 8} Q44,${hy - 30} 22,${hy - 22} Q0,${hy - 34} -22,${hy - 22} Q-44,${hy - 30} -62,${hy - 8} Z`, c.hair);
  }
  if (p.sweat) {
    const u = p.sweat;
    head += P(`M${f(58)},${f(hy - 24 + u * 10)} q7,12 0,17 q-7,-5 0,-17 Z`, '#8fc4e6', { sw: 2 });
    if (u > .4) head += P(`M${f(-62)},${f(hy - 10 + u * 14)} q6,10 0,14 q-6,-4 0,-14 Z`, '#8fc4e6', { sw: 2 });
  }
  const tilt = p.tilt || 0;
  const headG = G(head, `rotate(${f(tilt)} 0 ${f(hy + 40)})`);
  const hold = p.hold ? G(p.hold, `translate(${f(armR.hx)},${f(armR.hy)})`) : '';
  const holdL = p.holdL ? G(p.holdL, `translate(${f(armL.hx)},${f(armL.hy)})`) : '';
  const shadowE = p.noShadow ? '' : EL(0, 2, 56, 10, '#000000', { bare: true, op: .12 });
  const inner = shadowE + armL.d + holdL + legs + body + armR.d + hold + headG;
  return G(inner, `translate(${f(p.x)},${f(p.y)}) rotate(${f(p.rot || 0)}) scale(${f(face * s * 100) / 100},${f(s * 100) / 100})`);
}

/* the orange cat (running gag). p.run phase or null, p.bun, p.eyes 'innocent'|'dot', p.face */
function cat(p) {
  const s = p.s || 1, face = p.face || 1, ph = p.run;
  const o = '#e8913f', o2 = '#c96d28', cream = '#f8e3c4';
  const bob = ph != null ? -Math.abs(Math.sin(ph)) * 8 : 0;
  let g = '';
  g += EL(0, 2, 60, 9, '#000000', { bare: true, op: .12 });
  const tailW = Math.sin((p.t || 0) * 6) * 10;
  g += L(`M-58,${f(-52 + bob)} Q-92,${f(-70 + bob + tailW)} -86,${f(-108 + bob + tailW)}`, o2, 15);
  for (const [lx, k] of [[-34, 0], [-18, 1], [26, 1], [42, 0]]) {
    const a = ph != null ? Math.sin(ph + k * Math.PI) * 34 * Math.PI / 180 : 0;
    g += P(capsule(lx, -36 + bob, lx + Math.sin(a) * 34, -36 + bob + Math.cos(a) * 34, 15), k ? o : o2, { sw: 3 });
  }
  g += EL(0, -52 + bob, 62, 32, o);
  g += EL(6, -40 + bob, 40, 16, cream, { bare: true });
  g += L(`M-30,${f(-80 + bob)} q4,14 0,22 M-10,${f(-83 + bob)} q4,14 0,22 M10,${f(-83 + bob)} q4,14 0,22`, o2, 5);
  const hx = 56, hy = -86 + bob;
  g += P(`M${hx - 30},${hy - 14} L${hx - 26},${hy - 48} L${hx - 6},${hy - 28} Z`, o) + P(`M${hx + 30},${hy - 14} L${hx + 26},${hy - 48} L${hx + 6},${hy - 28} Z`, o);
  g += C(hx, hy, 34, o);
  g += L(`M${hx - 8},${hy - 30} l-2,10 M${hx + 4},${hy - 32} l0,10`, o2, 4);
  const ink = ST.ink;
  if (p.eyes === 'innocent') {
    for (const ex of [hx - 13, hx + 13]) g += `<circle cx="${ex}" cy="${f(hy - 2)}" r="9.5" fill="${ink}"/><circle cx="${ex + 3}" cy="${f(hy - 6)}" r="3.5" fill="#fffdf8"/><circle cx="${ex - 3}" cy="${f(hy + 2)}" r="1.6" fill="#fffdf8"/>`;
  } else {
    for (const ex of [hx - 13, hx + 13]) g += `<path d="M${ex - 6},${f(hy - 2)} L${ex + 6},${f(hy - 2)}" stroke="${ink}" stroke-width="4" stroke-linecap="round"/>`;
  }
  g += `<path d="M${hx - 4},${f(hy + 9)} L${hx + 4},${f(hy + 9)} L${hx},${f(hy + 14)} Z" fill="#e57d7d"/>`;
  g += `<path d="M${hx + 22},${f(hy + 10)} l22,-4 M${hx + 22},${f(hy + 16)} l22,4 M${hx - 22},${f(hy + 10)} l-22,-4 M${hx - 22},${f(hy + 16)} l-22,4" stroke="${ink}" stroke-width="2" stroke-linecap="round" opacity=".6"/>`;
  if (p.bun) g += bun(hx + 24, hy + 26, .8);
  return G(g, `translate(${f(p.x)},${f(p.y)}) scale(${f(face * s * 100) / 100},${f(s * 100) / 100})`);
}
function bun(x, y, s = 1) {
  return G(P('M-24,6 Q-26,-18 0,-20 Q26,-18 24,6 Q0,12 -24,6 Z', '#fbf5ea', { sw: 3 }) + L('M-8,-14 Q0,-6 0,-20 Q0,-6 8,-14 M-2,-18 Q0,-10 2,-18', '#d8c7aa', 2.5), `translate(${f(x)},${f(y)}) scale(${s})`);
}

/* ---------- words on screen ---------- */
const FONT = `font-family="'LXGW WenKai', 'WenQuanYi Zen Hei', sans-serif"`;
const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const textW = (s, size) => [...s].reduce((w, ch) => w + (/[\x20-\x7e]/.test(ch) ? .56 : 1) * size, 0);
/* typewriter: show the first n characters of s at progress u (about 16 characters a second) */
const typed = (s, lt, start, cps = 16) => { const n = Math.floor((lt - start) * cps) + 1; return [...s].slice(0, clamp(n, 0, 999)).join(''); };
function txt(x, y, s, size, color, o = {}) {
  return `<text x="${f(x)}" y="${f(y)}" font-size="${size}" fill="${color}" ${FONT} text-anchor="${o.anchor || 'middle'}"${o.weight ? ` font-weight="${o.weight}"` : ''}${o.op != null ? ` opacity="${o.op}"` : ''}${o.ls ? ` letter-spacing="${o.ls}"` : ''}>${esc(s)}</text>`;
}
/* speech bubble: (x,y) is where the tail points; the bubble sits above (o.side 'left' puts it to the left) */
function bubble(x, y, s, who, lt, start, o = {}) {
  if (lt < start) return '';
  const u = seg(lt, start, start + .32), size = o.size || 46, full = o.text || s;
  const shown = o.instant ? full : typed(full, lt, start + .12, o.cps || 15);
  const w = textW(full, size) + 64, h = size + 46, ink = CH[who] ? CH[who].ink : who;
  const dx = o.dx ?? (o.side === 'left' ? -w * .72 : -w * .28), dy = o.dy ?? -h - 34;
  const bx = x + dx, by = y + dy;
  const tx = clamp(x, bx + 30, bx + w - 30);
  const sc = lerp(.55, 1, E.back(u)), op = clamp(u * 3);
  const tailBase = o.side === 'left' ? [tx - 34, tx - 6] : [tx + 6, tx + 34];
  const shape = `<path d="M${f(bx + 26)},${f(by)} H${f(bx + w - 26)} Q${f(bx + w)},${f(by)} ${f(bx + w)},${f(by + 26)} V${f(by + h - 26)} Q${f(bx + w)},${f(by + h)} ${f(bx + w - 26)},${f(by + h)} H${f(tailBase[1])} L${f(x)},${f(y)} L${f(tailBase[0])},${f(by + h)} H${f(bx + 26)} Q${f(bx)},${f(by + h)} ${f(bx)},${f(by + h - 26)} V${f(by + 26)} Q${f(bx)},${f(by)} ${f(bx + 26)},${f(by)} Z" fill="#fffdf8" stroke="${ink}" stroke-width="4" stroke-linejoin="round"/>`;
  const t = txt(bx + w / 2, by + h / 2 + size * .36, shown, size, ink);
  const ghost = `<text x="${f(bx + w / 2)}" y="${f(by + h / 2 + size * .36)}" font-size="${size}" ${FONT} text-anchor="middle" fill="none">${esc(full)}</text>`;
  return G(shape + t + ghost, `translate(${f(x)},${f(y)}) scale(${f(sc * 1000) / 1000}) translate(${f(-x)},${f(-y)})`, `opacity="${f(op * 100) / 100}"`);
}
/* sticky note slapped on: paper, a strip of tape, the words in the writer's colour */
function note(x, y, s, who, lt, start, o = {}) {
  if (lt < start) return '';
  const u = seg(lt, start, start + .28), size = o.size || 52, ink = CH[who] ? CH[who].ink : who;
  const w = textW(s, size) + 70, h = size + 64, rot = o.rot ?? -3;
  const sc = lerp(1.35, 1, E.out(u)), op = clamp(u * 2.5);
  const paper = o.paper || '#fbf1c9';
  const g = `<rect x="${f(-w / 2 + 6)}" y="${f(-h / 2 + 8)}" width="${f(w)}" height="${f(h)}" fill="#000" opacity=".12" rx="4"/>` +
    `<rect x="${f(-w / 2)}" y="${f(-h / 2)}" width="${f(w)}" height="${f(h)}" fill="${paper}" rx="4"/>` +
    `<rect x="-58" y="${f(-h / 2 - 16)}" width="116" height="32" fill="#f4eedf" opacity=".82" transform="rotate(${-rot * 1.6} 0 ${f(-h / 2)})"/>` +
    txt(0, size * .36, s, size, ink);
  return G(g, `translate(${f(x)},${f(y)}) rotate(${rot}) scale(${f(sc * 1000) / 1000})`, `opacity="${f(op * 100) / 100}"`);
}

/* ---------- filters and frame ---------- */
function defs() {
  const seed = boilSeed(), gr = ST.grain || {};
  return `<defs>
  <filter id="cut1" x="-10%" y="-10%" width="120%" height="125%"><feDropShadow dx="3" dy="7" stdDeviation="3.5" flood-color="#2e1d0c" flood-opacity=".42"/></filter>
  <filter id="cut2" x="-10%" y="-10%" width="120%" height="125%"><feDropShadow dx="6" dy="14" stdDeviation="6" flood-color="#2e1d0c" flood-opacity=".4"/></filter>
  <filter id="paperF" x="-2%" y="-2%" width="104%" height="104%"><feTurbulence type="fractalNoise" baseFrequency=".09" numOctaves="2" seed="21" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="3.2" xChannelSelector="R" yChannelSelector="G" result="d"/><feTurbulence type="fractalNoise" baseFrequency=".035 .5" numOctaves="2" seed="9" result="fib"/><feColorMatrix in="fib" type="matrix" values="0 0 0 0 1  0 0 0 0 1  0 0 0 0 1  0 0 0 -.35 .2" result="fibA"/><feComposite in="fibA" in2="d" operator="in" result="fibIn"/><feMerge><feMergeNode in="d"/><feMergeNode in="fibIn"/></feMerge></filter>
  <filter id="whipB" x="-5%" y="0" width="110%" height="100%"><feGaussianBlur stdDeviation="70 0"/></filter>
  <filter id="brushF" x="-2%" y="-2%" width="104%" height="104%"><feTurbulence type="fractalNoise" baseFrequency=".03" numOctaves="2" seed="7" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="5" xChannelSelector="R" yChannelSelector="G"/></filter>
  <filter id="crayonF" filterUnits="userSpaceOnUse" x="-700" y="-700" width="3320" height="2480"><feTurbulence type="fractalNoise" baseFrequency=".022" numOctaves="2" seed="${seed}" result="n1"/><feDisplacementMap in="SourceGraphic" in2="n1" scale="7" xChannelSelector="R" yChannelSelector="G" result="d"/><feTurbulence type="fractalNoise" baseFrequency=".55 .035" numOctaves="3" seed="14" result="n2"/><feColorMatrix in="n2" type="matrix" values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  -3.5 0 0 0 2.7" result="m"/><feComposite in="d" in2="m" operator="in" result="c"/><feFlood flood-color="#fff8ea" result="paper"/><feComposite in="SourceGraphic" in2="paper" operator="over" result="under"/><feComponentTransfer in="under" result="pale"><feFuncA type="linear" slope=".35"/></feComponentTransfer><feMerge><feMergeNode in="pale"/><feMergeNode in="c"/></feMerge></filter>
  <filter id="grain" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency="${gr.freq || '.75'}" numOctaves="3" seed="2"/><feColorMatrix type="matrix" values="0 0 0 0 .35  0 0 0 0 .27  0 0 0 0 .17  0 0 0 ${gr.a || .55} -.2"/></filter>
  <filter id="silF" x="0" y="0" width="100%" height="100%"><feFlood flood-color="${ST.solidUnder || ST.bg}"/><feComposite in2="SourceAlpha" operator="in"/></filter>
  <filter id="soft"><feGaussianBlur stdDeviation="18"/></filter>
  <filter id="soft6"><feGaussianBlur stdDeviation="6"/></filter>
  <radialGradient id="lamp"><stop offset="0" stop-color="#ffe6a8" stop-opacity=".95"/><stop offset=".35" stop-color="#ffcf7a" stop-opacity=".4"/><stop offset="1" stop-color="#ffcf7a" stop-opacity="0"/></radialGradient>
  ${ST.defs ? ST.defs() : ''}
  <radialGradient id="sunglow"><stop offset="0" stop-color="#fff3c4" stop-opacity="1"/><stop offset=".3" stop-color="#ffd27a" stop-opacity=".55"/><stop offset="1" stop-color="#ff9e6a" stop-opacity="0"/></radialGradient>
</defs>`;
}
const wrapScene = sc => ST.wrap ? ST.wrap(sc) : `<g>${sc}</g>`;
const grainOverlay = () => (ST.grain ? `<rect width="${W}" height="${H}" filter="url(#grain)" opacity="${ST.grain.op}" style="mix-blend-mode:multiply"/>` : '') + (ST.over ? ST.over() : '');
