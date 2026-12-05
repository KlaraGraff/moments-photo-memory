/* 《雨城三日》vlog cut. The first sample's scenes are treated as footage: each vlog shot plays a slice of
   an old scene (re-timed) through a new camera (close-ups, handheld wobble, punch-ins), with vlog dressing on
   top: subtitles at the bottom, place and time stickers, DAY cards. Cuts land on the beat (120 bpm). */
'use strict';
QUOTES.A1r = '这次是真的快到了！';
const V1 = SHOTS.slice();            // the first sample's scenes = footage
const BEAT = .5;
const src = (i, t) => { const r = V1[i].draw(t); return r; };
/* handheld phone camera: slow drift + a little rotation */
const hand = (lt, amp = 1, seed = 0) => ({ x: (Math.sin(lt * 1.7 + seed) * 7 + Math.sin(lt * 4.1 + seed * 2) * 3) * amp, y: (Math.cos(lt * 1.3 + seed) * 6 + Math.sin(lt * 3.3 + seed) * 2.5) * amp, r: Math.sin(lt * 1.1 + seed) * .5 * amp });
const vcam = (cx, cy, k, h) => `${h ? `rotate(${f(h.r * 100) / 100} 960 540) ` : ''}${camT(cx + (h ? h.x / k : 0), cy + (h ? h.y / k : 0), k)}`;
const punch = (lt, at, amt = .12, d = .14) => 1 + amt * E.out(seg(lt, at, at + d));

