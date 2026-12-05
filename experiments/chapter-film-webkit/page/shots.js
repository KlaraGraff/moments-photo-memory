/* 《雨城三日》: the fictional chapter from the plan (section 4.5). Every word on screen is a verbatim
   fragment of the fictional memories and comments below, or app data (counts, names), never invented. */
'use strict';
const QUOTES = {
  A1: '排了四十分钟，说好的\'五分钟就到\'。',
  B1: '你的五分钟从来不是五分钟。',
  B2: '雨大到伞翻了三次，最后我们决定不打了。',
  B3: '这只橘猫抢了我们一个包子，还一脸无辜。',
  A3: '它比你还像小橘。',
  A4: '她说这是她见过最好看的晚霞，我说是因为旁边有我。',
  B4: '……删掉。',
  B5: '最后一天早上偷偷又去吃了那家面，这次只排了十分钟。',
  A5: '我早说了五分钟！',
};
/* q('A1', '五分钟就到') returns the fragment only if it is really in the quote (the verbatim check) */
const q = (k, frag) => { if (!QUOTES[k].includes(frag)) throw new Error(`not verbatim: ${frag}`); return frag; };

const lg = (id, stops, x2 = 0, y2 = 1) => `<linearGradient id="${id}" x1="0" y1="0" x2="${x2}" y2="${y2}">${stops.map(([o, c]) => `<stop offset="${o}" stop-color="${(ST.grad || ST.pal)(c)}"/>`).join('')}</linearGradient>`;
const sky = (id, stops) => `<defs>${lg(id, stops)}</defs><rect x="-500" y="-300" width="${W + 1000}" height="${H + 600}" fill="url(#${id})"/>`;
const camT = (cx, cy, k, dx = 0, dy = 0) => `translate(${f(W / 2 + dx)},${f(H / 2 + dy)}) scale(${f(k * 1000) / 1000}) translate(${f(-cx)},${f(-cy)})`;

function house(x, y, w, h, wall, roof, o = {}) {
  let g = R(x, y - h, w, h, 4, wall);
  g += P(`M${f(x - 12)},${f(y - h + 2)} L${f(x + w / 2)},${f(y - h - (o.roofH || 46))} L${f(x + w + 12)},${f(y - h + 2)} Z`, roof);
  const win = o.win || shade(wall, -.25);
  for (let i = 0; i < (o.n || 2); i++) g += R(x + 14 + i * (w - 28) / Math.max(1, (o.n || 2) - .0001) * ((o.n || 2) > 1 ? ((o.n || 2) - 1) / (o.n || 2) : 0), y - h + 22, 22, 26, 3, win, { sw: 2.5 });
  return g;
}
function cloud(x, y, s, c = '#ffffff', op = .9) {
  return G(P(blob([[-90, 10], [-70, -24], [-30, -40], [10, -52], [52, -36], [88, -14], [96, 12], [40, 22], [-40, 22]]), c, { op, bare: ST.id !== 'brush' }), `translate(${f(x)},${f(y)}) scale(${s})`);
}
function lantern(x, y, t, ph = 0, s = 1) {
  const a = Math.sin(t * 2.2 + ph) * 6;
  const g = L('M0,-40 L0,0', '#3a2a22', 3) + P('M-26,6 Q-34,40 -26,74 Q0,84 26,74 Q34,40 26,6 Q0,-4 -26,6 Z', '#d6402f') +
    L('M-30,40 Q0,46 30,40 M-28,22 Q0,28 28,22 M-28,58 Q0,64 28,58', '#a8301f', 2.5) + R(-14, -2, 28, 8, 2, '#2f2622', { sw: 2 }) + R(-12, 76, 24, 7, 2, '#2f2622', { sw: 2 }) + L('M0,83 L0,100', '#e0b04a', 3);
  return G(g, `translate(${f(x)},${f(y)}) rotate(${f(a)}) scale(${s})`);
}
function queuer(x, y, col, hcol, ht, t, ph) {
  const b = Math.sin(t * 1.6 + ph) * 2; col = mixc(col, '#cbbfae', .45); hcol = mixc(hcol, '#9a8f84', .35);
  const hat = ph % 3 === 1 ? P(`M-50,${-ht - 92 + b} Q0,${-ht - 140 + b} 50,${-ht - 92 + b} Z`, mixc('#a9746a', '#cbbfae', .3)) + R(-62, -ht - 96 + b, 124, 10, 5, mixc('#a9746a', '#cbbfae', .3)) : '';
  const phone = ph % 3 === 2 ? R(-34, -ht + 10, 22, 34, 4, '#4b4f5a', { sw: 2 }) : '';
  return G(EL(0, 2, 40, 7, '#000', { bare: true, op: .1 }) + P(capsule(-12, -70, -12, -2, 20), '#4a4a52') + P(capsule(12, -70, 12, -2, 20), '#4a4a52') +
    P(`M-34,-64 Q-38,${-ht} -24,${-ht - 22} Q0,${-ht - 30} 24,${-ht - 22} Q38,${-ht} 34,-64 Z`, col) + C(0, -ht - 62 + b, 44, '#ecd0b6') + P(`M-46,${-ht - 66 + b} Q-44,${-ht - 112 + b} 0,${-ht - 110 + b} Q44,${-ht - 112 + b} 46,${-ht - 66 + b} Q20,${-ht - 84 + b} -46,${-ht - 66 + b} Z`, hcol) + hat + phone, `translate(${f(x)},${f(y)}) scale(.9)`);
}

