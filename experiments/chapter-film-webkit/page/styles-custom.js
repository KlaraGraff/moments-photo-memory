/* Custom looks written from someone's own description. This is what the film session does with the
   "describe the style you want" box: read the words, decide what they mean for paper, line, colour,
   texture and movement (the `understood` lines are shown back to the person), then write one style
   object with the same hooks as the presets. The drawing itself never changes. */
'use strict';

/* ---- example 1 ---- */
addStyle({ id: 'u-pencil', name: '作业本彩铅', custom: true,
  asked: '像小朋友用彩色铅笔画在作业本上：有淡蓝色的格子线，涂色涂出边一点，线条歪歪扭扭的。',
  understood: ['纸：白色作业本，淡蓝格子，左边一条红色竖线', '线：灰色铅笔线，细，每张都有点抖', '上色：彩铅斜着排线，只涂七八成满，和线错开一点（涂出边）', '动：每秒 12 张，像一张张画出来的'],
  bg: '#fbfaf4', fps: 12, noFade: true, solidUnder: '#fbfaf4', ink: '#4a4650',
  pal: c => mixc(c, '#ffffff', .16),
  outline: (col, o) => strokeA('#57535e', (o.sw || 3.4) * .62),
  line: (c, o) => mixc(ST.pal(c), '#57535e', .45),
  defs: () => `<style>.pfill *{stroke:none!important}.pline *:not(text){fill:none!important}</style>
  <filter id="pencilFill" filterUnits="userSpaceOnUse" x="-700" y="-700" width="3320" height="2480">
    <feTurbulence type="fractalNoise" baseFrequency=".02" numOctaves="2" seed="${boilSeed(4)}" result="n1"/>
    <feDisplacementMap in="SourceGraphic" in2="n1" scale="9" xChannelSelector="R" yChannelSelector="G" result="d"/>
    <feTurbulence type="fractalNoise" baseFrequency=".9 .03" numOctaves="2" seed="${boilSeed(2)}" result="n2"/>
    <feColorMatrix in="n2" type="matrix" values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  -4.2 0 0 0 2.75" result="m"/>
    <feComposite in="d" in2="m" operator="in"/>
  </filter>
  <filter id="pencilLine" filterUnits="userSpaceOnUse" x="-700" y="-700" width="3320" height="2480">
    <feTurbulence type="fractalNoise" baseFrequency=".05" numOctaves="2" seed="${boilSeed(6)}" result="n"/>
    <feDisplacementMap in="SourceGraphic" in2="n" scale="5" xChannelSelector="R" yChannelSelector="G" result="d"/>
    <feTurbulence type="fractalNoise" baseFrequency=".6" numOctaves="1" seed="8" result="n3"/>
    <feColorMatrix in="n3" type="matrix" values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  -2 0 0 0 1.9" result="m"/>
    <feComposite in="d" in2="m" operator="in"/>
  </filter>
  <pattern id="gridP" width="48" height="48" patternUnits="userSpaceOnUse"><path d="M0,.5 H48 M.5,0 V48" stroke="#9cc3e4" stroke-width="1.4" fill="none"/></pattern>`,
  /* colour pass: hatched in a rotated frame and nudged off the lines; line pass: the same drawing, outlines only */
  wrap: sc => `<g transform="rotate(35 960 540)"><g filter="url(#pencilFill)"><g transform="rotate(-35 960 540) translate(8,6)" class="pfill">${sc}</g></g></g><g filter="url(#pencilLine)" class="pline">${sc}</g>`,
  /* the exercise-book paper sits under the drawing, in screen space, and never under the subtitles */
  screen: (pic, part) => part === 'fg' ? pic : `<rect width="${W}" height="${H}" fill="#fbfaf4"/>${pic}<g style="mix-blend-mode:multiply" opacity=".6"><rect width="${W}" height="${H}" fill="url(#gridP)"/><path d="M150,0 V${H}" stroke="#e58b8b" stroke-width="3"/></g>`,
  grain: { op: .18, freq: '.9', a: .4 } });

