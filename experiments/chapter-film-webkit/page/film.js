/* compose one frame: scene (style filter) + words (crisp) under the shot's camera, shot transitions, paper grain */
'use strict';
const TR = .45;
const STARTS = []; { let a = 0; for (const s of SHOTS) { STARTS.push(a); a += s.dur; } }
const FILM_DUR = STARTS[STARTS.length - 1] + SHOTS[SHOTS.length - 1].dur;
function renderShot(sh, lt) {
  LAYER_N = 0;
  const r = sh.draw(lt), cam = r.cam ? ` transform="${r.cam}"` : '';
  const scr = (pic, part = 'scene') => ST.screen && !sh.dark ? ST.screen(pic, part) : pic;
  let out = scr(`<g${cam}>${sh.dark ? r.scene : wrapScene(r.scene)}</g>`) + (r.words ? `<g${cam}>${r.words}</g>` : '');
  // a see-through style gets a solid silhouette under a foreground layer, so it really covers what is behind
  if (r.fg) out += scr((ST.solidUnder ? `<g filter="url(#silF)">${r.fg}</g>` : '') + wrapScene(r.fg), 'fg');
  if (r.ui) out += `<g>${r.ui}</g>`;
  return out;
}
function frameSVG(t, style) {
  ST = STYLES[style] || STYLES.paper;
  if (ST.fps < 24) t = Math.floor(t * ST.fps + 1e-6) / ST.fps;   // crayon: drawn on twos
  FRAME = Math.floor(t * 24 + 1e-6);
  let i = 0; while (i < SHOTS.length - 1 && t >= STARTS[i + 1]) i++;
  const sh = SHOTS[i], lt = t - STARTS[i];
  let body = renderShot(sh, lt);
  const tr = sh.tr !== undefined ? sh.tr : (window.VLOG_MODE ? null : 'auto');
  if (i > 0 && tr === 'whip' && lt < .24) {
    const prev = renderShot(SHOTS[i - 1], SHOTS[i - 1].dur - .001), u = E.inOut(lt / .24);
    body = `<g filter="url(#whipB)"><g transform="translate(${f(-u * W)},0)">${prev}</g><g transform="translate(${f((1 - u) * W)},0)">${body}</g></g>`;
  } else if (i > 0 && tr === 'auto' && lt < TR && !ST.noFade) {
    const prev = renderShot(SHOTS[i - 1], SHOTS[i - 1].dur), u = E.inOut(lt / TR);
    if (ST.slide) body = prev + `<g transform="translate(${f((1 - u) * W)},0)"><rect x="-4" y="0" width="${W + 8}" height="${H}" fill="#000" opacity=".18" transform="translate(-10,0)"/>${body}</g>`;
    else body = prev + `<g opacity="${f(u * 1000) / 1000}">${body}</g>`;
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">${defs()}<rect width="${W}" height="${H}" fill="${ST.bg}"/>${body}${sh.dark ? '' : grainOverlay()}${window.SHOW_LABEL ? styleLabel() : ''}</svg>`;
}
/* overview reel: name of the look in the corner (?label in the page URL) */
const styleLabel = () => { const s = ST.name, w = textW(s, 40) + 70; return G(`<rect x="3" y="5" width="${f(w)}" height="66" rx="33" fill="#000" opacity=".22"/><rect width="${f(w)}" height="66" rx="33" fill="#fffdf8"/>` + txt(35, 46, s, 40, '#2a2622', { anchor: 'start' }), `translate(${f(W - 60 - w)},${H - 110})`); };
window.FILM_DUR = FILM_DUR;
window.renderAt = (t, style) => { document.getElementById('stage').innerHTML = frameSVG(t, style); };
window.warmFonts = async () => {
  const all = Object.values(QUOTES).join('') + Object.values(STYLES).map(s => s.name).join('') + 'DAY周五六日到了坐船出海最后观景台渡船个地方剪辑：　' + '雨城三日第一二三天面馆码头看晚霞又去这三天拍了张吃的主演：A&B编剧和绘画Claude五分钟计数第4次0123456789·伞翻了三次';
  document.getElementById('warm').textContent = all;
  document.getElementById('warm2').textContent = all;
  await document.fonts.ready; await new Promise(r => setTimeout(r, 300)); await document.fonts.ready;
  return document.fonts.check("40px 'LXGW WenKai'", '雨城三日');
};