/* the noodle shop street, used on day 1 (long queue, sun racing across) and day 3 (short queue, morning) */
function shopStreet(lt, o) {
  let g = '';
  g += layer(house(-20, 860, 260, 300, '#d9c7a8', '#8a6a55', { n: 3 }) + house(260, 860, 220, 360, '#cbb79a', '#6f5546', { n: 2 }) + house(500, 860, 300, 280, '#e0cfb2', '#8a6a55', { n: 3 }) + house(820, 860, 240, 340, '#d2bfa2', '#7a5e4c', { n: 2 }) + house(1080, 860, 200, 300, '#dccab0', '#86695a', { n: 2 }));
  // the shop
  let s = R(1290, 420, 660, 440, 4, '#8e5b3a') + P('M1260,430 L1980,430 L1940,360 L1300,360 Z', '#43363a') + R(1290, 430, 660, 26, 2, '#6b4429', { sw: 2.5 });
  s += R(1440, 600, 240, 260, 4, '#2f2622') + P('M1430,560 L1690,560 L1690,700 Q1625,690 1560,700 Q1495,690 1430,700 Z', '#2f4a6b');
  s += `<text x="1560" y="660" font-size="74" text-anchor="middle" fill="${ST.pal('#f3ead8')}" ${FONT}>面</text>`;
  s += R(1730, 560, 170, 140, 4, '#f2d9a6', { sw: 3 }) + L('M1815,560 L1815,700 M1730,630 L1900,630', '#6b4429', 4);
  for (let i = 0; i < 3; i++) { const yy = 540 - ((lt * 60 + i * 40) % 120); s += L(`M${1780 + i * 30},${f(yy)} q-14,-18 0,-34 q14,-18 0,-34`, '#ffffff', 5, { op: f(clamp(1 - (540 - yy) / 120) * .7 * 100) / 100, keep: true }); }
  g += layer(s, 2);
  g += layer(lantern(1350, 470, lt, 0) + lantern(1700, 470, lt, 1.3) + lantern(1915, 470, lt, 2.1));
  // pavement
  g += R(-520, 850, W + 1040, 660, 0, '#d9ccb4', { bare: true }) + L('M-520,850 L2440,850', '#b9a98e', 4);
  for (let i = 0; i < 12; i++) g += L(`M${i * 170 - 30},${f(930 + (i % 2) * 70)} l120,0`, '#c7b99f', 3);
  return g;
}

