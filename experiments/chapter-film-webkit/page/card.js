/* character card: the two leads and the running-gag cat, with the expressions the film uses */
'use strict';
function cardSVG(style) {
  ST = STYLES[style] || STYLES.paper; FRAME = 0;
  let g = '';
  const row = (who, y, poses) => poses.map((p, i) => person(who, Object.assign({ x: 560 + i * 300, y, s: .78, face: 1, t: 1.3 }, p))).join('');
  g += layer(person('A', { x: 230, y: 545, s: 1.2, face: 1, t: 0, eyes: 'dot' }) + person('B', { x: 230, y: 1000, s: 1.22, face: 1, t: 0, mouth: 'smile' }), 2);
  g += layer(row('A', 470, [{ eyes: 'happy', mouth: 'smug', aR: 80, eR: 75, tilt: -6 }, { mouth: 'wave', sweat: 1 }, { eyes: 'closed', mouth: 'open', aL: 30, eL: -100, aR: 30, eR: -100 }, { eyes: 'happy', mouth: 'grin', aL: 40, eL: -105, aR: 40, eR: -105, tilt: -7 }]));
  g += layer(row('B', 950, [{ eyes: 'glare', look: 1, mouth: 'frown', aL: 22, eL: -112, aR: 22, eR: -112 }, { eyes: 'wide', mouth: 'open', aR: 92 }, { eyes: 'sparkle', mouth: 'o', aL: 30, eL: -100, aR: 30, eR: -100 }, { eyes: 'happy', mouth: 'smile' }]));
  g += layer(cat({ x: 1745, y: 390, s: 1.15, face: -1, eyes: 'innocent', bun: true, t: 0 }));
  let w = '';
  w += txt(80, 80, '角色卡', 56, '#2a2622', { anchor: 'start' }) + txt(260, 80, `画风：${ST.name} · 虚构示例，不是真人`, 32, '#7a6a58', { anchor: 'start' });
  w += txt(560 + 450, 535, 'A：圆眼镜、翘起的一撮头发、蓝色卫衣、手表', 30, CH.A.ink);
  w += txt(560 + 450, 1040, 'B：齐刘海短发、红围巾、米色外套', 30, CH.B.ink);
  w += txt(1735, 470, '橘猫：每部都会路过的老梗', 28, '#c96d28');
  ['得意', '心虚', '笑到弯腰', '叉腰'].forEach((s, i) => { w += txt(560 + i * 300, 130 + 20, s, 28, '#7a6a58'); });
  ['瞪人', '指着', '看呆了', '开心'].forEach((s, i) => { w += txt(560 + i * 300, 600 + 20, s, 28, '#7a6a58'); });
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">${defs()}<rect width="${W}" height="${H}" fill="${ST.bg}"/><g transform="translate(0,30) scale(1,.94)">${wrapScene(g)}<g>${w}</g></g>${grainOverlay()}</svg>`;
}
window.renderCard = style => { document.getElementById('stage').innerHTML = cardSVG(style); };