/* ---------- vlog dressing (screen space, crisp) ---------- */
function subtitle(lt, start, who, s, end = 99) {
  if (lt < start || lt > end) return '';
  const size = 58, ink = CH[who].ink, w = textW(s, size), total = 70 + 18 + w, x0 = -total / 2;
  const op = clamp((lt - start) / .06);
  return G(`<rect x="${f(x0)}" y="-50" width="70" height="62" rx="14" fill="${ink}"/>` + txt(x0 + 35, 0, who, 42, '#fffdf8') +
    `<text x="${f(x0 + 88)}" y="2" font-size="${size}" ${FONT} text-anchor="start" fill="#fffdf8" stroke="#1d1a17" stroke-width="10" stroke-linejoin="round" paint-order="stroke">${esc(s)}</text>`,
    'translate(960,990)', `opacity="${f(op * 100) / 100}"`);
}
function pin(x, y, s = 1) { return G(`<path d="M0,-24 C13,-24 20,-13 20,-4 C20,10 0,26 0,26 C0,26 -20,10 -20,-4 C-20,-13 -13,-24 0,-24 Z" fill="#d6402f"/><circle cx="0" cy="-4" r="7" fill="#fffdf8"/>`, `translate(${f(x)},${f(y)}) scale(${s})`); }
function locTag(lt, start, place, time, o = {}) {
  if (lt < start) return '';
  const u = E.back(seg(lt, start, start + .22)), size = 40, w = textW(place, size) + (time ? textW(' · ' + time, 34) : 0) + 96;
  const x = o.x ?? 70, y = o.y ?? 70;
  return G(`<rect x="3" y="5" width="${f(w)}" height="70" rx="35" fill="#000" opacity=".16"/><rect width="${f(w)}" height="70" rx="35" fill="#fffdf8"/>` + pin(44, 37, .95) +
    txt(76, 49, place, size, '#2a2622', { anchor: 'start' }) + (time ? txt(76 + textW(place, size), 48, ' · ' + time, 34, '#8a7a68', { anchor: 'start' }) : ''),
    `translate(${x},${y}) rotate(${o.rot ?? -2}) scale(${f(u * 1000) / 1000})`);
}
function clockTag(lt, start, from, to, prog, o = {}) {
  if (lt < start) return '';
  const u = E.back(seg(lt, start, start + .2));
  const [h1, m1] = from.split(':').map(Number), [h2, m2] = to.split(':').map(Number);
  const mins = Math.round(lerp(h1 * 60 + m1, h2 * 60 + m2, clamp(prog)));
  const now = `${String(Math.floor(mins / 60)).padStart(2, '0')}:${String(mins % 60).padStart(2, '0')}`;
  const ang = mins * 6;
  return G(`<rect x="3" y="5" width="300" height="84" rx="20" fill="#000" opacity=".16"/><rect width="300" height="84" rx="20" fill="#1d1a17" opacity=".82"/>` +
    `<circle cx="44" cy="42" r="24" fill="none" stroke="#fffdf8" stroke-width="4"/><path d="M44,42 L44,26 M44,42 L${f(44 + Math.sin(ang * Math.PI / 180) * 18)},${f(42 - Math.cos(ang * Math.PI / 180) * 18)}" stroke="#fffdf8" stroke-width="4" stroke-linecap="round"/>` +
    txt(84, 58, now, 46, '#fffdf8', { anchor: 'start' }) + (o.ff ? `<path d="M230,26 l24,16 l-24,16 Z M256,26 l24,16 l-24,16 Z" fill="#f6c453"/>` : ''),
    `translate(${o.x ?? 1540},${o.y ?? 70}) scale(${f(u * 1000) / 1000})`);
}
function sticker(lt, start, x, y, s, who, o = {}) {
  if (lt < start) return '';
  const u = seg(lt, start, start + .18), size = o.size || 60, ink = CH[who] ? CH[who].ink : who, w = textW(s, size) + 60, h = size + 40;
  const sc = lerp(1.5, 1, E.out(u));
  return G(`<rect x="${f(-w / 2 + 5)}" y="${f(-h / 2 + 7)}" width="${f(w)}" height="${f(h)}" rx="16" fill="#000" opacity=".18"/><rect x="${f(-w / 2)}" y="${f(-h / 2)}" width="${f(w)}" height="${f(h)}" rx="16" fill="#fffdf8" stroke="${ink}" stroke-width="5"/>` + txt(0, size * .36, s, size, ink) + (o.arrow ? `<path d="${o.arrow}" fill="none" stroke="${ink}" stroke-width="7" stroke-linecap="round" stroke-linejoin="round"/>` : ''),
    `translate(${f(x)},${f(y)}) rotate(${o.rot ?? -4}) scale(${f(sc * 1000) / 1000})`, `opacity="${f(clamp(u * 3) * 100) / 100}"`);
}
function bigNum(lt, start, x, y, s, color) {
  if (lt < start) return '';
  const u = seg(lt, start, start + .16), sc = lerp(2.2, 1, E.out(u)), op = clamp(u * 3) * (1 - seg(lt, start + .45, start + .6));
  return G(`<text x="0" y="0" font-size="180" ${FONT} font-weight="700" text-anchor="middle" fill="${color}" stroke="#fffdf8" stroke-width="12" paint-order="stroke">${esc(s)}</text>`, `translate(${f(x)},${f(y)}) scale(${f(sc * 100) / 100})`, `opacity="${f(op * 100) / 100}"`);
}
function flash(lt, d = .14) { const o = 1 - seg(lt, 0, d); return o > 0 ? `<rect width="${W}" height="${H}" fill="#ffffff" opacity="${f(o * 100) / 100}"/>` : ''; }