const SHOTS = [
  /* 1 · title: the route the app already drew, walked by two tiny people; rain bleeds into the title */
  { id: 'map', dur: 6.4, draw(lt) {
    const route = this.route || (this.route = spline([[150, 980], [330, 870], [520, 740], [720, 670], [930, 700], [1130, 650], [1290, 590], [1470, 560], [1640, 470], [1700, 330], [1570, 245], [1330, 290], [1060, 370], [820, 520], [610, 690]], 20));
    let g = '';
    g += P(blob([[1240, -40], [1960, -40], [1960, 1120], [1520, 1120], [1400, 880], [1330, 700], [1350, 470], [1250, 230]]), '#9cc4c8', { bare: true });
    for (let i = 0; i < 7; i++) { const y = 120 + i * 140, x = 1500 + (i % 2) * 140 + Math.sin(lt * 1.5 + i) * 14; g += L(`M${f(x)},${y} q20,-12 40,0 q20,12 40,0`, '#6f9fa8', 4); }
    g += L('M120,-20 C260,180 140,360 360,470 S760,520 980,470 S1240,420 1340,520', '#9cc4c8', 44, { keep: true }) ;
    const rr = rng(11); let blocks = '';
    for (let i = 0; i < 26; i++) { const x = 140 + rr() * 1060, y = 560 + rr() * 440; if (Math.hypot(x - 520, y - 740) < 90) continue; blocks += house(x, y, 46 + rr() * 40, 34 + rr() * 34, ['#e3d3b4', '#d8c3a0', '#e8dcc4'][i % 3], ['#b46a52', '#8a6a55', '#6f8a8a'][i % 3], { n: 1, roofH: 22 }); }
    for (let i = 0; i < 14; i++) { const x = 160 + rr() * 1000, y = 120 + rr() * 300; blocks += C(x, y, 18 + rr() * 14, ['#9bb68a', '#88a878', '#a9c194'][i % 3]); }
    g += layer(blocks);
    g += L('M60,640 L1240,560 M300,1080 L520,560 L620,120 M800,1080 L900,140', '#d8c9ab', 10, { keep: true });
    // pier and the boat
    g += layer(R(1290, 588, 150, 22, 4, '#b98a5e') + G(P('M-60,0 L60,0 L44,26 L-44,26 Z', '#e9e2d2') + R(-20, -30, 40, 30, 4, '#d6402f'), `translate(1560,${f(520 + Math.sin(lt * 2) * 5)})`));
    const u = E.inOut(seg(lt, .4, 4.6));
    g += L(route.d(u), '#c24a35', 7, { dash: '2 16', keep: true });
    const stops = [[520, 740, .14, '第一天', '面馆'], [1290, 590, .38, '第二天', '码头'], [1700, 330, .62, '第二天', '看晚霞'], [610, 690, 1, '第三天', '又去面馆']];
    let words = '';
    stops.forEach(([x, y, at, d, n], i) => { if (u >= at - .001) { const k = E.back(seg(u, at - .001, at + .06)); g += G(C(0, 0, 20, '#f6efe1', { sw: 3 }) + C(0, 0, 9, i === 3 ? '#c24a35' : '#2f5a96'), `translate(${x},${y}) scale(${f(k * 100) / 100})`); const tw = Math.max(textW(d, 28), textW(n, 36)) + 36; words += G(R(-tw / 2, -34, tw, 92, 10, '#fbf6ea', { bare: true }) + `<rect x="${f(-tw / 2)}" y="-34" width="${f(tw)}" height="92" rx="10" fill="none" stroke="#b9a98e" stroke-width="2"/>` + txt(0, -4, d, 28, '#7a6a58') + txt(0, 40, n, 36, '#2f2a26'), `translate(${x + [0, -40, 0, 120][i]},${y + [70, 64, -90, -100][i]})`, `opacity="${f(clamp(seg(u, at, at + .05)) * 100) / 100}"`); } });
    const pa = route.at(u), pb = route.at(Math.max(0, u - .025)), ph = lt * 11;
    g += person('B', { x: pb[0], y: pb[1], s: .34, walk: u < 1 ? ph + 1.2 : null, face: 1, t: lt });
    g += person('A', { x: pa[0], y: pa[1], s: .34, walk: u < 1 ? ph : null, face: 1, t: lt });
    // rain begins, drops ring the paper
    const rain = seg(lt, 3.4, 4.4); let drops = '';
    if (rain > 0) { const r2 = rng(5); for (let i = 0; i < 60; i++) { const x = r2() * W, y0 = r2() * H, sp = 900 + r2() * 300, yy = (y0 + lt * sp) % (H + 100) - 50; drops += L(`M${f(x)},${f(yy)} l-6,26`, '#5b84a8', 3, { op: f(rain * .7 * 100) / 100, keep: true }); } const r3 = rng(9); for (let i = 0; i < 10; i++) { const x = r3() * W, y = r3() * H, ts = 3.5 + r3() * 2.6, a = seg(lt, ts, ts + .9); if (a > 0 && a < 1) drops += EL(x, y, 10 + a * 60, 4 + a * 22, '#5b84a8', { bare: true, op: f((1 - a) * .5 * 100) / 100 }).replace('fill=', 'fill="none" stroke-width="3" stroke='); } }
    const tu = seg(lt, 4.3, 5.6);
    if (tu > 0) { const k = lerp(1.18, 1, E.out(tu)); words += G(`<g filter="url(#soft6)" opacity="${f((1 - tu) * .6 * 100) / 100}">${txt(0, 0, '雨城三日', 150, '#2a2622', { ls: 18 })}</g>` + txt(0, 0, '雨城三日', 150, '#2a2622', { op: f(E.out(tu) * 100) / 100, ls: 18 }), `translate(760,250) scale(${f(k * 1000) / 1000})`); }
    return { scene: g + drops, words, cam: camT(960, 540, lerp(1.08, 1, E.out(seg(lt, 0, 6.4)))) };
  } },

  /* 2 · "五分钟就到": A checks his watch, sure of himself; B drags the suitcase */
  { id: 'pier', dur: 4.8, draw(lt) {
    let g = sky('sk2', [[0, '#c9dbe2'], [1, '#eef1ea']]);
    g += cloud(420, 170, 1.4, '#ffffff', .8) + cloud(1450, 120, 1.1, '#ffffff', .7);
    g += P('M-20,560 Q200,470 420,530 T900,500 T1400,520 T1960,490 L1960,600 L-20,600 Z', '#b3c6c2', { bare: ST.id === 'paper' });
    g += R(-520, 560, W + 1040, 600, 0, '#7fa9b3', { bare: true });
    for (let i = 0; i < 9; i++) { const x = ((i * 260 + lt * 40) % 2200) - 140; g += L(`M${f(x)},${600 + (i % 3) * 40} q30,-12 60,0 q30,12 60,0`, '#5f8d98', 4); }
    g += layer(G(P('M-80,0 L80,0 L60,34 L-60,34 Z', '#efe7d6') + R(-26, -40, 52, 40, 5, '#d6402f') + L('M0,-40 L0,-110', '#5a4433', 4) + P('M2,-108 L60,-50 L2,-50 Z', '#f6f1e6'), `translate(1320,${f(560 + Math.sin(lt * 2.1) * 6)}) scale(1.1)`) + G(P('M-50,0 L50,0 L38,22 L-38,22 Z', '#e8dfcc') + R(-16, -24, 32, 24, 4, '#2f5a96'), `translate(1700,${f(590 + Math.sin(lt * 1.7 + 1) * 5)})`));
    // railing
    let rail = '';
    for (let i = -1; i < 11; i++) rail += R(i * 220 - 30, 610, 22, 120, 4, '#8a6243');
    rail += L(Array.from({ length: 12 }, (_, j) => { const i = j - 1; return `${j ? 'Q' + f(i * 220 - 129) + ',' + f(668 + Math.sin(lt + i) * 3) + ' ' : 'M'}${i * 220 - 19},630`; }).join(' '), '#c9b48f', 6);
    g += layer(rail);
    let deck = R(-520, 720, W + 1040, 780, 0, '#b98a5e', { bare: true });
    for (let i = 0; i < 6; i++) deck += L(`M-520,${740 + i * 62} L2440,${740 + i * 62 + i * 4}`, '#9c7049', 4);
    g += deck;
    // gull
    const gx = lerp(-100, 2000, seg(lt, .2, 4.8)), gy = 220 + Math.sin(lt * 2) * 20, fl = Math.sin(lt * 14) * 14;
    g += L(`M${f(gx - 34)},${f(gy - fl)} Q${f(gx - 16)},${f(gy - 18)} ${f(gx)},${f(gy)} Q${f(gx + 16)},${f(gy - 18)} ${f(gx + 34)},${f(gy - fl)}`, '#4a4a4a', 5);
    // B with the suitcase
    const bx = lerp(-320, 600, E.out(seg(lt, 0, 2.4))), bw = lt < 2.3 ? lt * 8.5 + 1 : null;
    const suitcase = G(L('M0,0 L-20,70', '#3a3a3a', 5) + G(R(-50, 0, 100, 132, 14, '#d58b5a') + L('M-30,20 L-30,112 M30,20 L30,112', '#b36e43', 5) + C(-34, 140, 10, '#3a3a3a') + C(34, 140, 10, '#3a3a3a'), 'translate(-26,66) rotate(28)'), '');
    g += layer(person('B', { x: bx, y: 960, s: 1.3, face: 1, walk: bw, aL: 40, holdL: suitcase, eyes: lt > 2.4 ? 'dot' : 'dot', look: 1, mouth: 'flat', t: lt, blush: .3 }));
    // A, confident
    const ax = lerp(-160, 1060, E.out(seg(lt, 0, 1.6))), aw = lt < 1.55 ? lt * 10 : null;
    const raise = E.inOut(seg(lt, 1.5, 1.85));
    const watch = raise > .5 ? R(-14, -8, 28, 16, 4, '#e0b04a', { sw: 2.5 }) : '';
    g += layer(person('A', { x: ax, y: 960, s: 1.3, face: 1, walk: aw, aR: lerp(12, 80, raise), eR: lerp(0, 75, raise), hold: watch, eyes: raise > .6 ? 'happy' : 'dot', mouth: raise > .6 ? 'smug' : 'smile', tilt: lerp(0, -6, raise), t: lt }));
    let words = bubble(ax + 30, 560, q('A1', '五分钟就到'), 'A', lt, 1.75, { size: 60, dx: 40, dy: -150 });
    return { scene: g, words, cam: camT(lerp(900, 980, E.inOut(seg(lt, 0, 4.8))), 560, 1) };
  } },

  /* 3 · the queue; the sun races across; "排了四十分钟" and her reply */
  { id: 'queue', dur: 6.6, draw(lt) {
    const su = E.inOut(seg(lt, .5, 3.6));
    const skyTop = su < .5 ? mixc('#cfe3ee', '#9fcbe6', su * 2) : mixc('#9fcbe6', '#f2c89a', (su - .5) * 2);
    let g = sky('sk3', [[0, skyTop], [1, '#f4eadb']]);
    const sx = lerp(120, 1800, su), sy = 330 - Math.sin(Math.PI * su) * 230;
    for (let k = 1; k <= 4; k++) { const v = clamp(su - k * .035); g += C(lerp(120, 1800, v), 330 - Math.sin(Math.PI * v) * 230, 46, '#f6c453', { bare: true, op: f(.16 * (5 - k) / 4 * (su > 0 && su < 1 ? 1 : 0) * 100) / 100 }); }
    g += `<circle cx="${f(sx)}" cy="${f(sy)}" r="140" fill="url(#sunglow)" opacity=".7"/>` + C(sx, sy, 50, '#f6c453');
    g += cloud(700, 200, 1.1, '#ffffff', .75);
    g += shopStreet(lt);
    // shadows swing with the sun
    const shx = lerp(70, -70, su);
    let people = '';
    const cols = [['#6f8f7a', '#2f2a27', 150], ['#b06a5a', '#4a3027', 138], ['#5a6f9a', '#2f2a27', 158], ['#c9a35a', '#3a2b25', 142], ['#7a6a8c', '#2f2a27', 150], ['#8aa0a6', '#4a3027', 146]];
    cols.forEach(([c, h, ht], i) => { const x = 1240 - i * 128; people += EL(x + shx, 860, 46, 8, '#000', { bare: true, op: .12 }) + queuer(x, 860, c, h, ht, lt, i); });
    const sw = seg(lt, 1.4, 4.2), turn = lt > 4.6;
    people += EL(480 + shx, 860, 50, 8, '#000', { bare: true, op: .12 }) + EL(320 + shx, 860, 50, 8, '#000', { bare: true, op: .12 });
    people += person('A', { x: 480, y: 860, s: 1, face: turn ? -1 : 1, look: turn ? 0 : .6, mouth: turn ? 'wave' : (sw > .3 ? 'flat' : 'smile'), sweat: sw, noShadow: true, t: lt, aL: 10, aR: turn ? 165 : 10, eR: turn ? 55 : 0, tilt: turn ? 5 : 0 });
    people += person('B', { x: 320, y: 860, s: .98, face: 1, eyes: lt > 1.6 ? 'glare' : 'dot', look: 1, mouth: lt > 1.6 ? 'frown' : 'flat', aL: 22, eL: -112, aR: 22, eR: -112, noShadow: true, t: lt });
    g += layer(people, 2);
    let words = note(560, 230, q('A1', '排了四十分钟'), 'A', lt, .9, { rot: -4, size: 58 });
    words += bubble(330, 560, q('B1', '你的五分钟从来不是五分钟。'), 'B', lt, 3.2, { size: 46, dx: -120, dy: -150 });
    const k = lerp(1, 1.22, E.inOut(seg(lt, 1.2, 5.2)));
    return { scene: g, words, cam: camT(lerp(960, 640, E.inOut(seg(lt, 1.2, 5.2))), lerp(540, 610, E.inOut(seg(lt, 1.2, 5.2))), k) };
  } },

  /* 4 · the bowl, and a count the app knows: 41 photos of food in three days */
  { id: 'noodle', dur: 4.2, draw(lt) {
    let g = sky('sk4', [[0, '#8a5a3a'], [1, '#6e4529']]);
    for (let i = 0; i < 14; i++) g += L(`M-20,${80 + i * 75} Q960,${f(60 + i * 75 + Math.sin(i) * 20)} 1960,${90 + i * 75}`, '#5f3b22', 4, { op: .5 });
    g += EL(960, 930, 520, 70, '#000', { bare: true, op: .22 });
    let bowl = P('M520,600 Q540,940 960,950 Q1380,940 1400,600 Z', '#f4efe4') + P('M560,700 Q960,760 1360,700 L1350,740 Q960,800 570,740 Z', '#2f4a6b', { bare: true });
    bowl += EL(960, 600, 440, 112, '#f4efe4') + EL(960, 606, 400, 92, '#e0a95e', { sw: 2.5 });
    let noodles = '';
    for (let i = 0; i < 16; i++) { const y = 560 + i * 6.5, x0 = 640 + (i % 3) * 20; noodles += L(`M${x0},${f(y + 20)} C${f(x0 + 160)},${f(y - 30 + Math.sin(i) * 10)} ${f(x0 + 360)},${f(y + 50)} ${f(1300 - (i % 4) * 30)},${f(y + 16)}`, '#f3dea0', 7, { keep: true }); }
    bowl += `<g clip-path="url(#bclip)">${noodles}</g><clipPath id="bclip"><ellipse cx="960" cy="606" rx="396" ry="88"/></clipPath>`;
    bowl += P('M640,560 L760,480 L800,600 L690,640 Z', '#2c3b2a') + EL(1080, 590, 76, 44, '#fbf7ee') + EL(1090, 592, 34, 24, '#f2a640', { sw: 2.5 }) + EL(820, 620, 66, 40, '#c9826e') + L('M800,612 q20,-14 40,0 q-10,14 -24,6', '#a5604e', 3) + EL(930, 570, 60, 36, '#cf8a74') + L('M914,562 q16,-12 32,0', '#a5604e', 3);
    const r = rng(4); for (let i = 0; i < 18; i++) bowl += C(760 + r() * 420, 560 + r() * 90, 8, '#6fae5a', { sw: 2 });
    g += layer(bowl, 2);
    // chopsticks lift noodles
    const lift = Math.max(0, Math.sin(lt * 2.4 - .6)) * 120;
    let chop = '';
    for (let i = 0; i < 4; i++) chop += L(`M${1000 + i * 9},${f(560 - lift * .2)} C${1000 + i * 9},${f(520 - lift)} ${1030 + i * 6},${f(470 - lift)} ${1040 + i * 4},${f(430 - lift)}`, '#f3dea0', 7, { keep: true });
    chop += L(`M1036,${f(436 - lift)} L1420,${f(120 - lift * .6)}`, '#7a4a2a', 13) + L(`M1052,${f(446 - lift)} L1450,${f(150 - lift * .6)}`, '#7a4a2a', 13);
    g += layer(chop);
    for (let i = 0; i < 6; i++) { const ph = (lt * .55 + i / 6) % 1, x = 760 + i * 80, y = 520 - ph * 380; g += L(`M${x},${f(y)} q-30,-40 0,-80 q30,-40 0,-80`, '#ffffff', 9, { op: f(Math.sin(Math.PI * ph) * .6 * 100) / 100, keep: true }); }
    const n = Math.round(lerp(1, 41, E.out(seg(lt, .5, 2.4))));
    let words = '';
    if (lt > .4) { const k = E.back(seg(lt, .4, .7)); words += G(R(-330, -70, 660, 130, 26, '#fffdf8', { bare: true }) + `<rect x="-330" y="-70" width="660" height="130" rx="26" fill="none" stroke="#5a4c3e" stroke-width="4"/>` + txt(-46, 22, '这三天拍了', 54, '#3a332c', { anchor: 'end' }) + txt(46, 26, String(n), 84, '#c24a35', { weight: 700 }) + txt(98, 22, '张吃的', 54, '#3a332c', { anchor: 'start' }), `translate(960,170) scale(${f(k * 1000) / 1000})`); }
    return { scene: g, words, cam: camT(960, 600, lerp(1.06, 1.14, seg(lt, 0, 4.2))) };
  } },

  /* 5 · the umbrella turns inside out three times; the third time it flies off; they dance in the rain */
  { id: 'rain', dur: 6.8, draw(lt) {
    let g = sky('sk5', [[0, '#1b2741'], [1, '#34486b']]);
    const rr = rng(21); let city = '';
    for (let i = 0; i < 12; i++) { const x = i * 170 - 40, h = 260 + rr() * 260; city += R(x, 800 - h, 150, h + 20, 2, ['#24324f', '#2b3a5a', '#22304b'][i % 3], { bare: ST.id === 'paper' }); for (let j = 0; j < 6; j++) { if (rr() < .5) continue; const wy = 800 - h + 30 + j * 40; if (wy > 780) continue; city += R(x + 20 + (j % 3) * 42, wy, 22, 22, 2, '#f2c66d', { bare: true, op: f((.55 + .45 * Math.sin(lt * 3 + i + j)) * 100) / 100 }); } }
    g += layer(city);
    g += R(-520, 800, W + 1040, 700, 0, '#28324c', { bare: true });
    for (const lx of [300, 1640]) { g += `<ellipse cx="${lx}" cy="930" rx="40" ry="140" fill="#f2c66d" opacity=".25" filter="url(#soft)"/>` + R(lx - 7, 440, 14, 380, 4, '#1c2436') + R(lx - 26, 420, 52, 34, 8, '#2c3550') + `<circle cx="${lx}" cy="450" r="160" fill="url(#lamp)"/>`; }
    // rain
    const r2 = rng(8); let rain = '';
    for (let i = 0; i < 150; i++) { const x0 = r2() * 2300, y0 = r2() * H, sp = 1500 + r2() * 600, yy = (y0 + lt * sp) % (H + 120) - 60, xx = x0 - (yy + 60) * .28; rain += `M${f(xx)},${f(yy)} l-10,36 `; }
    const rainEl = `<path d="${rain}" stroke="${ST.id === 'brush' ? '#6d86a6' : '#a9c4e6'}" stroke-width="2.6" stroke-linecap="round" opacity=".7"/>`;
    const r3 = rng(13); let spl = '';
    for (let i = 0; i < 16; i++) { const x = r3() * W, y = 820 + r3() * 240, ph = (lt * 1.6 + r3()) % 1; spl += `<ellipse cx="${f(x)}" cy="${f(y)}" rx="${f(8 + ph * 40)}" ry="${f(3 + ph * 10)}" fill="none" stroke="#a9c4e6" stroke-width="2.5" opacity="${f((1 - ph) * .6 * 100) / 100}"/>`; }
    // umbrella
    const flips = [.7, 2.0, 3.3];
    let inv = 0; flips.forEach((ft, i) => { const a = seg(lt, ft, ft + .14); const back = i < 2 ? seg(lt, ft + .5, ft + .66) : 0; inv = Math.max(inv, a - back); });
    const flyU = seg(lt, 3.45, 4.6);
    const canopy = (k, flap) => P(`M-130,0 Q-120,${f(-90 * k)} 0,${f(-104 * k)} Q120,${f(-90 * k)} 130,0 Q98,${f(-14 * k + flap)} 65,0 Q32,${f(-14 * k + flap)} 0,0 Q-32,${f(-14 * k + flap)} -65,0 Q-98,${f(-14 * k + flap)} -130,0 Z`, '#d6402f') + L(`M0,${f(-104 * k)} L0,0`, '#7a2a1f', 4);
    const k = lerp(1, -1, E.inOut(inv));
    const dance = seg(lt, 4.2, 4.6), spin = Math.max(0, lt - 4.4) * 3.2;
    let figs = '';
    if (dance <= 0) {
      const held = flyU > 0 ? '' : G(canopy(k, 0) + L('M0,0 L0,150 q0,18 -14,18', '#3a2a22', 6), `translate(0,-150) rotate(${f(inv * 8 + Math.sin(lt * 9) * inv * 6)})`);
      figs += person('B', { x: 1080, y: 940, s: 1.22, face: -1, eyes: inv > .5 ? 'wide' : 'dot', mouth: inv > .5 ? 'o' : 'smile', t: lt, look: 0, aL: 14, aR: 14 });
      figs += person('A', { x: 850, y: 940, s: 1.25, face: 1, aR: 155, eR: 0, hold: held, eyes: inv > .5 ? 'wide' : 'dot', mouth: inv > .5 ? 'o' : 'smile', t: lt });
    } else {
      const cx = 965, pa = [cx + Math.cos(spin) * 110, Math.sin(spin)], pb = [cx - Math.cos(spin) * 110, -Math.sin(spin)];
      const A = person('A', { x: pa[0], y: 940 + pa[1] * 18, s: 1.24 - pa[1] * .05, face: Math.cos(spin) > 0 ? -1 : 1, eyes: 'happy', mouth: 'open', aL: 95, aR: 95, t: lt, walk: spin * 2 });
      const B = person('B', { x: pb[0], y: 940 + pb[1] * 18, s: 1.2 - pb[1] * .05, face: Math.cos(spin) > 0 ? 1 : -1, eyes: 'happy', mouth: 'open', aL: 95, aR: 95, t: lt, walk: spin * 2 + 1 });
      figs += pa[1] < pb[1] ? A + B : B + A;
    }
    if (flyU > 0) { const pts = [[860, 470], [1100, 380], [1300, 380], [1520, 200], [1760, 60], [2050, -120]]; const path = this.fly || (this.fly = spline(pts, 16)); const p = path.at(E.in(flyU) * .3 + flyU * .7); figs += G(canopy(-1, Math.sin(lt * 22) * 40), `translate(${f(p[0])},${f(p[1])}) rotate(${f(-20 + Math.sin(lt * 22) * 10)}) scale(${f(lerp(1, .6, flyU) * 100) / 100})`); }
    g += layer(figs, 2) + spl + rainEl;
    // the three flips, counted on the note
    let words = '';
    if (lt > .5) { const n = flips.filter(x => lt > x + .1).length; words += note(1470, 190, q('B2', '伞翻了三次'), 'B', lt, .55, { rot: 3, size: 50, paper: '#fbeedd' }); let tally = ''; for (let i = 0; i < n; i++) tally += `<path d="M${1690 + i * 26},${168 + i * 1} l5,44" stroke="#c24a35" stroke-width="7" stroke-linecap="round"/>`; words += tally; }
    words += bubble(1060, 600, q('B2', '最后我们决定不打了'), 'B', lt, 4.7, { size: 50, dx: -260, dy: -160 });
    return { scene: g, words, cam: camT(965, 600, lerp(1, 1.08, E.inOut(seg(lt, 0, 6.8)))) };
  } },

  /* 6 · the orange cat steals a bun, looks innocent; she points, he laughs, she glares */
  { id: 'cat', dur: 6.8, draw(lt) {
    let g = sky('sk6', [[0, '#b9d5e0'], [1, '#eef1e8']]);
    g += cloud(1500, 160, 1.3, '#ffffff', .85) + cloud(400, 230, .9, '#ffffff', .7);
    g += P('M1100,560 Q1300,470 1500,540 Q1600,500 1700,560 Z', '#9db59a', { bare: ST.id === 'paper' });
    g += R(-520, 556, W + 1040, 660, 0, '#6f9fae', { bare: true });
    for (let i = 0; i < 12; i++) { const x = ((i * 190 + lt * 30) % 2100) - 80; g += L(`M${f(x)},${590 + (i % 4) * 46} l40,0`, '#e9f3f2', 4, { op: .7, keep: true }); }
    let rail = R(-520, 600, W + 1040, 18, 6, '#f3efe6');
    for (let i = -2; i < 13; i++) rail += R(i * 200 - 10, 600, 16, 190, 4, '#f3efe6');
    rail += L('M-520,700 L2440,700', '#d9d2c4', 8) + G(C(0, 0, 54, '#f3efe6') + P('M0,-54 A54,54 0 0 1 54,0 L30,0 A30,30 0 0 0 0,-30 Z', '#d6402f', { sw: 2.5 }) + P('M0,54 A54,54 0 0 1 -54,0 L-30,0 A30,30 0 0 0 0,30 Z', '#d6402f', { sw: 2.5 }) + C(0, 0, 30, '#6f9fae', { bare: true }), 'translate(1660,690)');
    g += layer(rail);
    g += R(-520, 790, W + 1040, 700, 0, '#c49a6a', { bare: true });
    for (let i = 0; i < 5; i++) g += L(`M-520,${820 + i * 60} L2440,${816 + i * 62}`, '#a67c4e', 4);
    // table with buns
    const taken = lt > 1.0;
    let table = R(1120, 700, 260, 22, 6, '#8a6243') + R(1140, 720, 18, 130, 4, '#6f4d33') + R(1342, 720, 18, 130, 4, '#6f4d33') + EL(1250, 694, 110, 18, '#f4efe4');
    table += bun(1200, 684) + bun(1290, 684) + (taken ? '' : bun(1246, 662));
    g += layer(table, 2);
    // the cat's run
    let cx, cface = -1, crun = lt * 18, ceyes = 'dot', cbun = lt > 1.0, behind = true;
    if (lt < 1.0) { cx = lerp(2100, 1300, E.out(seg(lt, .2, 1.0))); }
    else if (lt < 1.6) { cx = lerp(1300, 900, E.inOut(seg(lt, 1.0, 1.6))); }
    else if (lt < 3.2) { cx = 900; crun = null; ceyes = lt > 1.75 ? 'innocent' : 'dot'; }
    else { cx = lerp(900, -300, E.in(seg(lt, 3.2, 4.2))); behind = false; }
    const catEl = cat({ x: cx, y: behind ? 820 : 1010, s: behind ? 1.25 : 1.45, face: cface, run: crun, eyes: ceyes, bun: cbun, t: lt });
    const point = E.out(seg(lt, 1.8, 2.05)), laugh = lt > 3.7, glare = lt > 5.0;
    const shake = laugh ? Math.sin(lt * 30) * 3 : 0;
    let figs = '';
    figs += person('A', { x: 300, y: 960, s: 1.25, face: 1, eyes: laugh ? 'closed' : 'dot', mouth: laugh ? 'open' : 'smile', bob: shake, aL: laugh ? 30 : 12, eL: laugh ? -100 : 0, aR: laugh ? 30 : 12, eR: laugh ? -100 : 0, tilt: laugh ? -8 : 0, t: lt });
    figs += person('B', { x: 600, y: 960, s: 1.22, face: glare ? -1 : 1, eyes: glare ? 'glare' : (point > 0 ? 'wide' : 'dot'), look: glare ? 1 : 0, mouth: glare ? 'frown' : (point > 0 ? 'open' : 'smile'), aR: lerp(14, 92, point), eR: 0, t: lt });
    g += layer((behind ? catEl : '') + figs + (behind ? '' : catEl), 2);
    let words = bubble(650, 560, q('B3', '还一脸无辜'), 'B', lt, 2.0, { size: 56, dx: 30, dy: -150 });
    words += bubble(270, 560, q('A3', '它比你还像小橘。'), 'A', lt, 3.9, { size: 54, dx: -250, dy: -250 });
    return { scene: g, words, cam: camT(lerp(860, 800, E.inOut(seg(lt, 0, 6.8))), 640, 1.06) };
  } },

  /* 7 · split screen: what he wrote, and her answer */
  { id: 'sunset', dur: 7.2, draw(lt) {
    const panel = (x0, w, id) => {
      let g = `<defs>${lg(id, [[0, '#6c5a9e'], [.45, '#e9787a'], [.75, '#f6a85e'], [1, '#f9d48a']])}<clipPath id="c${id}"><rect x="${x0}" y="0" width="${w}" height="${H}"/></clipPath></defs>`;
      let inner = `<rect x="${x0}" y="0" width="${w}" height="760" fill="url(#${id})"/>` + `<circle cx="${x0 + w / 2}" cy="700" r="260" fill="url(#sunglow)"/>` + C(x0 + w / 2, 700, 70, '#ffd27a', { bare: true });
      inner += R(x0, 720, w, 400, 0, '#5a4f7a', { bare: true });
      for (let i = 0; i < 8; i++) inner += L(`M${f(x0 + w / 2 - 120 + (i % 3) * 30 + Math.sin(lt * 2 + i) * 16)},${740 + i * 22} l${80 - i * 6},0`, '#ffd27a', 5, { op: .7, keep: true });
      inner += P(`M${x0 - 10},900 Q${x0 + w * .3},870 ${x0 + w * .6},890 T${x0 + w + 10},885 L${x0 + w + 10},1200 L${x0 - 10},1200 Z`, '#3a3150') + L(`M${x0 - 10},880 L${x0 + w + 10},876`, '#6a5a7a', 6);
      return g + `<g clip-path="url(#c${id})">${inner}</g>`;
    };
    // the vlog cut only uses this as footage, so there the two panels are one shore from the start
    const merge = window.VLOG_MODE ? 1 : E.inOut(seg(lt, 5.6, 6.6));
    const gap = lerp(36, 0, merge);
    let g = `<rect width="${W}" height="${H}" fill="${ST.bg}"/>`;
    g += panel(0, 960 - gap / 2, 'p7a') + panel(960 + gap / 2, 960 - gap / 2, 'p7b');
    if (merge > .999) g += panel(0, W, 'p7c');
    const ps = lerp(940, 1800, E.inOut(seg(lt, 4.4, 5.3))), prot = lerp(0, 28, E.inOut(seg(lt, 4.4, 5.3)));
    let figs = person('B', { x: 470, y: 960, s: 1.15, face: 1, eyes: 'sparkle', mouth: lt > 3.6 && lt < 5.4 ? 'flat' : 'o', aL: 30, eL: -100, aR: 30, eR: -100, t: lt });
    const push = E.out(seg(lt, 4.1, 4.4)) - E.in(seg(lt, 5.0, 5.4));
    if (push > 0) { const hx = lerp(960, 1330, push); figs += `<g clip-path="url(#cp7b)">${P(capsule(900, 742, hx - 18, 738, 40), '#e2d0b2') + R(hx - 40, 718, 22, 42, 8, '#d4573f') + EL(hx, 738, 22, 19, '#f6d8c2')}${L(`M${f(hx - 140)},700 l-60,0 M${f(hx - 120)},780 l-70,0`, '#fffdf8', 5, { op: .8, keep: true })}</g>`; }
    const ax = 1450 + (ps - 940);
    let fa = person('A', { x: ax, y: 960, s: 1.15, face: -1, eyes: lt > 4.3 ? 'wide' : 'happy', mouth: lt > 4.3 ? 'o' : 'smug', aR: 34, eR: -112, tilt: lt > 4.3 ? 0 : -5, t: lt, rot: prot });
    const spark = (x, y, s) => P('M0,-20 L5,-5 L20,0 L5,5 L0,20 L-5,5 L-20,0 L-5,-5 Z', '#ffe9a8', { sw: 2 }).replace('<path', `<path transform="translate(${f(x)},${f(y)}) scale(${f(s * 100) / 100})"`);
    if (lt > 1.9 && lt < 4.3) fa += spark(ax - 120, 600, .8 + .3 * Math.sin(lt * 8)) + spark(ax + 110, 560, .6 + .3 * Math.sin(lt * 8 + 2)) + spark(ax + 60, 700, .5 + .2 * Math.sin(lt * 9 + 1));
    g += layer(figs + `<g clip-path="url(#cp7b)">${fa}</g>`, 2);
    let words = '';
    const cap = (x, s, start, strike) => { if (lt < start) return ''; const u = seg(lt, start, start + .3); let t = G(R(-textW(s, 54) / 2 - 36, -62, textW(s, 54) + 72, 96, 10, '#fffdf8', { bare: true }) + txt(0, 2, typed(s, lt, start + .1, 14), 54, CH.A.ink), `translate(${x},120)`, `opacity="${f(clamp(u * 3) * 100) / 100}"`); if (strike != null && lt > strike) { const w = textW(s, 54) + 20, v = E.out(seg(lt, strike, strike + .35)); t += L(`M${f(x - w / 2)},${f(104)} Q${f(x)},${f(96)} ${f(x - w / 2 + w * v)},${f(108)}`, CH.B.ink, 7, { keep: true }); } return t; };
    words += cap(480, q('A4', '这是她见过最好看的晚霞'), .4, null);
    words += G(cap(1440, q('A4', '是因为旁边有我'), 1.9, 4.6), '', `opacity="${f((1 - merge) * 100) / 100}"`);
    words += bubble(500, 640, q('B4', '……删掉。'), 'B', lt, 3.6, { size: 38, dx: -90, dy: -110, instant: true });
    return { scene: g, words, cam: '' };
  } },

  /* 8 · the real photo flashes by (the sample paints a stand-in photo; the app would use the real one) */
  { id: 'photo', dur: 2.6, draw(lt) {
    let g = `<rect width="${W}" height="${H}" fill="${ST.pal('#3e3557')}"/>`;
    for (let i = 0; i < 30; i++) { const r = rng(i + 3); g += C(r() * W, r() * 700, 2 + r() * 3, '#ffe9c4', { bare: true, op: f((.3 + .3 * Math.sin(lt * 3 + i)) * 100) / 100 }); }
    const u = E.out(seg(lt, .1, .7)), rot = lerp(-14, -4, u), y = lerp(-500, 520, u);
    const photo = `<defs><linearGradient id="ph8" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#5b4b8a"/><stop offset=".5" stop-color="#e57f74"/><stop offset=".8" stop-color="#f5ad62"/><stop offset="1" stop-color="#f7cf86"/></linearGradient><filter id="phn"><feTurbulence type="fractalNoise" baseFrequency=".9" numOctaves="2" seed="4"/><feColorMatrix values="0 0 0 0 .5  0 0 0 0 .45  0 0 0 0 .4  0 0 0 .35 0"/></filter><clipPath id="phc"><rect x="-300" y="-250" width="600" height="420"/></clipPath></defs>` +
      `<rect x="-340" y="-290" width="680" height="600" fill="#000" opacity=".25" transform="translate(14,18)" rx="6"/><rect x="-340" y="-290" width="680" height="600" fill="#fbf8f1" rx="6"/>` +
      `<g clip-path="url(#phc)"><rect x="-300" y="-250" width="600" height="300" fill="url(#ph8)"/><circle cx="20" cy="30" r="140" fill="url(#sunglow)"/><circle cx="20" cy="40" r="34" fill="#ffe0a0"/><rect x="-300" y="44" width="600" height="130" fill="#4f4670"/><path d="M-300,44 L300,44" stroke="#f7cf86" stroke-width="3" opacity=".6"/>${[0, 1, 2, 3, 4].map(i => `<rect x="${-40 + i * 12}" y="${60 + i * 18}" width="${90 - i * 14}" height="5" fill="#f7cf86" opacity=".5"/>`).join('')}<path d="M-300,170 Q-200,120 -120,150 Q-60,110 0,140 L0,170 Z" fill="#2b2540"/><rect x="-300" y="-250" width="600" height="420" filter="url(#phn)"/></g>` +
      txt(0, 236, '第二天 · 18:42', 40, '#5a4c3e');
    const words = G(photo, `translate(960,${f(y)}) rotate(${f(rot)}) scale(${f(lerp(1, 1.04, seg(lt, .7, 2.6)) * 1000) / 1000})`);
    return { scene: g, words, cam: '' };
  } },

  /* 9 · day three: a short queue; "我早说了五分钟！"; the cat strolls past with the bun */
  { id: 'day3', dur: 6.2, draw(lt) {
    let g = sky('sk9', [[0, '#f5e2b8'], [1, '#fbf3e2']]);
    g += `<circle cx="260" cy="260" r="200" fill="url(#sunglow)" opacity=".8"/>` + C(260, 260, 56, '#f8cf6a', { bare: true });
    g += cloud(900, 180, 1, '#ffffff', .7);
    g += shopStreet(lt);
    const cu = seg(lt, 3.0, 6.2);
    let back = '';
    const front = cu > 0 && cu < 1 ? cat({ x: lerp(-200, 2100, cu), y: 1035, s: .8, face: 1, run: lt * 12, bun: true, t: lt }) : '';
    let figs = queuer(1240, 860, '#6f8f7a', '#2f2a27', 150, lt, 0);
    const proud = E.out(seg(lt, 2.2, 2.5));
    figs += person('B', { x: 880, y: 870, s: 1, face: 1, eyes: 'happy', mouth: 'smile', tilt: Math.sin(lt * 5) * 4 * seg(lt, 3.4, 3.6), t: lt, look: 1 });
    figs += person('A', { x: 1060, y: 870, s: 1.02, face: -1, eyes: proud > .5 ? 'happy' : 'dot', mouth: proud > .5 ? 'grin' : 'smile', aL: lerp(12, 40, proud), eL: lerp(0, -105, proud), aR: lerp(12, 40, proud), eR: lerp(0, -105, proud), tilt: lerp(0, -7, proud), t: lt });
    g += layer(back + figs + front, 2);
    let words = note(560, 250, q('B5', '只排了十分钟'), 'B', lt, .7, { rot: 3, size: 58, paper: '#fbeedd' });
    words += bubble(1060, 570, q('A5', '我早说了五分钟！'), 'A', lt, 2.3, { size: 54, dx: -130, dy: -160 });
    return { scene: g, words, cam: camT(lerp(980, 1000, seg(lt, 0, 6.2)), 600, 1.12) };
  } },

  /* 10 · credits; the five-minute count, kept across chapters */
  { id: 'credits', dur: 6.2, draw(lt) {
    let g = `<rect width="${W}" height="${H}" fill="${ST.bg}"/>`;
    const route = SHOTS[0].route; if (route) g += G(L(route.d(1), '#c24a35', 6, { dash: '2 16', keep: true, op: .25 }), 'translate(480,100) scale(.5)');
    const wave = a => Math.sin(lt * 6 + a) * 30;
    g += layer(person('A', { x: 860, y: 1010, s: .62, face: 1, aR: 150 + wave(0), eyes: 'happy', mouth: 'open', t: lt }) + person('B', { x: 1060, y: 1010, s: .6, face: -1, aR: 150 + wave(1), eyes: 'happy', mouth: 'smile', t: lt }));
    const cu = seg(lt, 2.4, 6.2); if (cu > 0 && cu < 1) g += cat({ x: lerp(2050, -150, cu), y: 1010, s: .5, face: -1, run: lt * 12, bun: true, t: lt });
    const roll = lerp(40, -30, E.inOut(seg(lt, 0, 6.2)));
    const line = (y, s, size, color, start) => lt < start ? '' : txt(960, y, s, size, color, { op: f(clamp((lt - start) / .4) * 100) / 100 });
    let words = G(line(260, '雨城三日', 120, '#2a2622', .2) + line(400, '主演：A & B', 54, '#3a332c', .8) + line(480, '编剧和绘画：Claude', 54, '#3a332c', 1.3) + line(620, '五分钟计数：第 4 次', 58, '#c24a35', 2.2), `translate(0,${f(roll)})`);
    let tally = ''; for (let i = 0; i < 4; i++) { const v = E.out(seg(lt, 2.7 + i * .3, 2.9 + i * .3)); if (v > 0) tally += `<path d="M${f(1290 + i * 26)},${f(578 + roll)} l${f(4 * v)},${f(52 * v)}" stroke="#c24a35" stroke-width="7" stroke-linecap="round"/>`; }
    return { scene: g, words: words + tally, cam: '' };
  } },

  /* 11 · after the credits: her comment, once more */
  { id: 'stinger', dur: 2.6, dark: true, draw(lt) {
    const g = `<rect width="${W}" height="${H}" fill="#151311"/>`;
    const words = bubble(960, 640, q('B4', '……删掉。'), 'B', lt, .5, { size: 64, dx: -150, dy: -150, instant: true });
    return { scene: g, words, cam: '' };
  } },
];
