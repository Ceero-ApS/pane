// Injected after the viewer loads. Builds the phone-in-a-window UI and Apple-style gestures.
(function () {
  if (window.__mirror) return;

  // ---- Geometry ---------------------------------------------------------------------------------------------
  // iPhone 17 Pro Max: body 78.0 x 163.4 mm; display 440 x 956 pt (1320 x 2868 px @ 460 ppi), corner radius 62 pt.
  // 1 mm = 6.04 pt, so the border around the display (2.55 mm) is 15.5 pt. Of that, 3.5 pt is the metal rail seen from
  // the front and 12 pt is the black glass border. iOS draws its corners with continuous curvature (not circular
  // arcs), so every outline here uses the same squircle construction as Figma's 60 % corner smoothing.
  const G = { PW: 471, PH: 987, SW: 440, SH: 956, BORDER: 15.5, RAIL: 3.5, R: 77.5, SMOOTH: 0.6, RSCREEN: 62 };
  function squircle(w, h, r, s) {
    const budget = Math.min(w, h) / 2; r = Math.min(r, budget);
    let p = (1 + s) * r, sm = s; if (p > budget) { sm = budget / r - 1; p = budget; }
    const rad = Math.PI / 180, arc = 90 * (1 - sm), arcLen = Math.sin(arc / 2 * rad) * r * Math.SQRT2;
    const alpha = (90 - arc) / 2, p3p4 = r * Math.tan(alpha / 2 * rad), beta = 45 * sm;
    const c = p3p4 * Math.cos(beta * rad), d = c * Math.tan(beta * rad), b = (p - arcLen - c - d) / 3, a = 2 * b;
    const f = (n) => +n.toFixed(3), R = f(r);
    return ['M', f(w - p), 0,
      'c', f(a), 0, f(a + b), 0, f(a + b + c), f(d), 'a', R, R, 0, 0, 1, f(arcLen), f(arcLen), 'c', f(d), f(c), f(d), f(b + c), f(d), f(a + b + c),
      'L', w, f(h - p),
      'c', 0, f(a), 0, f(a + b), f(-d), f(a + b + c), 'a', R, R, 0, 0, 1, f(-arcLen), f(arcLen), 'c', f(-c), f(d), f(-(b + c)), f(d), f(-(a + b + c)), f(d),
      'L', f(p), h,
      'c', f(-a), 0, f(-(a + b)), 0, f(-(a + b + c)), f(-d), 'a', R, R, 0, 0, 1, f(-arcLen), f(-arcLen), 'c', f(-d), f(-c), f(-d), f(-(b + c)), f(-d), f(-(a + b + c)),
      'L', 0, f(p),
      'c', 0, f(-a), 0, f(-(a + b)), f(d), f(-(a + b + c)), 'a', R, R, 0, 0, 1, f(arcLen), f(-arcLen), 'c', f(c), f(-d), f(b + c), f(-d), f(a + b + c), f(-d), 'Z'].join(' ');
  }
  // The bodywork: metal rail, black glass border. The screen (a 440 x 956 box) is clipped to the display outline.
  function phoneBodySvg() {
    const outer = squircle(G.PW, G.PH, G.R, G.SMOOTH), gw = G.PW - 2 * G.RAIL, gh = G.PH - 2 * G.RAIL;
    const glass = squircle(gw, gh, G.R - G.RAIL, G.SMOOTH);
    return `<svg id="mb-body" width="${G.PW}" height="${G.PH}" viewBox="0 0 ${G.PW} ${G.PH}" shape-rendering="geometricPrecision">` +
      `<defs><linearGradient id="mb-rail" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="${G.PW}" y2="${G.PH}">` +
        '<stop offset="0" stop-color="#8d8d93"/><stop offset=".16" stop-color="#55555a"/><stop offset=".5" stop-color="#2b2b2f"/>' +
        '<stop offset=".84" stop-color="#5a5a5f"/><stop offset="1" stop-color="#919197"/></linearGradient>' +
      `<clipPath id="mb-outer"><path d="${outer}"/></clipPath></defs>` +
      `<path d="${outer}" fill="url(#mb-rail)"/>` +
      `<path d="${outer}" fill="none" stroke="rgba(255,255,255,.30)" stroke-width="1.2" clip-path="url(#mb-outer)"/>` +
      `<g transform="translate(${G.RAIL} ${G.RAIL})"><path d="${glass}" fill="#000"/>` +
        `<path d="${glass}" fill="none" stroke="rgba(255,255,255,.10)" stroke-width="1" clip-path="url(#mb-glass)"/></g>` +
      `<clipPath id="mb-glass"><path d="${glass}"/></clipPath></svg>`;
  }
  window.__mbGeo = { G, squircle, phoneBodySvg };
  if (window.__MB_TEST) return;
  const W = 491, H = 1127;  // design box: toolbars + phone
  const sleep = (ms) => new Promise(r => setTimeout(r, ms));
  const touch = (type, x, y, edge) => postJson('/touch', edge ? { type, x, y, edge } : { type, x, y });
  const native = (cmd, extra) => { try { webkit.messageHandlers.win.postMessage(Object.assign({ cmd }, extra || {})); } catch (e) {} };

  async function path(x1, y1, x2, y2, steps, dt, holdMs, edge) {
    await touch('contact', x1, y1, edge);
    for (let i = 1; i <= steps; i++) {
      await sleep(dt);
      await touch('contact', Math.round(x1 + (x2 - x1) * i / steps), Math.round(y1 + (y2 - y1) * i / steps), edge);
    }
    if (holdMs) await sleep(holdMs);
    await touch('release', x2, y2, edge);
  }
  const press = (name) => postJson('/button', { name, state: 'press' });
  const click = (id) => { const b = document.getElementById(id); if (b) b.click(); };
  const api = {
    home: () => press('home'),
    siri: () => press('siri'),
    back: () => path(2000, 32768, 40000, 32768, 10, 12, 0, 'left'),
    forward: () => path(63500, 32768, 25000, 32768, 10, 12, 0, 'right'),
    notifications: () => path(16000, 200, 16000, 38000, 12, 12, 0, 'top'),
    control: () => path(52000, 200, 52000, 38000, 12, 12, 0, 'top'),
    switcher: () => path(32768, 65400, 32768, 40000, 14, 14, 450, 'bottom'),
    spotlight: () => path(32768, 22000, 32768, 46000, 10, 14, 0),
    // Wake (only if the screen is dark: the side button would otherwise put it to sleep), swipe up from the
    // bottom edge, then leave keyboard focus on the screen so the passcode can be typed on the Mac keyboard.
    // The passcode itself never touches this code: keys go straight to the phone.
    isDark: () => { const c = document.getElementById('c'); if (!c.width) return true;
      const t = document.createElement('canvas'); t.width = t.height = 12; const g = t.getContext('2d');
      g.drawImage(c, 0, 0, 12, 12); const d = g.getImageData(0, 0, 12, 12).data; let sum = 0;
      for (let i = 0; i < d.length; i += 4) sum += d[i] + d[i + 1] + d[i + 2]; return sum / (d.length / 4 * 3) < 6; },
    // The stream sends no frame when the display turns off, so the last lit frame stays on screen and isDark()
    // cannot see a sleeping phone. A bottom-edge swipe on a sleeping phone only wakes it, so swipe twice: the
    // first wakes (a no-op on a lit phone), the second raises the passcode pad.
    unlock: async () => { if (api.isDark()) { await press('lock'); await sleep(900); }
      const up = () => path(32768, 65400, 32768, 26000, 14, 12, 0, 'bottom');
      await up(); await sleep(900); await up(); document.getElementById('c').focus({ preventScroll: true }); },
    lock: () => press('lock'),
    shot: () => { const c = document.getElementById('c'); c.toBlob((b) => { const r = new FileReader();
        r.onload = () => native('shot', { data: String(r.result).split(',')[1] }); r.readAsDataURL(b); }, 'image/png'); },
  };
  window.__mirror = api;

  const svg = (d) => '<svg viewBox="0 0 24 24">' + d + '</svg>';
  const I = {
    wifi: '<path d="M2.5 9a14 14 0 0 1 19 0M5.5 12.5a9.5 9.5 0 0 1 13 0M8.6 16a5 5 0 0 1 6.8 0"/><circle cx="12" cy="19.2" r=".9" fill="currentColor"/>',
    cam: '<path d="M4 8.5h3l1.6-2.5h6.8L17 8.5h3a1 1 0 0 1 1 1V18a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V9.5a1 1 0 0 1 1-1z"/><circle cx="12" cy="13.5" r="3.4"/>',
    rec: '<circle cx="12" cy="12" r="8.2"/><circle cx="12" cy="12" r="3.6" fill="currentColor"/>',
    pin: '<path d="M9 3h6l-1 6 3.5 3.5v1.5h-5.5V21h-1v-7H6.5v-1.5L10 9z" fill="currentColor"/>',
    rot: '<rect x="3.5" y="7.5" width="11" height="13" rx="2"/><path d="M12 3.5h6.5a2 2 0 0 1 2 2V12M17.5 9.5l3 2.5 3-2.5" transform="translate(-1 0)"/>',
    lock: '<rect x="5" y="10.5" width="14" height="10" rx="2"/><path d="M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5"/>',
    gear: '<circle cx="12" cy="12" r="3"/><path d="M12 2.8v2.4M12 18.8v2.4M2.8 12h2.4M18.8 12h2.4M5.5 5.5l1.7 1.7M16.8 16.8l1.7 1.7M5.5 18.5l1.7-1.7M16.8 7.2l1.7-1.7"/>',
    back: '<path d="M14.5 5 7.5 12l7 7"/>', fwd: '<path d="M9.5 5l7 7-7 7"/>',
    home: '<path d="M3.8 11 12 4l8.2 7v8.2a1 1 0 0 1-1 1H15v-5.2H9v5.2H4.8a1 1 0 0 1-1-1z"/>',
    bell: '<path d="M6 17.5V11a6 6 0 0 1 12 0v6.5l1.5 1.5h-15zM10 21h4"/>',
    ctrl: '<rect x="3" y="4" width="18" height="7" rx="3.5"/><circle cx="7" cy="7.5" r="1.8" fill="currentColor"/><rect x="3" y="13" width="18" height="7" rx="3.5"/><circle cx="17" cy="16.5" r="1.8" fill="currentColor"/>',
    wave: '<path d="M5 10v4M8.5 7v10M12 4v16M15.5 8v8M19 10.5v3"/>',
    srch: '<circle cx="10.5" cy="10.5" r="6.5"/><path d="M15.5 15.5 20.5 20.5"/>',
  };
  const ic = (id, key, title) => `<button class="ic" id="${id}" title="${title}">${svg(I[key])}</button>`;

  const root = document.createElement('div');
  root.id = 'mb-root';
  root.innerHTML =
    '<div class="pill" id="mb-top">' +
      '<div class="lights"><i id="l-close"></i><i id="l-min"></i><i id="l-zoom"></i></div>' +
      `<svg class="wifi" viewBox="0 0 24 24" fill="none" stroke-width="1.8" stroke-linecap="round">${I.wifi}</svg>` +
      '<span class="title">iPhone</span><span class="sp"></span>' +
      ic('t-unlock', 'lock', 'Wake & Unlock (⌘U) — then type your passcode on this keyboard') + ic('t-shot', 'cam', 'Screenshot (⇧⌘S)') + ic('t-rec', 'rec', 'Record screen') + ic('t-pin', 'pin', 'Keep on top') +
      ic('t-rot', 'rot', 'Rotate') + ic('t-gear', 'gear', 'More') +
      '<div id="mb-menu"><div data-a="sound">Toggle Sound</div><div data-a="style">Toggle Light / Dark</div>' +
      '<div data-a="size1">Actual Size (⌘0)</div><div data-a="restart">Restart Stream</div></div>' +
    '</div>' +
    '<div id="mb-phone">' + phoneBodySvg() + '<div id="mb-screen"></div>' +
      '<div class="hwb l" style="top:131px;height:44px" data-b="mute"></div>' +
      '<div class="hwb l" style="top:203px;height:70px" data-b="volume-up"></div>' +
      '<div class="hwb l" style="top:289px;height:70px" data-b="volume-down"></div>' +
      '<div class="hwb r" style="top:246px;height:108px" data-b="lock"></div>' +
    '</div>' +
    '<div class="pill" id="mb-bot">' +
      ic('b-back', 'back', 'Back') + ic('b-home', 'home', 'Home Screen (⌘1)') + ic('b-notif', 'bell', 'Notifications') +
      ic('b-ctrl', 'ctrl', 'Control Center') + ic('b-siri', 'wave', 'Siri') + ic('b-srch', 'srch', 'Spotlight (⌘3)') + ic('b-fwd', 'fwd', 'Forward') +
    '</div>' + ['n','s','e','w','nw','ne','sw','se'].map((e) => `<div class="rz ${e}" data-e="${e}"></div>`).join('');
  document.body.appendChild(root);

  const screen = root.querySelector('#mb-screen');
  screen.style.clipPath = screen.style.webkitClipPath = "path('" + squircle(G.SW, G.SH, G.RSCREEN, G.SMOOTH) + "')";
  screen.appendChild(document.getElementById('c'));
  const off = document.getElementById('offline-overlay'); if (off) screen.appendChild(off);

  // Touch indicator (see skin.css). Listens passively on the window so it never interferes with the viewer's own touch code.
  const dot = document.createElement('div'); dot.id = 'mb-touch';
  const NS = 'http://www.w3.org/2000/svg', trail = document.createElementNS(NS, 'svg'); trail.id = 'mb-trail';
  const trailPath = document.createElementNS(NS, 'path'); trail.appendChild(trailPath);
  screen.appendChild(trail); screen.appendChild(dot);
  let pts = [], dragging = false, fade = 0;
  const local = (e) => { const r = screen.getBoundingClientRect(), k = r.width / G.SW; return { x: (e.clientX - r.left) / k, y: (e.clientY - r.top) / k }; };
  const inside = (p) => p.x >= 0 && p.y >= 0 && p.x <= G.SW && p.y <= G.SH;
  const place = (p) => { dot.style.translate = p.x + 'px ' + p.y + 'px'; };
  const cvEl = document.getElementById('c');
  window.addEventListener('pointermove', (e) => {
    if (e.pointerType !== 'mouse') return;
    const p = local(e), over = e.target === cvEl;
    if (over || dragging) { place(p); dot.classList.add('on'); } else dot.classList.remove('on');
    if (dragging) { pts.push(p); if (pts.length > 40) pts.shift();
      trailPath.setAttribute('d', 'M' + pts.map((q) => q.x.toFixed(1) + ' ' + q.y.toFixed(1)).join('L')); }
  }, true);
  window.addEventListener('pointerdown', (e) => {
    if (e.pointerType !== 'mouse' || e.target !== cvEl) return;
    dragging = true; pts = [local(e)]; clearTimeout(fade);
    trailPath.setAttribute('d', ''); trail.classList.add('live'); dot.classList.add('down'); place(pts[0]); dot.classList.add('on');
  }, true);
  const release = (e) => {
    if (!dragging) return; dragging = false; dot.classList.remove('down'); trail.classList.remove('live');
    if (e && e.target !== cvEl) dot.classList.remove('on');
    fade = setTimeout(() => { trailPath.setAttribute('d', ''); pts = []; }, 400);
  };
  window.addEventListener('pointerup', release, true); window.addEventListener('pointercancel', release, true);
  document.documentElement.addEventListener('mouseleave', () => { if (!dragging) dot.classList.remove('on'); });
  window.addEventListener('blur', () => { dot.classList.remove('on'); });

  function fit() { root.style.transform = 'scale(' + (window.innerWidth / W) + ')'; }
  window.addEventListener('resize', fit); window.addEventListener('load', fit); fit();
  try { new ResizeObserver(fit).observe(document.documentElement); } catch (e) {}
  setInterval(fit, 700);

  // The encoder aligns frames to 16 px, so a 1320 x 2868 display arrives as a 1328 x 2896 frame whose extra right
  // columns and bottom rows are black, and the viewer squeezes that whole frame into its 1320 x 2868 canvas. The
  // picture therefore ends early (8 columns / 27 rows) and is scaled 0.4 % unevenly. Both are known exactly from
  // coded size / display size, so stretch the canvas by those ratios inside the clipped screen (with 1.5 px of
  // overscan to hide the blended edge pixel) and map taps back, since the viewer normalises over the whole canvas.
  let kx = 1, ky = 1;
  function applyScale() {
    const cv = document.getElementById('c');
    const f = (typeof lastFrame !== 'undefined') ? lastFrame : null, ds = (typeof displaySize !== 'undefined') ? displaySize : null;
    if (!cv.width || !f || !ds || !ds.width || !ds.height) return false;
    const rotated = (f.codedWidth > f.codedHeight) !== (ds.width > ds.height);
    kx = rotated ? 1 : f.codedWidth / ds.width; ky = rotated ? 1 : f.codedHeight / ds.height;
    const ox = 1 + 1.5 / cv.width, oy = 1 + 1.5 / cv.height;
    cv.style.setProperty('width', 'calc(100% * ' + (kx * ox) + ')', 'important');
    cv.style.setProperty('height', 'calc(100% * ' + (ky * oy) + ')', 'important');
    window.__scale = [kx, ky];
    return true;
  }
  setInterval(applyScale, 600);
  const origTouch = window.touchCoords;
  if (typeof origTouch === 'function') window.touchCoords = function (e) {
    const t = origTouch(e);
    if (!(typeof visualRotation !== 'undefined' && visualRotation)) { t.x = Math.min(65535, Math.round(t.x * kx)); t.y = Math.min(65535, Math.round(t.y * ky)); }
    return t;
  };

  const on = (id, fn) => root.querySelector('#' + id).addEventListener('click', fn);
  on('b-back', api.back); on('b-home', api.home); on('b-notif', api.notifications); on('b-ctrl', api.control);
  on('b-siri', api.siri); on('b-srch', api.spotlight); on('b-fwd', api.forward);
  on('l-close', () => native('close')); on('l-min', () => native('minimize')); on('l-zoom', () => native('size', { to: 'fit' }));
  on('t-shot', api.shot); on('t-unlock', api.unlock);
  on('t-rec', () => { click('record'); root.querySelector('#t-rec').classList.toggle('on'); });
  on('t-pin', () => { const b = root.querySelector('#t-pin'); b.classList.toggle('pinned'); native('pin', { on: b.classList.contains('pinned') }); });
  on('t-rot', () => click('rotate-right'));
  const menu = root.querySelector('#mb-menu');
  on('t-gear', (e) => { e.stopPropagation(); menu.classList.toggle('open'); });
  document.addEventListener('click', () => menu.classList.remove('open'));
  menu.addEventListener('click', (e) => {
    const a = e.target.dataset && e.target.dataset.a; if (!a) return;
    if (a === 'sound') click('sound-toggle'); else if (a === 'style') click('style-toggle');
    else if (a === 'restart') click('restart'); else if (a === 'size1') native('size', { to: 'actual' });
  });

  // Hardware buttons: held while pressed, like the real ones.
  root.querySelectorAll('.hwb').forEach((el) => {
    const name = el.dataset.b;
    el.addEventListener('pointerdown', (e) => { e.preventDefault(); el.setPointerCapture(e.pointerId); postJson('/button', { name, state: 'down' }); });
    const up = () => postJson('/button', { name, state: 'up' });
    el.addEventListener('pointerup', up); el.addEventListener('pointercancel', up);
  });

  // Window drag by the toolbar background, resize by the bottom-right corner (handled natively).
  ['mb-top', 'mb-bot'].forEach((id) => root.querySelector('#' + id).addEventListener('mousedown', (e) => {
    if (e.target.closest('button, .lights, #mb-menu')) return; native('drag'); }));
  root.querySelectorAll('.rz').forEach((el) => el.addEventListener('mousedown', (e) => { e.preventDefault(); native('resize', { edge: el.dataset.e }); }));

  window.addEventListener('keydown', (e) => {
    if (!e.metaKey) return;
    const k = e.key;
    if (k === '1') api.home(); else if (k === '2') api.switcher(); else if (k === '3') api.spotlight();
    else if (e.shiftKey && k.toLowerCase() === 's') api.shot();
    else if (k.toLowerCase() === 'u') api.unlock(); else if (k.toLowerCase() === 'l') api.lock(); else return;
    e.preventDefault();
  }, true);

  // Open gracefully: stay invisible until the scale is right and the first frame is on the canvas.
  (function () {
    const t0 = Date.now(), cv = document.getElementById('c');
    const iv = setInterval(() => {
      const ok = cv.width > 600 && applyScale();
      if (ok || Date.now() - t0 > 12000) {
        fit(); clearInterval(iv);
        requestAnimationFrame(() => requestAnimationFrame(() => { document.documentElement.classList.add('mb-ready'); native('ready'); }));
      }
    }, 80);
  })();
})();
