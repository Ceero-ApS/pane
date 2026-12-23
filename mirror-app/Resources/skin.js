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
    shot: (copy) => { const c = document.getElementById('c'); c.toBlob((b) => { const r = new FileReader();
        r.onload = () => native('shot', { data: String(r.result).split(',')[1], copy: copy === true }); r.readAsDataURL(b); }, 'image/png'); },
    copyShot: () => api.shot(true),
    volumeUp: () => press('volume-up'), volumeDown: () => press('volume-down'), mute: () => press('mute'),
    record: () => toggleRecord(),
    composer: () => openComposer(), apps: () => openApps(), customize: () => openBarEditor(),
    setPinned: (on) => { root.querySelector('#t-pin').classList.toggle('pinned', !!on); },
    setApps: (list) => { appsList = list; renderApps(); }, appsError: (m) => { appsList = null; appsMsg(m); },
    recStopped: (ok) => { setRecUi(false); },
  };
  const prefs = window.__panePrefs || {};
  const setPref = (key, value) => { prefs[key] = value; native('pref', { key, value }); };
  window.__mirror = api;

  const svg = (d) => '<svg viewBox="0 0 24 24">' + d + '</svg>';
  const I = {
    wifi: '<path d="M2.5 9a14 14 0 0 1 19 0M5.5 12.5a9.5 9.5 0 0 1 13 0M8.6 16a5 5 0 0 1 6.8 0"/><circle cx="12" cy="19.2" r=".9" fill="currentColor"/>',
    pause: '<path d="M9 6v12M15 6v12"/>',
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
    apps: '<rect x="4" y="4" width="6.5" height="6.5" rx="1.6"/><rect x="13.5" y="4" width="6.5" height="6.5" rx="1.6"/><rect x="4" y="13.5" width="6.5" height="6.5" rx="1.6"/><rect x="13.5" y="13.5" width="6.5" height="6.5" rx="1.6"/>',
    volup: '<path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z"/><path d="M15.5 9a4.5 4.5 0 0 1 0 6M18 6.5a8 8 0 0 1 0 11"/>',
    voldn: '<path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z"/><path d="M15.5 9a4.5 4.5 0 0 1 0 6"/>',
    mute: '<path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z"/><path d="M16 9.5l5 5M21 9.5l-5 5"/>',
    kbd: '<rect x="3" y="6.5" width="18" height="11" rx="2"/><path d="M6.5 10h.01M10 10h.01M13.5 10h.01M17 10h.01M7 14h10"/>',
  };
  const ic = (id, key, title) => `<button class="ic" id="${id}" title="${title}">${svg(I[key])}</button>`;

  const root = document.createElement('div');
  root.id = 'mb-root';
  root.innerHTML =
    '<div class="pill" id="mb-top">' +
      '<div class="lights"><i id="l-close"></i><i id="l-min"></i><i id="l-zoom"></i></div>' +
      `<svg class="wifi" viewBox="0 0 24 24" fill="none" stroke-width="1.8" stroke-linecap="round">${I.wifi}</svg>` +
      '<span class="title">iPhone</span><span class="sp"></span>' +
      ic('t-unlock', 'lock', 'Wake & Unlock (⌘U) — then type your passcode on this keyboard') + ic('t-pause', 'pause', 'Pause mirroring (⌘P): frees the camera and microphone') + ic('t-shot', 'cam', 'Screenshot (⇧⌘S)') + ic('t-rec', 'rec', 'Record screen') + ic('t-pin', 'pin', 'Keep on top') +
      ic('t-rot', 'rot', 'Rotate') + ic('t-gear', 'gear', 'More') +
      '<div id="mb-menu"><div data-a="apps">Apps…  ⌘K</div><div data-a="type">Type Text…  ⌥⌘T</div><div data-a="bar">Customize Bottom Bar…</div><hr>' +
      '<div data-a="sound">Toggle Sound</div><div data-a="style">Toggle Light / Dark</div>' +
      '<div data-a="size1">Actual Size (⌘0)</div><div data-a="restart">Restart Stream</div></div>' +
    '</div>' +
    '<div id="mb-phone">' + phoneBodySvg() + '<div id="mb-screen"></div>' +
      '<div class="hwb l" style="top:131px;height:44px" data-b="mute"></div>' +
      '<div class="hwb l" style="top:203px;height:70px" data-b="volume-up"></div>' +
      '<div class="hwb l" style="top:289px;height:70px" data-b="volume-down"></div>' +
      '<div class="hwb r" style="top:246px;height:108px" data-b="lock"></div>' +
    '</div>' +
    '<div class="pill" id="mb-bot"></div>' + ['n','s','e','w','nw','ne','sw','se'].map((e) => `<div class="rz ${e}" data-e="${e}"></div>`).join('');
  document.body.appendChild(root);

  const screen = root.querySelector('#mb-screen');
  screen.style.clipPath = screen.style.webkitClipPath = "path('" + squircle(G.SW, G.SH, G.RSCREEN, G.SMOOTH) + "')";
  screen.appendChild(document.getElementById('c'));
  const off = document.getElementById('offline-overlay'); if (off) screen.appendChild(off);

  // Shown while the phone is locked (native reports it): one click runs Touch ID unlock, or sets it up the first time.
  const lockPill = document.createElement('div'); lockPill.id = 'mb-lockpill'; screen.appendChild(lockPill);
  const FP = '<svg viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><path d="M12 11v3.2c0 2-.5 3.8-1.6 5.3"/><path d="M8.6 14.2c0 1.6-.3 3-.9 4.2"/><path d="M15.4 12.2c0 2.6-.5 4.6-1.5 6.3"/><path d="M5.6 11.6A6.4 6.4 0 0 1 12 5a6.4 6.4 0 0 1 6.4 6.6c0 1.1 0 2.1-.2 3.1"/><path d="M5.2 8.3A9 9 0 0 1 12 3c3.4 0 6.4 1.9 7.8 4.6"/></svg>';
  window.__lock = (locked, saved) => {
    lockPill.dataset.saved = saved ? '1' : '0';
    lockPill.innerHTML = FP + '<span>' + (saved ? 'Unlock with Touch ID' : 'Set up Touch ID unlock') + '</span>';
    lockPill.classList.toggle('on', !!locked);
  };
  lockPill.addEventListener('mousedown', (e) => e.stopPropagation());
  lockPill.addEventListener('click', (e) => { e.stopPropagation(); native(lockPill.dataset.saved === '1' ? 'unlock' : 'setpass'); });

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
  // Bottom bar: a user-chosen, ordered subset of these (at most 8 fit), kept in the app's preferences.
  const BAR = {
    back: ['back', 'Back', () => api.back()], home: ['home', 'Home Screen (⌘1)', () => api.home()],
    notif: ['bell', 'Notifications (⌘4)', () => api.notifications()], ctrl: ['ctrl', 'Control Center (⌘5)', () => api.control()],
    siri: ['wave', 'Siri (⌘6)', () => api.siri()], srch: ['srch', 'Spotlight (⌘3)', () => api.spotlight()], fwd: ['fwd', 'Forward', () => api.forward()],
    apps: ['apps', 'Apps (⌘K)', () => api.apps()], type: ['kbd', 'Type Text (⌥⌘T)', () => api.composer()],
    volup: ['volup', 'Volume Up (⌥⌘↑)', () => api.volumeUp()], voldn: ['voldn', 'Volume Down (⌥⌘↓)', () => api.volumeDown()],
    mute: ['mute', 'Mute (⌥⌘M)', () => api.mute()],
  };
  const BAR_DEFAULT = ['back', 'home', 'notif', 'ctrl', 'siri', 'srch', 'fwd'], BAR_MAX = 8;
  const barIds = () => (Array.isArray(prefs.bar) ? prefs.bar.filter((k) => BAR[k]) : BAR_DEFAULT).slice(0, BAR_MAX);
  function renderBar() {
    const bot = root.querySelector('#mb-bot');
    bot.style.display = prefs.barHidden ? 'none' : '';
    bot.innerHTML = barIds().map((k) => ic('b-' + k, BAR[k][0], BAR[k][1])).join('');
    barIds().forEach((k) => on('b-' + k, BAR[k][2]));
  }
  renderBar();
  on('l-close', () => native('close')); on('l-min', () => native('minimize')); on('l-zoom', () => native('size', { to: 'fit' }));
  on('t-shot', api.shot); on('t-unlock', () => native('unlock'));
  on('t-rec', () => toggleRecord());
  on('t-pause', () => native('pauseMirror'));
  on('t-pin', () => { const b = root.querySelector('#t-pin'); b.classList.toggle('pinned'); native('pin', { on: b.classList.contains('pinned') }); });
  if (prefs.pinned) { api.setPinned(true); }
  on('t-rot', () => click('rotate-right'));
  const menu = root.querySelector('#mb-menu');
  on('t-gear', (e) => { e.stopPropagation(); menu.classList.toggle('open'); });
  document.addEventListener('click', () => menu.classList.remove('open'));
  menu.addEventListener('click', (e) => {
    const a = e.target.dataset && e.target.dataset.a; if (!a) return;
    if (a === 'sound') click('sound-toggle'); else if (a === 'style') click('style-toggle');
    else if (a === 'restart') click('restart'); else if (a === 'size1') native('size', { to: 'actual' });
    else if (a === 'apps') openApps(); else if (a === 'type') openComposer(); else if (a === 'bar') openBarEditor();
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


  // ---- Overlays inside the phone screen: app launcher, text composer, bottom-bar editor ------------------------------
  const mk = (id, html) => { const d = document.createElement('div'); d.id = id; d.className = 'mb-ov'; d.innerHTML = html; screen.appendChild(d); return d; };
  const stopKeys = (el) => el.addEventListener('keydown', (e) => e.stopPropagation(), false);
  const closeOv = () => { [appsEl, compEl, barEl].forEach((o) => o.classList.remove('open')); document.getElementById('c').focus({ preventScroll: true }); };

  // Apps: search, launch, pin. The list comes from the device through the app (never from the page), pins live in the prefs.
  const appsEl = mk('mb-apps', '<input id="mb-apps-q" placeholder="Search apps" spellcheck="false" autocomplete="off"><div id="mb-apps-list"></div>');
  const appsQ = appsEl.querySelector('#mb-apps-q'), appsL = appsEl.querySelector('#mb-apps-list');
  let appsList = null, appsSel = 0, appsShown = [];
  const pins = () => (Array.isArray(prefs.pins) ? prefs.pins : []);
  const esc = (t) => String(t).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  const appsMsg = (m) => { appsL.innerHTML = '<p class="msg">' + esc(m) + '</p>'; };
  function renderApps() {
    if (!appsList) return;
    const q = appsQ.value.trim().toLowerCase(), pinIds = new Set(pins().map((p) => p.id));
    const match = (a) => !q || String(a.name).toLowerCase().includes(q) || String(a.bundle_id).toLowerCase().includes(q);
    const pinned = pins().filter(match).map((p) => ({ name: p.name, bundle_id: p.id }));
    const rest = appsList.filter((a) => !pinIds.has(a.bundle_id) && match(a));
    appsShown = pinned.concat(rest); appsSel = Math.min(appsSel, Math.max(0, appsShown.length - 1));
    appsL.innerHTML = appsShown.length ? appsShown.map((a, i) =>
      `<div class="row${i === appsSel ? ' sel' : ''}" data-i="${i}"><span class="nm">${esc(a.name)}</span>` +
      `<button class="star${pinIds.has(a.bundle_id) ? ' on' : ''}" data-i="${i}" title="Pin to the top and to the menu bar">★</button></div>`).join('') : '<p class="msg">No apps match.</p>';
    const s = appsL.querySelector('.sel'); if (s) s.scrollIntoView({ block: 'nearest' });
  }
  function launchApp(a) { if (!a) return; native('launch', { bundle_id: a.bundle_id, name: a.name }); closeOv(); }
  function openApps() {
    closeOv(); appsEl.classList.add('open'); appsQ.value = ''; appsSel = 0;
    if (appsList) renderApps(); else { appsMsg('Loading apps…'); native('apps'); }
    appsQ.focus();
  }
  appsQ.addEventListener('input', () => { appsSel = 0; renderApps(); });
  appsQ.addEventListener('keydown', (e) => {
    e.stopPropagation();
    if (e.key === 'Escape') closeOv();
    else if (e.key === 'ArrowDown') { appsSel = Math.min(appsShown.length - 1, appsSel + 1); renderApps(); e.preventDefault(); }
    else if (e.key === 'ArrowUp') { appsSel = Math.max(0, appsSel - 1); renderApps(); e.preventDefault(); }
    else if (e.key === 'Enter') launchApp(appsShown[appsSel]);
  });
  appsL.addEventListener('click', (e) => {
    const i = e.target.closest('[data-i]'); if (!i) return; const a = appsShown[+i.dataset.i];
    if (e.target.classList.contains('star')) {
      const has = pins().some((p) => p.id === a.bundle_id);
      setPref('pins', has ? pins().filter((p) => p.id !== a.bundle_id) : pins().concat([{ id: a.bundle_id, name: a.name }]));
      renderApps();
    } else launchApp(a);
  });
  appsEl.addEventListener('mousedown', (e) => { if (e.target === appsEl) closeOv(); });

  // Text composer: a native Mac text field (accents, emoji, any input method). Send puts the text on the phone's
  // pasteboard and pastes it, so it lands exactly where the cursor is on the phone.
  const compEl = mk('mb-comp', '<textarea id="mb-comp-t" placeholder="Type here: accents, emoji and input methods work" spellcheck="true"></textarea>' +
    '<div class="bar"><span class="hint">⌘↵ send · esc close</span><span id="mb-comp-e"></span><button id="mb-comp-x">Close</button><button id="mb-comp-s" class="go">Send</button></div>');
  const compT = compEl.querySelector('#mb-comp-t'), compE = compEl.querySelector('#mb-comp-e');
  async function sendComposer() {
    const text = compT.value; if (!text) return; compE.textContent = '';
    try {
      const r = await fetch('/clipboard', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ text }) });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      await postJson('/key', { usages: [0xE3, 0x19] }); await sleep(70); await postJson('/key', { usages: [] });
      compT.value = '';
    } catch (e) { compE.textContent = 'Could not reach the phone clipboard (' + (e.message || e) + ')'; }
  }
  function openComposer() { closeOv(); compEl.classList.add('open'); compT.focus(); }
  compT.addEventListener('keydown', (e) => {
    e.stopPropagation();
    if (e.key === 'Escape') closeOv(); else if (e.key === 'Enter' && e.metaKey) { e.preventDefault(); sendComposer(); }
  });
  compEl.querySelector('#mb-comp-s').addEventListener('click', sendComposer);
  compEl.querySelector('#mb-comp-x').addEventListener('click', closeOv);

  // Bottom-bar editor: tick what shows, reorder with the arrows, or hide the bar.
  const barEl = mk('mb-baredit', '<h3>Bottom controls</h3><div id="mb-bl"></div><label class="hide"><input type="checkbox" id="mb-bh"> Hide the bottom bar</label>' +
    '<div class="bar"><span class="hint" id="mb-bn"></span><button class="go" id="mb-bd">Done</button></div>');
  const barL = barEl.querySelector('#mb-bl'), barH = barEl.querySelector('#mb-bh'), barN = barEl.querySelector('#mb-bn');
  let barOrder = [];
  function renderBarEditor() {
    const on_ = new Set(barIds());
    barL.innerHTML = barOrder.map((k, i) => `<div class="row"><label><input type="checkbox" data-k="${k}" ${on_.has(k) ? 'checked' : ''}> ${esc(BAR[k][1].replace(/ \(.*/, ''))}</label>` +
      `<span><button data-m="${i}:-1" ${i === 0 ? 'disabled' : ''}>▲</button><button data-m="${i}:1" ${i === barOrder.length - 1 ? 'disabled' : ''}>▼</button></span></div>`).join('');
    barN.textContent = on_.size + ' of ' + BAR_MAX + ' shown';
  }
  function openBarEditor() {
    closeOv(); const cur = barIds(); barOrder = cur.concat(Object.keys(BAR).filter((k) => !cur.includes(k)));
    barH.checked = !!prefs.barHidden; renderBarEditor(); barEl.classList.add('open');
  }
  barL.addEventListener('click', (e) => {
    const k = e.target.dataset && e.target.dataset.k, m = e.target.dataset && e.target.dataset.m;
    if (m) { const [i, d] = m.split(':').map(Number); const t = barOrder[i]; barOrder[i] = barOrder[i + d]; barOrder[i + d] = t; }
    const sel = barOrder.filter((x) => (x === k ? e.target.checked : barIds().includes(x)));
    if (k && sel.length > BAR_MAX) { e.target.checked = false; return; }
    setPref('bar', barOrder.filter((x) => (x === k ? e.target.checked : barIds().includes(x))));
    renderBar(); renderBarEditor();
  });
  barH.addEventListener('change', () => { setPref('barHidden', barH.checked); renderBar(); });
  barEl.querySelector('#mb-bd').addEventListener('click', closeOv);
  [barEl].forEach((o) => o.addEventListener('keydown', (e) => { if (e.key === 'Escape') closeOv(); }));

  // ---- Recording: the server records the MP4, the app saves it to ~/Movies/Pane --------------------------------------
  let recording = false, recT0 = 0, recTimer = 0;
  const titleEl = root.querySelector('#mb-top .title');
  function setRecUi(on) {
    recording = on; root.querySelector('#t-rec').classList.toggle('on', on); native('recState', { on });
    clearInterval(recTimer);
    if (on) { recT0 = Date.now(); const tick = () => { const s = Math.floor((Date.now() - recT0) / 1000);
      titleEl.textContent = '● ' + String(Math.floor(s / 60)).padStart(2, '0') + ':' + String(s % 60).padStart(2, '0'); }; tick(); recTimer = setInterval(tick, 500); }
    else titleEl.textContent = 'iPhone';
  }
  async function toggleRecord() {
    if (!recording) {
      try { const r = await fetch('/record/start', { method: 'POST' }); if (r.ok) setRecUi(true); } catch (e) {}
    } else { setRecUi(false); native('stopRecording'); }
  }
  fetch('/record', { cache: 'no-store' }).then((r) => r.json()).then((j) => { if (j && j.recording) setRecUi(true); }).catch(() => {});

  // ---- Scroll wheel / trackpad -> a finger drag. Natural direction; the finger lifts 90 ms after the last event, so
  // the trackpad's own inertia events keep one drag going and iOS adds its fling when the finger leaves the glass.
  let wh = null, wq = Promise.resolve();
  const wpost = (t, x, y) => { wq = wq.then(() => touch(t, x, y)).catch(() => {}); };
  const clampT = (v) => Math.max(2500, Math.min(63000, Math.round(v)));
  document.getElementById('c').addEventListener('wheel', (e) => {
    e.preventDefault(); if (e.ctrlKey || typeof window.touchCoords !== 'function') return;
    const k = (e.deltaMode === 1 ? 16 : 1) * 55, dx = -e.deltaX * k, dy = -e.deltaY * k, c = window.touchCoords(e);
    if (!wh) { wh = { x: c.x, y: c.y, t: 0 }; wpost('contact', wh.x, wh.y); }
    let nx = wh.x + dx, ny = wh.y + dy;
    if (nx < 2500 || nx > 63000 || ny < 2500 || ny > 63000) {       // ran out of glass: lift and set down again at the pointer
      wpost('release', wh.x, wh.y); wh.x = c.x; wh.y = c.y; wpost('contact', wh.x, wh.y); nx = wh.x + dx; ny = wh.y + dy; }
    wh.x = clampT(nx); wh.y = clampT(ny); wpost('contact', wh.x, wh.y);
    clearTimeout(wh.t); const h = wh; h.t = setTimeout(() => { wpost('release', h.x, h.y); if (wh === h) wh = null; }, 90);
  }, { passive: false });

  window.addEventListener('keydown', (e) => {
    if (!e.metaKey) return;
    const k = e.key;
    if (e.altKey || (e.shiftKey && k.toLowerCase() !== 's')) return;   // other combos are menu items
    if (k === '1') api.home(); else if (k === '2') api.switcher(); else if (k === '3') api.spotlight();
    else if (e.shiftKey && k.toLowerCase() === 's') api.shot();
    else if (k.toLowerCase() === 'u') native('unlock'); else if (k.toLowerCase() === 'l') api.lock(); else return;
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