/* ---------- vlog shots ---------- */
const beats = n => n * BEAT;
/* a shot cut from old footage: old scene i from time t0 at speed sp, through camera fn */
function cut(n, i, t0, sp, camFn, uiFn = () => '', o = {}) {
  return Object.assign({ dur: beats(n), draw(lt) { const r = src(i, t0 + lt * sp); return { scene: r.scene, words: o.keepWords ? r.words : '', cam: camFn(lt), ui: uiFn(lt), fg: o.fg ? o.fg(lt) : '' }; } }, o);
}
function dayCard(n, day, date, sub, col) {
  return { dur: beats(3), id: 'day' + day, tr: 'whip', draw(lt) {
    let g = `<rect x="-200" y="-200" width="${W + 400}" height="${H + 400}" ${paint(col, { bare: true })}/>`;
    const r = rng(day * 7); for (let i = 0; i < 9; i++) g += C(r() * W, r() * H, 30 + r() * 90, shade(col, .18), { bare: true, op: .5 });
    const u = E.out(seg(lt, .05, .4));
    g += L(`M${f(660)},700 Q960,${f(680 + Math.sin(lt * 3) * 4)} ${f(660 + 600 * u)},690`, shade(col, -.45), 12, { keep: true });
    const sc = lerp(1.6, 1, E.out(seg(lt, 0, .22)));
    const ui = G(`<text x="0" y="0" font-size="230" ${FONT} font-weight="700" text-anchor="middle" fill="${shade(col, -.62)}" stroke="#fffdf8" stroke-width="16" paint-order="stroke" letter-spacing="10">DAY ${day}</text>`, `translate(960,560) scale(${f(sc * 1000) / 1000})`) +
      txt(960, 790, date, 56, shade(col, -.6), { op: f(seg(lt, .2, .35) * 100) / 100 }) + (sub ? txt(960, 870, sub, 46, shade(col, -.5), { op: f(seg(lt, .35, .5) * 100) / 100 }) : '');
    return { scene: g, words: '', cam: '', ui };
  } };
}
/* new footage: day 3 morning, sneaking back to the noodle shop */
function sneakShot(n) {
  return { dur: beats(n), draw(lt) {
    let g = sky('skv3', [[0, '#f5e2b8'], [1, '#fbf3e2']]);
    g += `<circle cx="260" cy="260" r="200" fill="url(#sunglow)" opacity=".8"/>` + C(260, 260, 56, '#f8cf6a', { bare: true });
    g += shopStreet(lt + 3);
    const u = lt / (n * BEAT), bx = lerp(150, 1060, u), ax = bx - 190, ph = lt * 7;
    g += layer(person('A', { x: ax, y: 880, s: 1.15, face: 1, walk: ph + 1.4, eyes: 'dot', look: 1, mouth: 'o', t: lt, aL: 30, aR: 30 }) +
      person('B', { x: bx, y: 880, s: 1.12, face: 1, walk: ph, eyes: 'happy', mouth: 'smug', t: lt, aL: 50, eL: 60, aR: 120, eR: 40, bob: -Math.abs(Math.sin(ph)) * 6 }), 2);
    return { scene: g, words: '', cam: vcam(Math.max(bx - 120, 740), 620, 1.35, hand(lt, 1.4, 3)), ui: subtitle(lt, .15, 'B', q('B5', '最后一天早上偷偷又去吃了那家面')) + locTag(lt, .1, '面馆', '08:07') };
  } };
}
/* B's hand covers the lens */
function handFg(lt, start) {
  const u = E.out(seg(lt, start, start + .2)); if (u <= 0) return '';
  const x = lerp(-900, 960, u), y = lerp(1500, 560, u);
  let g = '';
  const c = CH.B.skin;
  g += P(capsule(x - 500, y + 700, x - 120, y + 200, 360), CH.B.top2);
  g += EL(x, y, 420, 470, c);
  [[-260, -380, -12], [-90, -470, -4], [80, -460, 5], [240, -380, 14]].forEach(([dx, dy, a]) => { g += P(capsule(x + dx * .7, y - 150, x + dx, y + dy, 150), c); });
  g += P(capsule(x + 300, y + 60, x + 560, y - 160, 160), c);
  g += EL(x - 40, y - 40, 260, 280, shade(c, -.08), { bare: true, op: .5 });
  const dark = seg(lt, start + .5, start + .8);
  return g + (dark > 0 ? `<rect x="-100" y="-100" width="${W + 200}" height="${H + 200}" fill="#151311" opacity="${f(dark * .85 * 100) / 100}"/>` : '');
}
function endCard() {
  return { dur: beats(5), tr: 'whip', draw(lt) {
    const r = src(0, 6.3);
    const k = lerp(1.04, .98, E.out(seg(lt, 0, 2.5)));
    const line = (y, s, size, color, start, o = {}) => lt < start ? '' : txt(960, y, s, size, color, Object.assign({ op: f(clamp((lt - start) / .25) * 100) / 100 }, o));
    let ui = `<rect width="${W}" height="${H}" fill="#fbf6ea" opacity="${f(E.out(seg(lt, .1, .5)) * .72 * 100) / 100}"/>`;
    ui += line(330, '雨城三日', 150, '#2a2622', .2, { ls: 14 }) + line(450, '三天 · 4 个地方 · 41 张吃的', 50, '#5a4c3e', .55);
    ui += line(600, '主演：A & B　剪辑和绘画：Claude', 46, '#3a332c', .9) + line(720, '五分钟计数：第 4 次', 54, '#c24a35', 1.25);
    let tally = ''; for (let i = 0; i < 4; i++) { const v = E.out(seg(lt, 1.45 + i * .14, 1.55 + i * .14)); if (v > 0) tally += `<path d="M${f(1240 + i * 24)},680 l${f(4 * v)},${f(50 * v)}" stroke="#c24a35" stroke-width="7" stroke-linecap="round"/>`; }
    return { scene: r.scene, words: '', cam: camT(960, 540, k), ui: ui + tally };
  } };
}