/* ---- example 2 ---- */
addStyle({ id: 'u-film', name: '夏日旧胶片', custom: true,
  asked: '想要夏天傍晚那种感觉：颜色暖暖的，像旧胶片拍出来的，有颗粒、偶尔漏光，画面四周暗一点。',
  understood: ['画：照常的扁平画，不加描边', '色：整体偏暖偏黄，暗处发灰像褪了色，颜色稍淡', '质感：每帧不同的胶片颗粒、四角压暗、偶尔从右边漏进橙红的光、偶尔有灰尘点', '动：每秒 24 张，画面带一点点胶片抖动和明暗闪烁'],
  bg: '#f5efe3',
  defs: () => `<filter id="gradeF" x="0" y="0" width="100%" height="100%" filterUnits="userSpaceOnUse" color-interpolation-filters="sRGB">
    <feColorMatrix type="matrix" values=".86 .14 .04 0 .07  .06 .8 .08 0 .05  .02 .1 .64 0 .05  0 0 0 1 0"/>
    <feGaussianBlur stdDeviation=".8"/>
  </filter>
  <filter id="filmGrain" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency=".8" numOctaves="2" seed="${FRAME % 89}"/><feColorMatrix type="matrix" values=".33 .33 .33 0 0  .33 .33 .33 0 0  .33 .33 .33 0 0  0 0 0 0 1"/></filter>
  <radialGradient id="vig" cx=".5" cy=".5" r=".72"><stop offset=".5" stop-color="#2a1406" stop-opacity="0"/><stop offset="1" stop-color="#2a1406" stop-opacity=".6"/></radialGradient>
  <radialGradient id="leak"><stop offset="0" stop-color="#ffd08a" stop-opacity=".9"/><stop offset=".35" stop-color="#ff7a3a" stop-opacity=".55"/><stop offset="1" stop-color="#ff4a2a" stop-opacity="0"/></radialGradient>`,
  /* gate weave + exposure flicker, then the warm faded grade; subtitles stay out of it */
  screen: (pic, part) => {
    const r = rng(FRAME * 7 + 1), jx = (r() - .5) * 3, jy = (r() - .5) * 3.4, fl = 1 + (r() - .5) * .05;
    return `<g filter="url(#gradeF)"><g transform="translate(${f(jx)},${f(jy)})" opacity="${f(fl * 100) / 100}">${pic}</g></g>`;
  },
  over: () => {
    const t = FRAME / 24, r = rng(FRAME * 13 + 5);
    let g = `<rect width="${W}" height="${H}" filter="url(#filmGrain)" opacity=".2" style="mix-blend-mode:overlay"/>`;
    // light leaks: a few soft windows across the film, drifting in from the right
    for (const [a, b] of [[3.2, 4.4], [16.4, 17.6], [33.0, 35.2], [45.6, 47.0]]) {
      const u = seg(t, a, b); if (u <= 0 || u >= 1) continue;
      const k = Math.sin(Math.PI * u);
      g += `<ellipse cx="${f(W + 60 - 260 * u)}" cy="${f(300 + 260 * u)}" rx="${f(560 * k + 120)}" ry="${f(760 * k + 160)}" fill="url(#leak)" opacity="${f(k * .85 * 100) / 100}" style="mix-blend-mode:screen"/>`;
    }
    // dust: now and then a speck or a hair
    if (r() < .35) g += `<circle cx="${f(r() * W)}" cy="${f(r() * H)}" r="${f(1.5 + r() * 3)}" fill="#1d140c" opacity=".55"/>`;
    if (r() < .08) { const x = r() * W, y = r() * H; g += `<path d="M${f(x)},${f(y)} q${f(30 + r() * 40)},${f(-20 + r() * 40)} ${f(70 + r() * 50)},${f(r() * 30)}" stroke="#1d140c" stroke-width="1.6" fill="none" opacity=".45"/>`; }
    return g + `<rect width="${W}" height="${H}" fill="url(#vig)"/>`;
  } });
