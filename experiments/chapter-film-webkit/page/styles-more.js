/* More preset looks. Same drawing, same hooks as the four in core.js (see the comment above STYLES). */
'use strict';

/* 水彩: lighter washes that bleed a little at the edges, pigment pooling along each shape's rim,
   uneven wash (big soft blotches), cold-press paper grain */
addStyle({ id: 'water', name: '水彩', bg: '#f8f4ea', ink: '#3a3330',
  pal: c => mixc(c, '#fbf8f0', .2),
  outline: (col, o) => strokeA(shade(col, -.34), (o.sw || 3.4) * 1.15, ' stroke-opacity=".55"'),
  line: (c, o) => mixc(ST.pal(c), '#3a3430', .22),
  defs: () => `<filter id="waterF" filterUnits="userSpaceOnUse" x="-700" y="-700" width="3320" height="2480" color-interpolation-filters="sRGB">
    <feTurbulence type="fractalNoise" baseFrequency=".016" numOctaves="3" seed="4" result="n1"/>
    <feDisplacementMap in="SourceGraphic" in2="n1" scale="9" xChannelSelector="R" yChannelSelector="G" result="d"/>
    <feGaussianBlur in="d" stdDeviation=".5" result="b"/>
    <feTurbulence type="fractalNoise" baseFrequency=".012" numOctaves="3" seed="11" result="n2"/>
    <feColorMatrix in="n2" type="matrix" values=".33 .33 .33 0 0  .33 .33 .33 0 0  .33 .33 .33 0 0  0 0 0 0 1" result="g"/>
    <feComposite in="b" in2="g" operator="arithmetic" k1=".42" k2=".8" k3="0" k4="0" result="wash"/>
    <feTurbulence type="fractalNoise" baseFrequency=".45" numOctaves="2" seed="17" result="n3"/>
    <feColorMatrix in="n3" type="matrix" values=".33 .33 .33 0 0  .33 .33 .33 0 0  .33 .33 .33 0 0  0 0 0 0 1" result="g2"/>
    <feComposite in="wash" in2="g2" operator="arithmetic" k1=".22" k2=".9" k3="0" k4="0"/>
  </filter>`,
  wrap: sc => `<g filter="url(#waterF)">${sc}</g>`, grain: { op: .32, freq: '.6', a: .5 } });

/* 像素游戏: the picture is sampled on a 7-pixel grid (a little more saturated), thick dark outlines
   so figures still read as sprites, drawn at 12 frames a second, faint scanlines. Subtitles stay sharp. */
const PX = 7;
addStyle({ id: 'pixel', name: '像素游戏', bg: '#f5efe3', fps: 12, noFade: true, ink: '#1d1a17',
  pal: c => c,
  outline: (col, o) => strokeA(shade(col, -.62), (o.sw || 3.4) * 1.9),
  line: (c, o) => ST.pal(c),
  defs: () => `<filter id="pixF" filterUnits="userSpaceOnUse" x="0" y="0" width="${W}" height="${H}" color-interpolation-filters="sRGB">
    <feFlood x="${(PX - 1) / 2}" y="${(PX - 1) / 2}" width="1" height="1" flood-color="#000" result="dot"/>
    <feComposite in="dot" in2="dot" operator="over" x="0" y="0" width="${PX}" height="${PX}" result="cell"/>
    <feTile in="cell" result="grid"/>
    <feComposite in="SourceGraphic" in2="grid" operator="in" result="s"/>
    <feMorphology in="s" operator="dilate" radius="${(PX - 1) / 2}" result="m"/>
    <feColorMatrix in="m" type="saturate" values="1.18"/>
  </filter>
  <pattern id="scan" width="${PX}" height="${PX}" patternUnits="userSpaceOnUse"><rect y="${PX - 1}" width="${PX}" height="1" fill="#000" opacity=".16"/></pattern>`,
  screen: pic => `<g filter="url(#pixF)">${pic}</g>`,
  over: () => `<rect width="${W}" height="${H}" fill="url(#scan)"/>` });

/* 黑板粉笔: pastel chalk on a green-grey board. Fills are chalky (the board shows through the grain),
   outlines in white chalk, eyes "wiped" in board colour, the chalk boils on twos, eraser smudges. */
const BOARD = '#27352e';
addStyle({ id: 'chalk', name: '黑板粉笔', bg: BOARD, fps: 12, noFade: true, solidUnder: BOARD, ink: '#25302a',
  pal: c => mixc(mixc(c, '#8f948c', .12), '#f6f3ea', .3),
  grad: c => mixc(mixc(c, '#8f948c', .2), BOARD, .52),   // skies stay mostly board, so the figures carry the chalk
  outline: (col, o) => strokeA('#eeeadf', (o.sw || 3.4) * 1.05),
  line: (c, o) => mixc(ST.pal(c), '#eeeadf', .35),
  defs: () => `<filter id="chalkF" filterUnits="userSpaceOnUse" x="-700" y="-700" width="3320" height="2480">
    <feTurbulence type="fractalNoise" baseFrequency=".03" numOctaves="2" seed="${boilSeed(5)}" result="n1"/>
    <feDisplacementMap in="SourceGraphic" in2="n1" scale="4" xChannelSelector="R" yChannelSelector="G" result="d"/>
    <feTurbulence type="fractalNoise" baseFrequency=".4 .06" numOctaves="3" seed="${boilSeed(3)}" result="n2"/>
    <feColorMatrix in="n2" type="matrix" values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  -3.2 0 0 0 2.65" result="m"/>
    <feComposite in="d" in2="m" operator="in"/>
  </filter>
  <radialGradient id="boardVig" cx=".5" cy=".5" r=".75"><stop offset=".5" stop-color="#000" stop-opacity="0"/><stop offset="1" stop-color="#0d1210" stop-opacity=".5"/></radialGradient>`,
  wrap: sc => `<g transform="rotate(-30 960 540)"><g filter="url(#chalkF)"><g transform="rotate(30 960 540)">${sc}</g></g></g>`,
  over: () => {
    const r = rng(77); let g = '';
    for (let i = 0; i < 5; i++) g += `<ellipse cx="${f(r() * W)}" cy="${f(r() * H)}" rx="${f(220 + r() * 260)}" ry="${f(60 + r() * 90)}" fill="#e9e6dc" opacity=".05" filter="url(#soft)" transform="rotate(${f(r() * 30 - 15)} 960 540)"/>`;
    return g + `<rect width="${W}" height="${H}" fill="url(#boardVig)"/>`;
  } });