const VLOG = [
  // hook: four quick moments, then the title over the route
  cut(2, 4, 3.15, 1, lt => vcam(860, 520, 1.55, hand(lt, 1.5, 1)), lt => '', { id: 'hook-umbrella' }),
  cut(2, 5, 2.05, .25, lt => vcam(840, 700, 2.5 * punch(lt, 0, .08), hand(lt, .8, 2)), lt => '', { id: 'hook-cat' }),
  cut(2, 3, .9, 1, lt => vcam(1000, 560, 1.45, hand(lt, 1.2, 3)), lt => '', { id: 'hook-noodle' }),
  cut(2, 6, .6, .5, lt => vcam(500, 650, 2.0, hand(lt, 1, 4)), lt => '', { id: 'hook-sunset' }),
  cut(4, 0, .3, 2.3, lt => camT(960, 540, lerp(1.12, 1.02, E.out(seg(lt, 0, 2)))), lt => lt < .25 ? '' :
    G(`<text x="0" y="0" font-size="170" ${FONT} font-weight="700" text-anchor="middle" fill="#2a2622" stroke="#fbf6ea" stroke-width="16" paint-order="stroke" letter-spacing="16">雨城三日</text>`, `translate(960,520) scale(${f(lerp(1.4, 1, E.out(seg(lt, .25, .45))) * 1000) / 1000})`) +
    (lt > .6 ? txt(960, 640, '三天 · 4 个地方', 56, '#5a4c3e', { op: f(seg(lt, .6, .8) * 100) / 100 }) : ''), { id: 'title', tr: 'whip' }),
  // day 1
  dayCard(3, 1, '12.01 周五', '到了雨城', '#e9c98f'),
  cut(4, 1, 0, .8, lt => vcam(lerp(420, 860, E.inOut(lt / 2)), 600, 1.18, hand(lt, 1.6, 5)), lt => locTag(lt, .15, '码头', '10:24'), { id: 'pier-walk' }),
  cut(4, 1, 1.55, .75, lt => vcam(1050, 640, 1.85 * punch(lt, .35, .06), hand(lt, 1.2, 6)), lt => subtitle(lt, .3, 'A', q('A1', '五分钟就到'))),
  cut(4, 2, .4, 1.7, lt => camT(960, 540, 1), lt => locTag(lt, .05, '面馆', '') + clockTag(lt, .05, '11:05', '11:45', lt / 2, { ff: true }) + subtitle(lt, .6, 'A', q('A1', '排了四十分钟')), { id: 'queue-timelapse' }),
  cut(3, 2, 3.3, .5, lt => vcam(335, 600, 2.3 * punch(lt, .05, .1), hand(lt, .7, 7)), lt => subtitle(lt, .1, 'B', q('B1', '你的五分钟从来不是五分钟。'))),
  cut(3, 2, 4.8, .5, lt => vcam(470, 600, 2.2, hand(lt, .9, 8)), lt => subtitle(lt, .1, 'A', q('A1r', '这次是真的快到了！'))),
  cut(4, 3, .6, 1, lt => vcam(1000, 580, lerp(1.2, 1.35, lt / 2), hand(lt, 1.3, 9)), lt => locTag(lt, .1, '面馆', '11:52')),
  // the rainy night
  cut(6, 4, .45, 1, lt => vcam(880, 560, 1.25, hand(lt, 1.8, 10)), lt => clockTag(lt, .05, '21:37', '21:38', lt / 3) + bigNum(lt, .3, 1180, 420, '1', CH.B.ink) + bigNum(lt, 1.6, 1180, 420, '2', CH.B.ink) + bigNum(lt, 2.9, 1180, 420, '3', CH.B.ink), { id: 'rain-flips' }),
  cut(2, 4, 3.4, 1, lt => vcam(lerp(900, 1350, E.in(lt)), lerp(500, 300, E.in(lt)), 1.3, hand(lt, 2, 11)), lt => sticker(lt, .25, 1360, 820, q('B2', '伞翻了三次'), 'B', { rot: 3 })),
  cut(4, 4, 4.4, 1, lt => vcam(965, 600, 1.3, hand(lt, 1.6, 12)), lt => subtitle(lt, .1, 'B', q('B2', '最后我们决定不打了'))),
  // day 2
  dayCard(3, 2, '12.02 周六', '坐船出海', '#9fc4cf'),
  cut(4, 5, 0, .1, lt => vcam(lerp(1300, 760, E.inOut(lt / 2)), 600, 1.2, hand(lt, 1.5, 13)), lt => locTag(lt, .15, '渡船', '14:10')),
  cut(3, 5, .25, .9, lt => vcam(lerp(1300, 1000, E.inOut(lt / 1.5)), 690, 1.5, hand(lt, 1.4, 14)), lt => ''),
  cut(3, 5, 2.0, 0, lt => vcam(835, 705, 2.7 * punch(lt, 0, .1), null), lt => flash(lt) + sticker(lt, .2, 1380, 330, q('B3', '还一脸无辜'), 'B', { rot: -5, arrow: 'M-160,60 Q-230,90 -260,150 M-260,150 l-2,-34 M-260,150 l28,-18' }), { id: 'cat-freeze', freeze: true }),
  cut(4, 5, 3.6, 1, lt => vcam(lerp(450, 520, seg(lt, 1.3, 1.5)), 690, 1.5 * punch(lt, 1.4, .18), hand(lt, 1.4, 15)), lt => subtitle(lt, .1, 'A', q('A3', '它比你还像小橘。'))),
  cut(4, 6, 6.7, .2, lt => vcam(lerp(900, 980, lt / 2), 560, lerp(1.08, 1.14, lt / 2), hand(lt, .8, 16)), lt => locTag(lt, .1, '观景台', '18:42') + subtitle(lt, .25, 'A', q('A4', '她说这是她见过最好看的晚霞'))),
  cut(3, 6, 2.2, .7, lt => vcam(1430, 650, 2.1, hand(lt, 1.2, 17)), lt => subtitle(lt, .1, 'A', q('A4', '我说是因为旁边有我。'))),
  cut(2, 6, 3.55, .3, lt => vcam(1430, 650, 2.1, hand(lt, 1.2, 18)), lt => subtitle(lt, .3, 'B', q('B4', '……删掉。')), { fg: lt => handFg(lt, .02) }),
  cut(2, 7, .1, 1, lt => '', lt => '', { keepWords: true, id: 'photo' }),
  // day 3
  dayCard(3, 3, '12.03 周日', '最后一天', '#f0d98a'),
  sneakShot(4),
  cut(3, 8, .4, 1, lt => vcam(1000, 600, 1.12, hand(lt, 1, 19)), lt => clockTag(lt, .05, '08:10', '08:20', lt / 1.5, { ff: true }) + subtitle(lt, .15, 'B', q('B5', '这次只排了十分钟'))),
  cut(4, 8, 2.2, 1, lt => vcam(1060, 600, 1.9 * punch(lt, .1, .08), hand(lt, 1.1, 20)), lt => subtitle(lt, .1, 'A', q('A5', '我早说了五分钟！')) + sticker(lt, .9, 1500, 300, '五分钟 · 第 4 次', '#c24a35', { rot: 4, size: 54 })),
  cut(2, 8, 4.3, 1, lt => vcam(lerp(760, 1180, lt), 880, 1.6, hand(lt, 1.6, 21)), lt => ''),
  endCard(),
  cut(3, 10, .2, 1, lt => '', lt => '', { keepWords: true, id: 'stinger', dark: true }),
];
SHOTS.splice(0, SHOTS.length, ...VLOG);
window.VLOG_MODE = true;
