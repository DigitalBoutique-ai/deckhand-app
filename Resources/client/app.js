/* Deckhand tablet client.
   ES5 only: runs on iOS 9 Safari (iPad 2 / iPad mini 1). No fetch, arrow functions,
   let/const, template literals, classes, or promises. XMLHttpRequest + WebSocket only. */
(function () {
  'use strict';

  var doc = document;
  var root = doc.documentElement;

  var S = {
    token: null,
    config: null,
    state: {},
    page: null,
    stack: [],
    ws: null,
    wsOpen: false,
    retry: 0,
    rid: 0,
    pending: {},
    offset: 0,
    cols: 4,
    agents: [],
    output: {},
    weather: null,
    lists: null,
    crypto: null,
    usage: null,
    tileText: {},
    tiles: {},
    deviceName: ''
  };

  // ---------------------------------------------------------------- utils

  function $(id) { return doc.getElementById(id); }

  function el(tag, cls, text) {
    var e = doc.createElement(tag);
    if (cls) { e.className = cls; }
    if (text !== undefined && text !== null) { e.textContent = text; }
    return e;
  }

  function each(arr, fn) { for (var i = 0; i < arr.length; i++) { fn(arr[i], i); } }

  function hasClass(e, c) { return (' ' + e.className + ' ').indexOf(' ' + c + ' ') >= 0; }
  function setClass(e, c, on) {
    if (on && !hasClass(e, c)) { e.className = (e.className ? e.className + ' ' : '') + c; }
    if (!on && hasClass(e, c)) { e.className = (' ' + e.className + ' ').replace(' ' + c + ' ', ' ').replace(/^\s+|\s+$/g, ''); }
  }

  function now() { return Date.now() + S.offset; }

  // localStorage throws in old Safari private mode; fall back to a cookie.
  function storeSet(k, v) {
    try { window.localStorage.setItem(k, v); return; } catch (e) { /* fall through */ }
    doc.cookie = k + '=' + encodeURIComponent(v) + '; max-age=31536000; path=/; SameSite=Strict';
  }
  function storeGet(k) {
    var v = null;
    try { v = window.localStorage.getItem(k); } catch (e) { v = null; }
    if (v) { return v; }
    var parts = doc.cookie ? doc.cookie.split(';') : [];
    for (var i = 0; i < parts.length; i++) {
      var kv = parts[i].replace(/^\s+/, '').split('=');
      if (kv[0] === k) { return decodeURIComponent(kv.slice(1).join('=')); }
    }
    return null;
  }
  function storeDel(k) {
    try { window.localStorage.removeItem(k); } catch (e) { /* ignore */ }
    doc.cookie = k + '=; max-age=0; path=/';
  }

  function xhr(method, url, body, cb) {
    var r = new XMLHttpRequest();
    r.open(method, url, true);
    r.setRequestHeader('Content-Type', 'application/json');
    if (S.token) { r.setRequestHeader('X-Deckhand-Token', S.token); }
    r.onreadystatechange = function () {
      if (r.readyState !== 4) { return; }
      var data = null;
      try { data = JSON.parse(r.responseText); } catch (e) { data = null; }
      cb(r.status, data);
    };
    r.send(body ? JSON.stringify(body) : null);
  }

  /* '/?home=..&theme=..' with only the parameters worth keeping in the address. */
  function keptQuery() {
    var out = [], keys = ['home', 'theme'];
    for (var i = 0; i < keys.length; i++) {
      var v = query(keys[i]);
      if (v) { out.push(keys[i] + '=' + encodeURIComponent(v)); }
    }
    return out.length ? '/?' + out.join('&') : '/';
  }

  /* ?theme=phone loads the greyscale phone theme (the Android app injects the same file). */
  function applyTheme() {
    if (query('theme') !== 'phone' || $('dh-phone-link')) { return; }
    var l = doc.createElement('link');
    l.id = 'dh-phone-link'; l.rel = 'stylesheet'; l.href = '/phone.css';
    doc.getElementsByTagName('head')[0].appendChild(l);
  }

  /* Dark (default) or light, remembered on this device. */
  function setMode(mode) {
    var light = mode === 'light';
    doc.documentElement.setAttribute('data-theme', light ? 'light' : 'dark');
    $('mode').setAttribute('aria-checked', light ? 'true' : 'false');
    var meta = doc.querySelector('meta[name="theme-color"]');
    if (meta) { meta.setAttribute('content', light ? '#e4ebf3' : '#060b14'); }
    // The Android app paints the strip beside the camera cutout to match.
    if (window.DeckhandHost) { window.DeckhandHost.setMode(light ? 'light' : 'dark'); }
  }
  function toggleMode() {
    var next = doc.documentElement.getAttribute('data-theme') === 'light' ? 'dark' : 'light';
    storeSet('dh_mode', next);
    setMode(next);
  }

  function query(name) {
    var m = new RegExp('[?&]' + name + '=([^&#]*)').exec(window.location.search);
    return m ? decodeURIComponent(m[1].replace(/\+/g, ' ')) : null;
  }

  // ---------------------------------------------------------------- icons
  // 24x24 line icons standing in for SF Symbols (the client can't load the system font's symbols).

  var P = {
    'mic': '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21M8.5 21h7"/>',
    'mic.slash': '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21M8.5 21h7M4 4l16 16"/>',
    'speaker': '<path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z"/><path d="M15.5 9a4 4 0 0 1 0 6M18 6.5a7.5 7.5 0 0 1 0 11"/>',
    'speaker.slash': '<path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z"/><path d="M16 9.5l5 5M21 9.5l-5 5"/>',
    'cup': '<path d="M5 8h11v5a5 5 0 0 1-5 5h-1a5 5 0 0 1-5-5z"/><path d="M16 9.5h1.5a2.5 2.5 0 0 1 0 5H16M8 3.5c0 1.2 1 1.2 1 2.5M11.5 3.5c0 1.2 1 1.2 1 2.5M4 21h14"/>',
    'moon': '<path d="M19.5 14.5A8 8 0 0 1 9.5 4.5a8 8 0 1 0 10 10z"/>',
    'sun': '<circle cx="12" cy="12" r="4"/><path d="M12 2.5v2M12 19.5v2M2.5 12h2M19.5 12h2M5.3 5.3l1.4 1.4M17.3 17.3l1.4 1.4M5.3 18.7l1.4-1.4M17.3 6.7l1.4-1.4"/>',
    'lock': '<rect x="5" y="10.5" width="14" height="10" rx="2.5"/><path d="M8 10.5V7.5a4 4 0 0 1 8 0v3"/>',
    'viewfinder': '<path d="M4 9V6a2 2 0 0 1 2-2h3M15 4h3a2 2 0 0 1 2 2v3M20 15v3a2 2 0 0 1-2 2h-3M9 20H6a2 2 0 0 1-2-2v-3"/><circle cx="12" cy="12" r="3"/>',
    'playpause': '<path d="M3.5 6v12l8-6z"/><path d="M15 6v12M19.5 6v12"/>',
    'play': '<path d="M7 5v14l11-7z"/>',
    'pause': '<path d="M8 5v14M16 5v14"/>',
    'forward': '<path d="M3.5 6.5v11l7.5-5.5zM12 6.5v11l7.5-5.5z"/><path d="M21 6.5v11"/>',
    'backward': '<path d="M20.5 6.5v11L13 12zM12 6.5v11L4.5 12z"/><path d="M3 6.5v11"/>',
    'sparkles': '<path d="M10 3.5l1.6 4.4 4.4 1.6-4.4 1.6L10 15.5l-1.6-4.4L4 9.5l4.4-1.6zM17.5 13.5l.9 2.1 2.1.9-2.1.9-.9 2.1-.9-2.1-2.1-.9 2.1-.9z"/>',
    'folder': '<path d="M3.5 7a2 2 0 0 1 2-2h4l2 2.5h7a2 2 0 0 1 2 2V17a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z"/>',
    'terminal': '<rect x="3" y="4.5" width="18" height="15" rx="2.5"/><path d="M7 9.5l3 2.5-3 2.5M12.5 15h4.5"/>',
    'bolt': '<path d="M13 2.5L5 13.5h6l-1 8 8-11h-6z"/>',
    'clock': '<circle cx="12" cy="12" r="8.5"/><path d="M12 7v5l3.5 2"/>',
    'plus': '<path d="M12 5v14M5 12h14"/>',
    'back': '<path d="M14.5 5l-7 7 7 7"/>',
    'gauge': '<path d="M4.5 17a8 8 0 1 1 15 0"/><path d="M12 13l4-4"/><path d="M12 13h.01"/>',
    'list': '<path d="M9.5 6h10.5M9.5 12h10.5M9.5 18h10.5"/><path d="M4.5 6h.5M4.5 12h.5M4.5 18h.5"/>',
    'checklist': '<path d="M3.5 6.5l1.6 1.6 3-3.2M3.5 14l1.6 1.6 3-3.2"/><path d="M11 7h9M11 14.5h9M11 19.5h9"/>',
    'globe': '<circle cx="12" cy="12" r="8.5"/><path d="M3.5 12h17M12 3.5c2.5 2.5 3.5 5.5 3.5 8.5s-1 6-3.5 8.5c-2.5-2.5-3.5-5.5-3.5-8.5s1-6 3.5-8.5z"/>',
    'link': '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
    'app': '<rect x="4" y="4" width="16" height="16" rx="4.5"/>',
    'gear': '<circle cx="12" cy="12" r="3"/><path d="M12 3v2.5M12 18.5V21M3 12h2.5M18.5 12H21M5.6 5.6l1.8 1.8M16.6 16.6l1.8 1.8M5.6 18.4l1.8-1.8M16.6 7.4l1.8-1.8"/>',
    'bell': '<path d="M6 16.5V11a6 6 0 0 1 12 0v5.5l1.5 2h-15zM10 20.5a2 2 0 0 0 4 0"/>',
    'cloud': '<path d="M7 18.5a4.5 4.5 0 0 1-.6-9 6 6 0 0 1 11.5 1.6A3.8 3.8 0 0 1 17.5 18.5z"/>',
    'rain': '<path d="M7 15.5a4.5 4.5 0 0 1-.6-9 6 6 0 0 1 11.5 1.6 3.8 3.8 0 0 1-.4 7.4z"/><path d="M8.5 18l-1 2.5M12.5 18l-1 2.5M16.5 18l-1 2.5"/>',
    'snow': '<path d="M12 3v18M4.2 7.5l15.6 9M4.2 16.5l15.6-9"/>',
    'storm': '<path d="M7 14.5a4.5 4.5 0 0 1-.6-9 6 6 0 0 1 11.5 1.6 3.8 3.8 0 0 1-.4 7.4z"/><path d="M12.5 13l-2.5 4h3l-2 4"/>',
    'fog': '<path d="M4 9h16M6 13h12M4 17h16"/>',
    'check': '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
    'xmark': '<path d="M6 6l12 12M18 6L6 18"/>',
    'stop': '<rect x="6" y="6" width="12" height="12" rx="2"/>',
    'keyboard': '<rect x="2.5" y="6" width="19" height="12" rx="2.5"/><path d="M6 10h1M9.5 10h1M13 10h1M16.5 10h1M7.5 14h9"/>',
    'text': '<path d="M4 6a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H9.5L5 20.5V17H6a2 2 0 0 1-2-2z"/><path d="M8 9h8M8 12.5h5"/>',
    'house': '<path d="M4 11l8-6.5 8 6.5V19a1.5 1.5 0 0 1-1.5 1.5h-4v-6h-5v6h-4A1.5 1.5 0 0 1 4 19z"/>',
    'display': '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M9 20h6M12 16v4"/>',
    'power': '<path d="M12 3v8M7 6a7.5 7.5 0 1 0 10 0"/>',
    'star': '<path d="M12 3.5l2.6 5.4 5.9.8-4.3 4.1 1 5.9L12 17l-5.2 2.7 1-5.9-4.3-4.1 5.9-.8z"/>'
  };
  var ALIAS = {
    'mic.fill': 'mic', 'mic.slash.fill': 'mic.slash', 'speaker.wave.2': 'speaker', 'speaker.wave.3': 'speaker',
    'speaker.fill': 'speaker', 'speaker.slash.fill': 'speaker.slash', 'moon.fill': 'moon', 'sun.max': 'sun',
    'lock.fill': 'lock', 'camera.viewfinder': 'viewfinder', 'play.pause': 'playpause', 'play.pause.fill': 'playpause',
    'forward.fill': 'forward', 'backward.fill': 'backward', 'cup.and.saucer': 'cup', 'cup.and.saucer.fill': 'cup',
    'list.number': 'list', 'list.bullet': 'list', 'checklist.checked': 'checklist', 'folder.fill': 'folder', 'terminal.fill': 'terminal', 'bolt.fill': 'bolt', 'chevron.left': 'back',
    'gearshape': 'gear', 'bell.fill': 'bell', 'checkmark': 'check', 'stop.fill': 'stop', 'house.fill': 'house',
    'text.bubble': 'text', 'bubble.left': 'text', 'cloud.fill': 'cloud', 'cloud.rain': 'rain', 'star.fill': 'star',
    'display': 'display', 'power': 'power', 'link': 'link', 'globe': 'globe', 'sparkle': 'sparkles',
    'snowflake': 'snow', 'cloud.bolt': 'storm', 'cloud.fog': 'fog', 'cloud.sun': 'cloud', 'arrow.left': 'back',
    'square.grid.2x2': 'app', 'person': 'house', 'xmark.circle': 'xmark', 'checkmark.circle': 'check'
  };

  function svg(name) {
    var p = P[name] || P[ALIAS[name]] || P[(name || '').replace(/\.fill$/, '')] || P.app;
    return '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">' + p + '</svg>';
  }

  // ---------------------------------------------------------------- press handling

  var touchSeen = false;

  function bindPress(e, onTap) {
    var startX = 0, startY = 0, moved = false, active = false;
    function down(x, y) { startX = x; startY = y; moved = false; active = true; setClass(e, 'pressed', true); }
    function move(x, y) {
      if (!active) { return; }
      if (Math.abs(x - startX) > 12 || Math.abs(y - startY) > 12) { moved = true; setClass(e, 'pressed', false); }
    }
    function up() {
      if (!active) { return; }
      active = false;
      setClass(e, 'pressed', false);
      if (!moved) { onTap(); }
    }
    e.addEventListener('touchstart', function (ev) {
      touchSeen = true;
      var t = ev.touches[0];
      down(t.clientX, t.clientY);
    }, false);
    e.addEventListener('touchmove', function (ev) { var t = ev.touches[0]; move(t.clientX, t.clientY); }, false);
    e.addEventListener('touchend', function (ev) { ev.preventDefault(); up(); }, false);
    e.addEventListener('touchcancel', function () { active = false; setClass(e, 'pressed', false); }, false);
    e.addEventListener('mousedown', function (ev) { if (!touchSeen) { down(ev.clientX, ev.clientY); } }, false);
    e.addEventListener('mousemove', function (ev) { if (!touchSeen) { move(ev.clientX, ev.clientY); } }, false);
    e.addEventListener('mouseup', function () { if (!touchSeen) { up(); } }, false);
    e.addEventListener('mouseleave', function () { if (!touchSeen && active) { active = false; setClass(e, 'pressed', false); } }, false);
  }

  function bindSlider(e, onChange) {
    var dragging = false, lastSent = 0, timer = null, pendingVal = null;
    function valueAt(x) {
      var r = e.getBoundingClientRect();
      var v = (x - r.left) / r.width;
      return v < 0 ? 0 : (v > 1 ? 1 : v);
    }
    function emit(v, final) {
      pendingVal = v;
      var t = Date.now();
      if (final || t - lastSent > 90) {
        lastSent = t; onChange(v); pendingVal = null;
        if (timer) { clearTimeout(timer); timer = null; }
      } else if (!timer) {
        timer = setTimeout(function () { timer = null; if (pendingVal !== null) { lastSent = Date.now(); onChange(pendingVal); pendingVal = null; } }, 90);
      }
    }
    e.addEventListener('touchstart', function (ev) { touchSeen = true; dragging = true; setClass(e, 'pressed', true); emit(valueAt(ev.touches[0].clientX), false); }, false);
    e.addEventListener('touchmove', function (ev) { ev.preventDefault(); if (dragging) { emit(valueAt(ev.touches[0].clientX), false); } }, false);
    e.addEventListener('touchend', function (ev) {
      ev.preventDefault(); dragging = false; setClass(e, 'pressed', false);
      if (pendingVal !== null) { emit(pendingVal, true); }
    }, false);
    e.addEventListener('mousedown', function (ev) { if (touchSeen) { return; } dragging = true; emit(valueAt(ev.clientX), false); }, false);
    doc.addEventListener('mousemove', function (ev) { if (dragging && !touchSeen) { emit(valueAt(ev.clientX), false); } }, false);
    doc.addEventListener('mouseup', function (ev) { if (dragging && !touchSeen) { dragging = false; emit(valueAt(ev.clientX), true); } }, false);
  }

  // ---------------------------------------------------------------- toast

  var toastTimer = null;
  function toast(text, isErr) {
    var t = $('toast');
    t.textContent = text;
    setClass(t, 'err', !!isErr);
    setClass(t, 'show', true);
    if (toastTimer) { clearTimeout(toastTimer); }
    toastTimer = setTimeout(function () { setClass(t, 'show', false); }, isErr ? 2600 : 1700);
  }

  // ---------------------------------------------------------------- websocket

  function send(msg, cb) {
    if (!S.ws || !S.wsOpen) { toast('Not connected to your Mac', true); if (cb) { cb({ ok: false }); } return; }
    S.rid += 1;
    msg.rid = S.rid;
    if (cb) { S.pending[S.rid] = cb; }
    S.ws.send(JSON.stringify(msg));
  }

  function connect() {
    if (!S.token) { return; }
    var proto = window.location.protocol === 'https:' ? 'wss://' : 'ws://';
    var ws;
    try { ws = new WebSocket(proto + window.location.host + '/ws?token=' + encodeURIComponent(S.token)); }
    catch (e) { scheduleReconnect(); return; }
    S.ws = ws;
    var opened = false;
    ws.onopen = function () { opened = true; S.wsOpen = true; S.retry = 0; setConn('ok'); };
    ws.onmessage = function (ev) {
      var m = null;
      try { m = JSON.parse(ev.data); } catch (e) { return; }
      onMessage(m);
    };
    ws.onclose = function () {
      S.wsOpen = false;
      if (S.ws !== ws) { return; }
      S.ws = null;
      setConn('bad');
      if (!opened) {
        // The socket can't tell us why it failed; ask over HTTP whether the token still works.
        xhr('GET', '/api/ping', null, function (status) {
          if (status === 401) { unpair('This device was unpaired. Enter a new PIN to pair it again.'); } else { scheduleReconnect(); }
        });
      } else {
        scheduleReconnect();
      }
    };
    ws.onerror = function () { /* onclose follows */ };
  }

  function scheduleReconnect() {
    S.retry = Math.min(S.retry + 1, 6);
    setTimeout(connect, 400 * S.retry * S.retry);
  }

  function setConn(c) {
    var d = $('conn');
    d.className = c;
  }

  function onMessage(m) {
    if (m.t === 'hello') {
      S.offset = m.now ? (m.now - Date.now()) : 0;
      S.deviceName = m.device || '';
      $('dev').textContent = S.deviceName;
      applyConfig(m.config);
      S.state = m.state || {};
      if (m.weather) { S.weather = m.weather; }
      if (m.lists) { S.lists = m.lists; }
      if (m.crypto) { S.crypto = m.crypto; }
      if (m.usage) { S.usage = m.usage; }
      if (m.tiles) { S.tileText = m.tiles; }
      if (m.agents) { S.agents = m.agents; }
      render();
      sendView();
    } else if (m.t === 'config') {
      applyConfig(m.config);
      render();
    } else if (m.t === 'state') {
      for (var k in m.state) { if (m.state.hasOwnProperty(k)) { S.state[k] = m.state[k]; } }
      updateStates();
    } else if (m.t === 'result') {
      var cb = S.pending[m.rid];
      delete S.pending[m.rid];
      if (m.toast) { toast(m.toast, !m.ok); }
      if (cb) { cb(m); }
    } else if (m.t === 'time') {
      S.offset = m.now - Date.now();
    } else if (m.t === 'weather') {
      S.weather = m.data; updateLive();
    } else if (m.t === 'lists') {
      S.lists = m.data; updateLive();
    } else if (m.t === 'crypto') {
      S.crypto = m.data; updateLive();
    } else if (m.t === 'usage') {
      S.usage = m.data;
      var cp = currentPage();
      if (cp && cp.kind === 'dash' && accountKey() !== S.dashAccts) { render(); } else { updateLive(); }
      paintDetail();
    } else if (m.t === 'tile') {
      S.tileText[m.id] = m.text; updateLive();
    } else if (m.t === 'agents') {
      S.agents = m.agents || [];
      if (currentPage() && currentPage().kind === 'agents') { render(); } else { updateLive(); }
    } else if (m.t === 'output') {
      S.output[m.pane] = m.lines;
      var pre = doc.getElementById('out-' + m.pane);
      if (pre) { pre.textContent = (m.lines || []).join('\n'); pre.scrollTop = pre.scrollHeight; }
    } else if (m.t === 'revoked') {
      unpair('This device was unpaired on the Mac. Enter a new PIN to pair it again.');
    } else if (m.t === 'toast') {
      toast(m.text, !!m.err);
    }
  }

  function applyConfig(c) {
    S.config = c;
    if (!S.page || !findPage(S.page)) { S.page = homeId(); S.stack = []; }
    var bg = $('bg');
    if (c.wallpaper) {
      setClass(bg, 'has-photo', true);
      bg.querySelector('.photo').style.backgroundImage = 'url(/wallpaper?token=' + encodeURIComponent(S.token) + '&v=' + Date.now() + ')';
    } else {
      setClass(bg, 'has-photo', false);
    }
  }

  function findPage(id) {
    if (!S.config) { return null; }
    for (var i = 0; i < S.config.pages.length; i++) { if (S.config.pages[i].id === id) { return S.config.pages[i]; } }
    return null;
  }
  function currentPage() { return findPage(S.page); }

  /* Home page: ?home=<page id> when that page exists (the Android app opens the phone page),
     otherwise the first page. */
  function homeId() {
    var h = query('home');
    if (h && findPage(h)) { return h; }
    return S.config && S.config.pages.length ? S.config.pages[0].id : null;
  }

  function sendView() {
    if (S.ws && S.wsOpen) { S.ws.send(JSON.stringify({ t: 'view', page: S.page })); }
  }

  function go(pageId) {
    if (!findPage(pageId)) { toast('That page is gone. It may have been removed on the Mac.', true); return; }
    S.stack.push(S.page);
    S.page = pageId;
    window.scrollTo(0, 0);
    render();
    sendView();
  }
  function back() {
    S.page = S.stack.length ? S.stack.pop() : homeId();
    window.scrollTo(0, 0);
    render();
    sendView();
  }

  // ---------------------------------------------------------------- layout

  function columns() {
    var w = window.innerWidth, h = window.innerHeight;
    if (w < 600) { return 3; }
    return w > h ? 6 : 4;
  }

  function sizeOf(s) {
    if (s === '3x3') { return [3, 3]; }
    if (s === '3x2') { return [3, 2]; }
    if (s === '2x2') { return [2, 2]; }
    if (s === '2x1') { return [2, 1]; }
    return [1, 1];
  }

  /* First-fit packing onto a grid. CSS grid isn't available on iOS 9, so tiles are
     absolutely positioned from this layout. */
  function pack(items, cols) {
    var rows = [];
    function free(r, c) { return !(rows[r] && rows[r][c]); }
    function take(r, c) { if (!rows[r]) { rows[r] = []; } rows[r][c] = true; }
    var out = [];
    each(items, function (it) {
      var w = Math.min(it.w, cols), h = it.h;
      var placed = false;
      for (var r = 0; !placed; r++) {
        for (var c = 0; c + w <= cols && !placed; c++) {
          var ok = true;
          for (var dr = 0; dr < h && ok; dr++) { for (var dc = 0; dc < w && ok; dc++) { if (!free(r + dr, c + dc)) { ok = false; } } }
          if (ok) {
            for (dr = 0; dr < h; dr++) { for (dc = 0; dc < w; dc++) { take(r + dr, c + dc); } }
            out.push({ r: r, c: c, w: w, h: h });
            placed = true;
          }
        }
      }
    });
    return { pos: out, rows: rows.length };
  }

  // ---------------------------------------------------------------- render

  function render() {
    if (!S.config) { return; }
    var page = currentPage();
    if (!page) { return; }
    $('title').textContent = page.title;
    var grid = $('grid');
    grid.innerHTML = '';
    S.tiles = {};
    S.cols = columns();
    var cols = S.cols;
    var isRoot = page.id === homeId();
    if (page.kind === 'dash') { renderDash(page, grid); return; }

    var items = [];
    if (!isRoot) { items.push({ w: 1, h: 1, make: makeBack }); }
    var buttonItems = [];
    var tickerBtn = null, topTickerBtn = null;
    each(page.buttons, function (b) {
      if (b.kind === 'ticker' && b.position === 'top') { topTickerBtn = b; return; }
      if (b.kind === 'ticker') { tickerBtn = b; return; }
      var sz = sizeOf(b.size);
      buttonItems.push({ w: sz[0], h: sz[1], b: b, make: function () { return makeTile(b); } });
    });
    var cardsFirst = page.kind === 'agents' && page.agentsFirst;
    if (!cardsFirst) { each(buttonItems, function (it) { items.push(it); }); }
    var emptyMsg = null;
    // Agents-first pages (the phones) show two big cards per row in landscape; scroll for more.
    var twoUp = cardsFirst && window.innerWidth > window.innerHeight;
    var cw = cols === 3 ? 3 : (twoUp ? cols / 2 : 2);
    var ch = twoUp ? 3 : 2;
    if (page.kind === 'agents') {
      if (!S.agents.length) {
        emptyMsg = S.state.tmux === false
          ? ['tmux isn\'t running', 'Start a Claude Code or Codex session in tmux, or tap New Session, and it shows up here.']
          : ['No agents running', 'Start a Claude Code or Codex session in tmux and it shows up here.'];
      }
      each(S.agents, function (a) {
        items.push({ w: cw, h: ch, make: function () { return makeCard(a); } });
      });
    }
    if (cardsFirst) { each(buttonItems, function (it) { items.push(it); }); }

    var pad = 0;
    var gap = cols === 3 ? 10 : 14;
    var width = grid.clientWidth || (window.innerWidth - 32);
    var unit = Math.floor((width - pad * 2 - gap * (cols - 1)) / cols);
    var lay = pack(items, cols);
    // Two-up phone cards: shrink each card row to fit the screen above the ticker, so a card's
    // buttons are never hidden behind the bar. Later rows move up by what the card rows gave back.
    var cut = 0, cardRows = 0;
    if (twoUp && S.agents.length) {
      var full = ch * unit + (ch - 1) * gap;
      var top0 = grid.getBoundingClientRect().top + (window.pageYOffset || 0);
      var avail = window.innerHeight - top0 - (tickerBtn ? 56 : 12) - gap;
      if (avail > 160 && avail < full) { cut = full - avail; }
      cardRows = Math.ceil(S.agents.length / 2);
    }
    function shift(r) { return cut ? Math.min(Math.floor(r / ch), cardRows) * cut : 0; }
    each(items, function (it, i) {
      var p = lay.pos[i];
      var t = it.make();
      var isCard = cut && it.w === cw && it.h === ch && p.r < cardRows * ch;
      t.style.left = (pad + p.c * (unit + gap)) + 'px';
      t.style.top = (p.r * (unit + gap) - shift(p.r)) + 'px';
      t.style.width = (p.w * unit + (p.w - 1) * gap) + 'px';
      t.style.height = (p.h * unit + (p.h - 1) * gap - (isCard ? cut : 0)) + 'px';
      grid.appendChild(t);
    });
    var h = lay.rows * (unit + gap) - cardRows * cut;
    if (emptyMsg) {
      var e = el('div', 'empty glass');
      e.innerHTML = '<b></b><span></span>';
      e.firstChild.textContent = emptyMsg[0];
      e.lastChild.textContent = emptyMsg[1];
      e.style.top = h + 'px';
      grid.appendChild(e);
      h += 140;
    }
    grid.style.height = h + 'px';
    setTicker(tickerBtn);
    setTopTicker(topTickerBtn);
    updateStates();
    updateLive();
  }

  /* Dashboard page (kind "dash", for a landscape phone): one row of compact account tiles across
     the full width, then a slim row with the token totals and the clock. Sized to the space
     between the two tickers, so nothing scrolls. */
  function renderDash(page, grid) {
    var accts = [], rest = [], tickerBtn = null, topTickerBtn = null;
    each(page.buttons, function (b) {
      if (b.kind === 'ticker' && b.position === 'top') { topTickerBtn = b; return; }
      if (b.kind === 'ticker') { tickerBtn = b; return; }
      if (b.kind === 'usage' && b.account !== 'tokens') { accts.push(b); } else { rest.push(b); }
    });
    // No account tiles listed on the page: one per account the Mac shows (Settings › Accounts).
    if (!accts.length && S.usage) {
      each(S.usage.accounts || [], function (a) {
        accts.push({ id: 'acct-' + a.id, kind: 'usage', account: a.id, label: a.label });
      });
    }
    S.dashAccts = accountKey();
    // Tickers first: their classes set the page padding the measurements below depend on.
    setTicker(tickerBtn);
    setTopTicker(topTickerBtn);
    var gap = 10;
    var width = grid.clientWidth || (window.innerWidth - 32);
    var top0 = grid.getBoundingClientRect().top;
    var avail = Math.max(220, window.innerHeight - top0 - (tickerBtn ? 58 : 12));
    var h1 = Math.floor((avail - gap) * 0.62), h2 = avail - gap - h1;
    function place(t, x, y, w, h) {
      setClass(t, 'compact', true);
      t.style.left = Math.round(x) + 'px'; t.style.top = Math.round(y) + 'px';
      t.style.width = Math.floor(w) + 'px'; t.style.height = Math.floor(h) + 'px';
      grid.appendChild(t);
    }
    var n = Math.max(1, accts.length), w1 = (width - gap * (n - 1)) / n;
    each(accts, function (b, i) {
      var t = makeUsage(b);
      S.tiles[b.id].compact = true;
      setClass(t, 'tappable', true);
      bindPress(t, function () { openDetail(b.account); });
      place(t, i * (w1 + gap), 0, w1, h1);
    });
    S.dashLeft = grid.getBoundingClientRect().left;
    var flex = null, fixed = [];
    each(rest, function (b) { if (b.kind === 'usage' && !flex) { flex = b; } else { fixed.push(b); } });
    var fw = Math.floor(width * 0.24), x = 0, y = h1 + gap;
    if (flex) {
      var fwide = width - fixed.length * (fw + gap);
      var tt = makeUsage(flex);
      S.tiles[flex.id].compact = true;
      place(tt, 0, y, fwide, h2);
      x = fwide + gap;
    }
    each(fixed, function (b) {
      var t = makeTile(b);
      if (S.tiles[b.id]) { S.tiles[b.id].compact = true; }
      place(t, x, y, flex ? fw : (width - gap * (fixed.length - 1)) / fixed.length, h2);
      x += (flex ? fw : (width - gap * (fixed.length - 1)) / fixed.length) + gap;
    });
    grid.style.height = (h1 + gap + h2) + 'px';
    updateStates();
    updateLive();
    if (S.detailId) { paintDetail(); }
    // The Android WebView can settle its size (system bars, cutout inset) without a resize event,
    // so look again shortly after and lay the page out again if the window changed.
    var size = window.innerWidth + 'x' + window.innerHeight + 'x' + grid.clientWidth;
    each([400, 1200, 3000], function (ms) {
      setTimeout(function () {
        var p = currentPage();
        if (p && p.kind === 'dash' && window.innerWidth + 'x' + window.innerHeight + 'x' + grid.clientWidth !== size) { render(); }
      }, ms);
    });
  }

  /* ---------- Account detail page (tap an account tile; Back returns) ---------- */
  function openDetail(id) {
    S.detailId = id;
    paintDetail();
  }
  function closeDetail() {
    S.detailId = null;
    var d = document.getElementById('acct-detail');
    if (d) { d.parentNode.removeChild(d); }
  }
  function ctxLevel(p) { return p >= 75 ? 'red' : (p >= 60 ? 'amber' : 'green'); }
  function idleText(sec) {
    if (sec < 60) { return 'idle <1m'; }
    if (sec < 3600) { return 'idle ' + Math.floor(sec / 60) + 'm'; }
    if (sec < 86400) { return 'idle ' + Math.floor(sec / 3600) + 'h ' + Math.floor((sec % 3600) / 60) + 'm'; }
    return 'idle ' + Math.floor(sec / 86400) + 'd';
  }
  function sessionRow(x) {
    var r = el('div', 'ad-sess ' + x.status);
    var a = el('div', 'ad-where');
    a.appendChild(el('span', 'ad-mach', x.machine));
    a.appendChild(el('span', 'ad-proj', x.project));
    r.appendChild(a);
    r.appendChild(el('div', 'ad-model', x.model));
    var c = el('div', 'ad-ctx');
    if (x.pct === null || x.pct === undefined) {
      c.appendChild(el('div', 'ad-ctx-text dim', 'no turn yet'));
    } else {
      var lv = ctxLevel(x.pct);
      var tr = el('div', 'uc-track');
      var f = el('div', 'uc-fill ' + lv);
      f.style.width = Math.min(100, Math.max(1, x.pct)) + '%';
      tr.appendChild(f);
      var mk1 = el('div', 'ad-mark'); mk1.style.left = '60%'; tr.appendChild(mk1);
      var mk2 = el('div', 'ad-mark'); mk2.style.left = '75%'; tr.appendChild(mk2);
      c.appendChild(tr);
      var win = x.window >= 1e6 && x.window % 1e6 === 0 ? (x.window / 1e6) + 'M' : tokText(x.window);
      c.appendChild(el('div', 'ad-ctx-text ' + lv, Math.round(x.pct) + '%  ' + tokText(x.used) + ' / ' + win));
    }
    r.appendChild(c);
    var st = x.status === 'idle' ? idleText(x.idle || 0) : (x.status === 'waiting' ? 'at prompt' : 'working');
    r.appendChild(el('div', 'ad-status ' + x.status, st));
    return r;
  }
  function paintDetail() {
    if (!S.detailId) { return; }
    var acct = null, det = S.usage && S.usage.details ? S.usage.details[S.detailId] : null;
    each((S.usage && S.usage.accounts) || [], function (a) { if (a.id === S.detailId) { acct = a; } });
    var box = document.getElementById('acct-detail');
    if (!box) {
      box = el('div', 'glass');
      box.id = 'acct-detail';
      document.body.appendChild(box);
    }
    var topPad = document.documentElement.className.indexOf('has-ticker-top') >= 0 ? 62 : 12;
    box.style.top = topPad + 'px';
    box.style.left = Math.max(12, S.dashLeft || 12) + 'px';
    box.innerHTML = '';
    var head = el('div', 'ad-head');
    var bk = el('div', 'ad-back', '‹ Back');
    bindPress(bk, closeDetail);
    head.appendChild(bk);
    head.appendChild(el('div', 'ad-title', acct ? acct.label : S.detailId));
    var sub = [];
    if (acct && acct.who) { sub.push(acct.who); }
    if (acct && acct.via === 'studio') { sub.push('via Studio'); }
    if (acct && acct.signedOut) { sub.push(acct.expired ? 'login expired' : 'signed out'); }
    if (acct && acct.updated) { sub.push('checked ' + agoText(acct.updated)); }
    head.appendChild(el('div', 'ad-sub', sub.join(' · ')));
    box.appendChild(head);

    var body = el('div', 'ad-body');
    var left = el('div', 'ad-left');
    left.appendChild(el('div', 'ad-h', 'Usage'));
    if (acct && !acct.missing && !acct.dup) {
      left.appendChild(fiveRow(acct));
      left.appendChild(compactBar('Weekly', acct.week));
    } else {
      left.appendChild(el('div', 'uc-empty', acct && acct.dup ? 'Same login as ' + acct.dup : 'Not signed in yet'));
    }
    var td = det && det.today;
    left.appendChild(el('div', 'ad-h', 'Today'));
    if (td) {
      left.appendChild(el('div', 'ad-total', tokText(td.total)));
      var g = el('div', 'ad-grid');
      each([['Input', td.input, 'n'], ['Cache read', td.cache_read, 'w'], ['Output', td.output, 'n'], ['Cache write', td.cache_write, 'w']], function (k) {
        var c = el('div', 'ad-kv ' + k[2]);
        c.appendChild(el('span', 'ad-k', k[0]));
        c.appendChild(el('span', 'ad-v', tokText(k[1])));
        g.appendChild(c);
      });
      left.appendChild(g);
      left.appendChild(el('div', 'ad-rate', tokText(td.per_min) + '/min · last 15 min'));
    }
    body.appendChild(left);

    var right = el('div', 'ad-right');
    var list = (det && det.sessions) || [];
    var counts = { working: 0, waiting: 0, idle: 0 };
    each(list, function (x) { counts[x.status] = (counts[x.status] || 0) + 1; });
    var hdr = el('div', 'ad-h');
    hdr.appendChild(document.createTextNode('Live sessions · ' + list.length));
    var sumBits = [];
    if (counts.working) { sumBits.push(counts.working + ' working'); }
    if (counts.waiting) { sumBits.push(counts.waiting + ' waiting'); }
    if (counts.idle) { sumBits.push(counts.idle + ' idle'); }
    hdr.appendChild(el('span', 'ad-hsum', sumBits.join(' · ')));
    right.appendChild(hdr);
    var rows = el('div', 'ad-rows');
    right.appendChild(rows);
    body.appendChild(right);
    box.appendChild(body);
    if (!list.length) { rows.appendChild(el('div', 'uc-empty', 'No live sessions on the laptop or the Studio')); }
    // Only as many rows as fit; the rest is summarised (no scrolling).
    var room = rows.clientHeight || 300, used = 0, shown = 0;
    for (var i = 0; i < list.length; i++) {
      var r = sessionRow(list[i]);
      rows.appendChild(r);
      used += r.offsetHeight + 6;
      if (used > room - 30 && i < list.length - 1) {
        rows.removeChild(r);
        break;
      }
      shown++;
    }
    if (shown < list.length) {
      var rc = { waiting: 0, working: 0, idle: 0 }, bits = [];
      each(list.slice(shown), function (x) { rc[x.status] = (rc[x.status] || 0) + 1; });
      if (rc.waiting) { bits.push(rc.waiting + ' at prompt'); }
      if (rc.working) { bits.push(rc.working + ' working'); }
      if (rc.idle) { bits.push(rc.idle + ' idle'); }
      rows.appendChild(el('div', 'ad-more', 'Not shown: ' + bits.join(' · ')));
    }
    var foot = [];
    if (det && det.updated) { foot.push('sessions ' + agoText(det.updated)); }
    if (det && det.note) { foot.push(det.note); }
    box.appendChild(el('div', 'ad-foot', foot.join(' · ')));
  }

  /* Which account tiles a dash page has: re-render when this changes. */
  function accountKey() {
    var k = [];
    each((S.usage && S.usage.accounts) || [], function (a) { k.push(a.id + ':' + a.label); });
    return k.join('|');
  }

  function tileBase(cls) {
    var t = el('div', 'tile glass ' + (cls || ''));
    var inner = el('div', 'inner');
    t.appendChild(inner);
    return t;
  }

  function iconEl(name) {
    var i = el('div', 'icon');
    i.innerHTML = svg(name);
    return i;
  }

  function makeBack() {
    var t = tileBase('back');
    var inner = t.firstChild;
    inner.appendChild(iconEl('back'));
    inner.appendChild(el('div', 'label', 'Back'));
    bindPress(t, back);
    return t;
  }

  function makeTile(b) {
    var kind = b.kind;
    if (kind === 'clock') { return makeClock(b); }
    if (kind === 'weather') { return makeWeather(b); }
    if (kind === 'slider') { return makeSlider(b); }
    if (kind === 'command') { return makeCommand(b); }
    if (kind === 'agents-summary') { return makeSummary(b); }
    if (kind === 'list') { return makeList(b); }
    if (kind === 'usage') { return makeUsage(b); }

    var t = tileBase(kind === 'page' ? 'folder' : '');
    var inner = t.firstChild;
    inner.appendChild(iconEl(b.icon || (kind === 'page' ? 'folder' : (kind === 'agents-new' ? 'plus' : 'app'))));
    var lab = el('div');
    lab.appendChild(el('div', 'label', b.label));
    inner.appendChild(lab);
    if (b.disabled) { setClass(t, 'disabled', true); }
    S.tiles[b.id] = { el: t, b: b, icon: inner.firstChild };
    bindPress(t, function () { press(b); });
    return t;
  }

  function press(b) {
    if (b.disabled) { toast(b.disabled, true); return; }
    if (b.kind === 'page') { go(b.page); return; }
    if (b.kind === 'agents-new') { openNewSession(); return; }
    send({ t: 'press', id: b.id });
  }

  function makeClock(b) {
    var t = tileBase('clock');
    var inner = t.firstChild;
    var top = el('div');
    var time = el('span', 'time');
    var ampm = el('span', 'ampm');
    top.appendChild(time); top.appendChild(ampm);
    var date = el('div', 'date');
    inner.appendChild(top); inner.appendChild(date);
    S.tiles[b.id] = { el: t, b: b, time: time, ampm: ampm, date: date };
    paintClock(S.tiles[b.id]);
    return t;
  }

  var DAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
  var MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

  function paintClock(x) {
    var d = new Date(now());
    var h = d.getHours(), m = d.getMinutes();
    var h12 = h % 12 === 0 ? 12 : h % 12;
    x.time.textContent = h12 + ':' + (m < 10 ? '0' : '') + m;
    x.ampm.textContent = h < 12 ? 'AM' : 'PM';
    x.date.textContent = DAYS[d.getDay()] + ', ' + MONTHS[d.getMonth()] + ' ' + d.getDate();
  }

  function makeWeather(b) {
    var t = tileBase('weather');
    var inner = t.firstChild;
    var row = el('div', 'row');
    var temp = el('div', 'temp', '--');
    var icon = el('div', 'wicon');
    var meta = el('div', 'meta');
    row.appendChild(temp); row.appendChild(icon); row.appendChild(meta);
    var rain = el('div', 'rain');
    inner.appendChild(row); inner.appendChild(rain);
    S.tiles[b.id] = { el: t, b: b, temp: temp, icon: icon, meta: meta, rain: rain };
    return t;
  }

  function paintWeather(x) {
    var w = S.weather;
    if (!w) { x.meta.textContent = 'Loading weather…'; return; }
    if (w.error) { x.meta.textContent = w.error; return; }
    x.temp.textContent = Math.round(w.temp) + '°';
    x.icon.innerHTML = svg(w.icon || 'cloud');
    x.meta.innerHTML = '';
    x.meta.appendChild(el('div', null, w.condition || ''));
    x.meta.appendChild(el('div', null, 'H ' + Math.round(w.high) + '°  L ' + Math.round(w.low) + '°'));
    x.rain.innerHTML = '';
    each(w.rain || [], function (p) {
      var bar = el('i');
      bar.style.height = Math.max(2, Math.round(22 * p / 100)) + 'px';
      bar.style.opacity = p > 0 ? '1' : '0.3';
      x.rain.appendChild(bar);
    });
  }

  function makeSlider(b) {
    var t = tileBase('slider');
    var track = el('div', 'track');
    t.insertBefore(track, t.firstChild);
    var inner = t.lastChild;
    var top = el('div', 'row');
    top.appendChild(iconEl(b.icon || 'speaker'));
    inner.appendChild(top);
    var bottom = el('div');
    var val = el('div', 'value', '--');
    bottom.appendChild(val);
    bottom.appendChild(el('div', 'label', b.label));
    inner.appendChild(bottom);
    S.tiles[b.id] = { el: t, b: b, track: track, value: val };
    bindSlider(t, function (v) {
      S.state[b.stateKey || 'volume'] = v;
      paintSlider(S.tiles[b.id]);
      if (S.ws && S.wsOpen) { S.rid += 1; S.ws.send(JSON.stringify({ t: 'set', id: b.id, value: v, rid: S.rid })); }
    });
    return t;
  }

  function paintSlider(x) {
    var v = S.state[x.b.stateKey || 'volume'];
    if (typeof v !== 'number') { x.value.textContent = '--'; x.track.style.width = '0'; return; }
    x.value.textContent = Math.round(v * 100) + '%';
    x.track.style.width = Math.round(v * 100) + '%';
    setClass(x.el, 'on', !!S.state.muted && x.b.builtin === 'volume.set');
  }

  function makeCommand(b) {
    var t = tileBase('command');
    var inner = t.firstChild;
    inner.appendChild(el('div', 'sub', b.label));
    var out = el('div', 'out', b.disabled ? 'Turned off' : '…');
    inner.appendChild(out);
    if (b.disabled) { setClass(t, 'disabled', true); }
    S.tiles[b.id] = { el: t, b: b, out: out };
    bindPress(t, function () {
      if (b.disabled) { toast(b.disabled, true); return; }
      send({ t: 'press', id: b.id });
    });
    return t;
  }

  function summaryText() {
    var working = 0, needs = 0, idle = 0;
    each(S.agents, function (a) {
      if (a.state === 'working') { working++; } else if (a.state === 'needs') { needs++; } else { idle++; }
    });
    if (!S.agents.length) { return { text: 'No agents running', needs: 0 }; }
    var parts = [];
    if (working) { parts.push(working + ' working'); }
    if (needs) { parts.push(needs + ' needs you'); }
    if (idle && !parts.length) { parts.push(idle + ' idle'); } else if (idle) { parts.push(idle + ' idle'); }
    return { text: parts.join(' · '), needs: needs };
  }

  /* Work list tile: project priorities or open action items, pushed by the Mac (D17). */
  function makeList(b) {
    var t = tileBase('wl');
    var inner = t.firstChild;
    var head = el('div', 'wl-head');
    head.appendChild(iconEl(b.icon || (b.source === 'actions' ? 'checklist' : 'list')));
    head.appendChild(el('div', 'label', b.label));
    inner.appendChild(head);
    var rows = el('div', 'wl-rows');
    inner.appendChild(rows);
    S.tiles[b.id] = { el: t, b: b, rows: rows };
    return t;
  }

  /* Claude Code usage tile: one account's 5-hour and weekly limits (D21). */
  function makeUsage(b) {
    var t = tileBase('us');
    var inner = t.firstChild;
    var head = el('div', 'wl-head');
    head.appendChild(iconEl(b.icon || 'gauge'));
    head.appendChild(el('div', 'label', b.label));
    inner.appendChild(head);
    var body = el('div', 'us-body');
    inner.appendChild(body);
    S.tiles[b.id] = { el: t, b: b, body: body };
    return t;
  }

  function untilText(ms) {
    var s = Math.max(0, (ms - Date.now()) / 1000);
    if (s < 3600) { return Math.ceil(s / 60) + 'm'; }
    if (s < 86400) { var h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60); return h + 'h ' + (m < 10 ? '0' : '') + m + 'm'; }
    var d = Math.floor(s / 86400); return d + 'd ' + Math.floor((s % 86400) / 3600) + 'h';
  }

  function agoText(ms) {
    var s = Math.max(0, (Date.now() - ms) / 1000);
    if (s < 90) { return 'live'; }
    if (s < 3600) { return Math.round(s / 60) + 'm ago'; }
    if (s < 86400) { return Math.round(s / 3600) + 'h ago'; }
    return Math.round(s / 86400) + 'd ago';
  }

  function usageBar(name, w) {
    var row = el('div', 'us-row');
    var top = el('div', 'us-top');
    top.appendChild(el('span', 'us-name', name));
    if (!w) {
      top.appendChild(el('span', 'us-pct dim', '—'));
      row.appendChild(top);
      return row;
    }
    var pct = Math.round(w.pct);
    top.appendChild(el('span', 'us-pct' + (pct >= 90 ? ' hot' : ''), pct + '%'));
    row.appendChild(top);
    var track = el('div', 'us-track');
    var fill = el('div', 'us-fill' + (pct >= 90 ? ' hot' : ''));
    fill.style.width = Math.min(100, Math.max(0, pct)) + '%';
    track.appendChild(fill);
    row.appendChild(track);
    row.appendChild(el('div', 'us-reset', w.reset ? 'Reset since last reading' : (w.resets ? 'Resets in ' + untilText(w.resets) : '')));
    return row;
  }

  /* Token counts: 950, 12.3k, 4.56M, 1.23B. */
  function tokText(n) {
    var v = Math.max(0, Number(n) || 0);
    function f(x, u) { return (x >= 100 ? x.toFixed(0) : x >= 10 ? x.toFixed(1) : x.toFixed(2)) + u; }
    if (v >= 1e9) { return f(v / 1e9, 'B'); }
    if (v >= 1e6) { return f(v / 1e6, 'M'); }
    if (v >= 1e3) { return f(v / 1e3, 'k'); }
    return String(Math.round(v));
  }

  function groupText(n) {
    var s = String(Math.round(Math.max(0, Number(n) || 0))), out = '';
    while (s.length > 3) { out = ',' + s.slice(-3) + out; s = s.slice(0, -3); }
    return s + out;
  }

  /* Two-part bar: a's share of a + b, with both labels and counts above it. */
  function splitBar(aName, a, bName, b) {
    var row = el('div', 'us-row');
    var top = el('div', 'us-top');
    top.appendChild(el('span', 'us-name', aName + ' ' + tokText(a)));
    top.appendChild(el('span', 'us-name', bName + ' ' + tokText(b)));
    row.appendChild(top);
    var track = el('div', 'us-track');
    var fill = el('div', 'us-fill');
    var sum = (a || 0) + (b || 0);
    fill.style.width = (sum > 0 ? Math.round(100 * (a || 0) / sum) : 0) + '%';
    track.appendChild(fill);
    row.appendChild(track);
    return row;
  }

  /* Token tile (account "tokens"): today's Claude Code + Codex tokens from the laptop's
     TOKENS.json, laptop and Mac Studio together. */
  function paintTokens(x) {
    var t = S.usage && S.usage.tokens, body = x.body;
    body.innerHTML = '';
    if (!S.usage) { body.appendChild(el('div', 'wl-empty', 'Loading…')); return; }
    if (!t) { body.appendChild(el('div', 'wl-empty', 'No token reading. Is the token meter running?')); return; }
    var top = el('div', 'us-top');
    top.appendChild(el('span', 'us-name', 'Today'));
    top.appendChild(el('span', 'us-pct tok-total', groupText(t.total)));
    body.appendChild(top);
    body.appendChild(splitBar('Claude', t.claude, 'Codex', t.codex));
    body.appendChild(splitBar('Laptop', t.laptop, 'Studio', t.studio));
    body.appendChild(el('div', 'us-reset', tokText(t.per_min) + '/min · in ' + tokText(t.input) + ' · out ' + tokText(t.output) +
      ' · cache ' + tokText((t.cache_read || 0) + (t.cache_write || 0))));
    if (t.updated) {
      var age = agoText(t.updated);
      body.appendChild(el('div', 'us-age' + (age === 'live' ? ' live' : ''), age === 'live' ? 'Live' : 'Updated ' + age));
    }
  }

  /* Green below 50%, amber to 80%, red from 80%. */
  function level(pct) { return pct >= 80 ? 'red' : (pct >= 50 ? 'amber' : 'green'); }

  function compactBar(name, w) {
    var row = el('div', 'uc-row');
    var top = el('div', 'uc-top');
    top.appendChild(el('span', 'uc-name', name));
    if (!w) {
      top.appendChild(el('span', 'uc-pct dim', '—'));
      row.appendChild(top);
      row.appendChild(el('div', 'uc-track'));
      row.appendChild(el('div', 'uc-reset', 'no reading'));
      return row;
    }
    var pct = Math.round(w.pct);
    top.appendChild(el('span', 'uc-pct ' + level(pct), pct + '%'));
    row.appendChild(top);
    var track = el('div', 'uc-track');
    var fill = el('div', 'uc-fill ' + level(pct));
    fill.style.width = Math.min(100, Math.max(0, pct)) + '%';
    track.appendChild(fill);
    row.appendChild(track);
    row.appendChild(el('div', 'uc-reset', w.reset ? 'reset since reading' : (w.resets ? 'resets in ' + untilText(w.resets) : '')));
    return row;
  }

  /* Compact account tile: 5-hour and weekly bars, reset times, who and when. */
  /* 5-hour row: a Codex plan with only a weekly limit has no 5-hour window, and Claude's usage
     endpoint can report five_hour as null; say so instead of "no reading". */
  function fiveRow(acct) {
    // Read live from the account's own login, which reported a weekly window but no 5-hour one.
    if (!acct.five && acct.week && acct.via !== 'studio' && !acct.missing) {
      var row = el('div', 'uc-row');
      var top = el('div', 'uc-top');
      top.appendChild(el('span', 'uc-name', '5-hour'));
      top.appendChild(el('span', 'uc-pct dim', '—'));
      row.appendChild(top);
      row.appendChild(el('div', 'uc-track'));
      row.appendChild(el('div', 'uc-reset', acct.kind === 'codex' ? 'none on this plan' : 'not reported'));
      return row;
    }
    return compactBar('5-hour', acct.five);
  }
  function paintUsageCompact(x) {
    var d = S.usage, body = x.body, acct = null;
    body.innerHTML = '';
    if (!d) { body.appendChild(el('div', 'uc-empty', 'Loading…')); return; }
    each(d.accounts || [], function (a) { if (a.id === x.b.account) { acct = a; } });
    if (!acct || (acct.missing && !acct.signedOut)) { body.appendChild(el('div', 'uc-empty', 'Not signed in yet')); return; }
    if (acct.dup) { body.appendChild(el('div', 'uc-empty bad', 'Same login as ' + acct.dup + ' — not shown')); return; }
    if (acct.signedOut && acct.missing) { body.appendChild(el('div', 'uc-empty' + (acct.expired ? ' bad' : ''), acct.expired ? 'Login expired' : 'Not signed in')); return; }
    body.appendChild(fiveRow(acct));
    body.appendChild(compactBar('Weekly', acct.week));
    var foot = [];
    if (acct.who) { foot.push(acct.who); }
    if (acct.via === 'studio') { foot.push('via Studio'); }
    if (acct.signedOut) { foot.push(acct.expired ? 'login expired' : 'signed out'); }
    if (acct.updated) { var age = agoText(acct.updated); foot.push(age === 'live' ? 'live' : age); }
    var f = el('div', 'uc-foot' + (acct.signedOut ? ' bad' : (foot[foot.length - 1] === 'live' ? ' live' : '')), foot.join(' · '));
    body.appendChild(f);
  }

  /* Slim token row: today's total and rate on the left, the two splits on the right. */
  function paintTokensCompact(x) {
    var t = S.usage && S.usage.tokens, body = x.body;
    body.innerHTML = '';
    if (!S.usage) { body.appendChild(el('div', 'uc-empty', 'Loading…')); return; }
    if (!t) { body.appendChild(el('div', 'uc-empty', 'No token reading. Is the token meter running?')); return; }
    var wrap = el('div', 'tc-wrap');
    var left = el('div', 'tc-left');
    left.appendChild(el('div', 'uc-name', 'Today'));
    left.appendChild(el('div', 'tc-num', groupText(t.total)));
    var age = t.updated ? agoText(t.updated) : '';
    left.appendChild(el('div', 'uc-reset', tokText(t.per_min) + '/min' + (age ? ' · ' + (age === 'live' ? 'live' : age) : '')));
    var right = el('div', 'tc-right');
    right.appendChild(splitBar('Claude', t.claude, 'Codex', t.codex));
    right.appendChild(splitBar('Laptop', t.laptop, 'Studio', t.studio));
    wrap.appendChild(left); wrap.appendChild(right);
    body.appendChild(wrap);
  }

  function paintUsage(x) {
    if (x.compact && x.b.account === 'tokens') { paintTokensCompact(x); return; }
    if (x.compact) { paintUsageCompact(x); return; }
    if (x.b.account === 'tokens') { paintTokens(x); return; }
    var d = S.usage, body = x.body, acct = null;
    body.innerHTML = '';
    if (!d) { body.appendChild(el('div', 'wl-empty', 'Loading…')); return; }
    each(d.accounts || [], function (a) { if (a.id === x.b.account) { acct = a; } });
    if (!acct || acct.missing) { body.appendChild(el('div', 'wl-empty', 'No reading yet. Start a session on this account.')); return; }
    body.appendChild(usageBar('5-hour', acct.five));
    body.appendChild(usageBar('Weekly', acct.week));
    if (acct.updated) {
      var age = agoText(acct.updated);
      body.appendChild(el('div', 'us-age' + (age === 'live' ? ' live' : ''), age === 'live' ? 'Live' : 'Updated ' + age));
    }
  }

  /* Price bar fixed along the bottom of the page (D19). One per page; it's not a grid tile. */
  function setTicker(b) {
    var bar = $('ticker');
    setClass(root, 'has-ticker', !!b);
    if (!b) { if (bar) { bar.parentNode.removeChild(bar); } return; }
    if (!bar) {
      bar = el('div', 'glass');
      bar.id = 'ticker';
      $('app').appendChild(bar);   // same stacking context as the connection dot, which sits on top
    }
    S.tiles[b.id] = { el: bar, b: b };
  }

  /* Scrolling bar along the top of the page. Two copies of the items scroll left by half the
     track's width, so the loop is seamless. One per page. */
  function setTopTicker(b) {
    var bar = $('ticker-top');
    setClass(root, 'has-ticker-top', !!b);
    if (!b) { if (bar) { bar.parentNode.removeChild(bar); } return; }
    if (!bar) {
      bar = el('div', 'glass');
      bar.id = 'ticker-top';
      $('app').appendChild(bar);
    }
    S.tiles[b.id] = { el: bar, b: b, top: true };
  }

  function money(n) {
    var neg = n < 0, v = Math.abs(n);
    var dec = v >= 1000 ? 0 : 2;
    var s = v.toFixed(dec), parts = s.split('.'), i = parts[0], out = '';
    while (i.length > 3) { out = ',' + i.slice(-3) + out; i = i.slice(0, -3); }
    return (neg ? '-' : '') + '$' + i + out + (parts[1] ? '.' + parts[1] : '');
  }

  /* Usage ticker: the three Claude Code accounts' 5-hour and weekly use, always on screen. */
  function paintUsageTicker(x) {
    var d = S.usage, bar = x.el;
    bar.innerHTML = '';
    if (!d) { bar.appendChild(el('span', 'tk-time', 'Loading usage…')); return; }
    var newest = 0, t = d.tokens;
    each(d.accounts || [], function (a) {
      if (a.missing && t) { return; }   // no status-line record on this Mac: the token totals stand in
      var item = el('span', 'tk-item');
      item.appendChild(el('span', 'tk-sym', a.label));
      if (a.missing) { item.appendChild(el('span', 'tk-px dim', 'no reading')); bar.appendChild(item); return; }
      function win(name, w) {
        var pct = w ? Math.round(w.pct) : null;
        item.appendChild(el('span', 'tk-win', name));
        item.appendChild(el('span', 'tk-px' + (pct === null ? ' dim' : (pct >= 90 ? ' hot' : '')), pct === null ? '—' : pct + '%'));
      }
      win('5h', a.five);
      win('wk', a.week);
      if (a.updated && a.updated > newest) { newest = a.updated; }
      bar.appendChild(item);
    });
    if (t) {
      each([['Claude', t.claude], ['Codex', t.codex], ['Today', t.total]], function (p) {
        var item = el('span', 'tk-item');
        item.appendChild(el('span', 'tk-sym', p[0]));
        item.appendChild(el('span', 'tk-px', tokText(p[1])));
        bar.appendChild(item);
      });
      var rate = el('span', 'tk-item');
      rate.appendChild(el('span', 'tk-px', tokText(t.per_min)));
      rate.appendChild(el('span', 'tk-win', '/min'));
      bar.appendChild(rate);
      if (t.updated && t.updated > newest) { newest = t.updated; }
    }
    if (newest) { var age = agoText(newest); bar.appendChild(el('span', 'tk-time', age === 'live' ? 'Live' : age)); }
    scrollIfWide(bar);
  }

  /* When a bar's items don't fit, scroll them like the top ticker instead of cutting them off. */
  function scrollIfWide(bar) {
    setClass(bar, 'scrolling', false);
    if (bar.scrollWidth <= bar.clientWidth + 2) { return; }
    var track = el('div', 'tk-track'), one = el('span', 'tk-copy');
    while (bar.firstChild) { one.appendChild(bar.firstChild); }
    track.appendChild(one);
    track.appendChild(one.cloneNode(true));
    bar.appendChild(track);
    setClass(bar, 'scrolling', true);
  }

  function paintTicker(x) {
    if (x.b.source === 'usage' || x.b.source === 'tokens') { paintUsageTicker(x); return; }
    var d = S.crypto, bar = x.el;
    bar.innerHTML = '';
    if (!d) { bar.appendChild(el('span', 'tk-time', 'Loading prices…')); return; }
    if (d.error) { bar.appendChild(el('span', 'tk-time', d.error)); return; }
    if (x.top) {
      var track = el('div', 'tk-track');
      var one = el('span', 'tk-copy');
      track.appendChild(one);
      bar.appendChild(track);
      // Repeat the prices until one copy is at least as wide as the bar, so the loop has no gap.
      for (var n = 0; n < 8 && (n === 0 || one.offsetWidth < bar.clientWidth); n++) { paintCoins(one, d); }
      track.appendChild(one.cloneNode(true));
      return;
    }
    paintCoins(bar, d);
  }

  function paintCoins(bar, d) {
    each(d.coins || [], function (c) {
      var item = el('span', 'tk-item');
      item.appendChild(el('span', 'tk-sym', c.sym));
      item.appendChild(el('span', 'tk-px', money(c.usd)));
      var up = c.chg >= 0;
      item.appendChild(el('span', 'tk-chg ' + (up ? 'up' : 'down'), (up ? '▲ ' : '▼ ') + Math.abs(c.chg).toFixed(1) + '%'));
      bar.appendChild(item);
    });
    if (d.updated) {
      var t = new Date(d.updated), h = t.getHours(), mi = t.getMinutes();
      var hh = h % 12 === 0 ? 12 : h % 12;
      bar.appendChild(el('span', 'tk-time' + (d.stale ? ' stale' : ''), (d.stale ? 'as of ' : '') + hh + ':' + (mi < 10 ? '0' : '') + mi + (h < 12 ? ' AM' : ' PM')));
    }
  }

  function paintList(x) {
    var d = S.lists;
    x.rows.innerHTML = '';
    if (!d) { x.rows.appendChild(el('div', 'wl-empty', 'Loading…')); return; }
    if (d.error) { x.rows.appendChild(el('div', 'wl-empty', d.error)); return; }
    var list = (x.b.source === 'actions' ? d.actions : d.priorities) || [];
    if (!list.length) { x.rows.appendChild(el('div', 'wl-empty', 'All clear. Nothing open.')); return; }
    each(list, function (r) {
      var row = el('div', 'wl-row' + (r.doing ? ' doing' : ''));
      if (r.tag) { row.appendChild(el('span', 'wl-tag', r.tag)); }
      var txt = el('div', 'wl-text');
      txt.appendChild(el('div', 'wl-title', r.title));
      if (r.sub) { txt.appendChild(el('div', 'wl-sub', r.sub)); }
      row.appendChild(txt);
      x.rows.appendChild(row);
    });
  }

  function makeSummary(b) {
    var t = tileBase('agents-summary');
    var inner = t.firstChild;
    inner.appendChild(iconEl(b.icon || 'sparkles'));
    var lab = el('div');
    lab.appendChild(el('div', 'label', b.label));
    var count = el('div', 'count');
    lab.appendChild(count);
    inner.appendChild(lab);
    S.tiles[b.id] = { el: t, b: b, count: count };
    bindPress(t, function () { go(b.page || 'agents'); });
    return t;
  }

  var STATE_LABEL = { idle: 'Idle', working: 'Working', needs: 'Needs you', error: 'Error', unknown: 'Unknown' };

  function makeCard(a) {
    var st = a.state || 'unknown';
    var t = el('div', 'tile glass card ' + st);
    var inner = el('div', 'inner');
    t.appendChild(inner);
    var head = el('div', 'head');
    head.appendChild(el('span', 'badge ' + a.agent, a.agent === 'codex' ? 'Codex' : 'Claude'));
    head.appendChild(el('span', 'proj', a.project));
    head.appendChild(el('span', 'chip ' + st, STATE_LABEL[st] || st));
    inner.appendChild(head);
    var pre = el('pre');
    pre.id = 'out-' + a.pane;
    pre.textContent = (S.output[a.pane] || []).join('\n') || (a.detail || '');
    inner.appendChild(pre);
    setTimeout(function () { pre.scrollTop = pre.scrollHeight; }, 0);
    var acts = el('div', 'acts');
    var gated = !(S.config.gates && S.config.gates.agent);
    // Approve/Deny only mean something while the session is asking; otherwise grey them out.
    var waiting = st === 'needs' || st === 'unknown';
    function act(label, cls, fn, needsWait) {
      var idle = needsWait && !waiting;
      var bt = el('div', 'btn ' + (idle ? 'idle' : cls) + (gated ? ' off' : ''), label);
      bindPress(bt, function () {
        if (gated) { toast('Agent control is off. Turn it on in Deckhand on your Mac.', true); return; }
        if (idle) { toast('Nothing to approve right now', true); return; }
        fn();
      });
      acts.appendChild(bt);
    }
    act('Approve', 'go', function () { agentOp(a, 'approve'); }, true);
    act('Deny', 'stop', function () { agentOp(a, 'deny'); }, true);
    act('Continue', 'go', function () { agentOp(a, 'prompt', 'continue'); });
    act('Stop', '', function () { agentOp(a, 'interrupt'); });
    act('Prompt', 'blue', function () { openPrompt(a); });
    act('Focus', '', function () { agentOp(a, 'focus'); });
    inner.appendChild(acts);
    return t;
  }

  function agentOp(a, op, text, cb) {
    var msg = { t: 'agent', op: op, pane: a.pane };
    if (text !== undefined) { msg.text = text; }
    send(msg, cb);
  }

  function updateStates() {
    for (var id in S.tiles) {
      if (!S.tiles.hasOwnProperty(id)) { continue; }
      var x = S.tiles[id];
      var b = x.b;
      if (b.kind === 'slider') { paintSlider(x); continue; }
      if (!b.stateKey) { continue; }
      var on = !!S.state[b.stateKey];
      setClass(x.el, 'on', on);
      if (x.icon && b.builtin === 'mic.toggle') { x.icon.innerHTML = svg(on ? 'mic.slash' : (b.icon || 'mic')); }
      if (x.icon && b.builtin === 'darkmode.toggle') { x.icon.innerHTML = svg(on ? 'moon' : 'sun'); }
    }
  }

  function updateLive() {
    for (var id in S.tiles) {
      if (!S.tiles.hasOwnProperty(id)) { continue; }
      var x = S.tiles[id];
      var k = x.b.kind;
      if (k === 'clock') { paintClock(x); }
      else if (k === 'weather') { paintWeather(x); }
      else if (k === 'command' && !x.b.disabled) {
        var txt = S.tileText[id];
        x.out.textContent = txt === undefined ? '…' : txt;
      } else if (k === 'list') {
        paintList(x);
      } else if (k === 'usage') {
        paintUsage(x);
      } else if (k === 'ticker') {
        paintTicker(x);
      } else if (k === 'agents-summary') {
        var s = summaryText();
        x.count.textContent = s.text;
        setClass(x.el, 'alert', s.needs > 0);
      }
    }
  }

  // ---------------------------------------------------------------- sheets

  function openSheet(build) {
    var scrim = $('scrim');
    scrim.innerHTML = '';
    var sheet = el('div', 'sheet glass');
    scrim.appendChild(sheet);
    build(sheet, closeSheet);
    setClass(scrim, 'show', true);
  }
  function closeSheet() {
    var scrim = $('scrim');
    setClass(scrim, 'show', false);
    scrim.innerHTML = '';
  }

  function openPrompt(a) {
    openSheet(function (sheet, close) {
      sheet.appendChild(el('h2', null, 'Send a prompt · ' + a.project));
      var ta = el('textarea');
      ta.setAttribute('placeholder', 'Type or dictate what the agent should do next');
      sheet.appendChild(ta);
      var chips = el('div', 'chips');
      each((S.config.snippets || []), function (sn) {
        var c = el('span', null, sn.label);
        bindPress(c, function () { ta.value = ta.value ? ta.value + '\n' + sn.text : sn.text; });
        chips.appendChild(c);
      });
      if (S.config.snippets && S.config.snippets.length) { sheet.appendChild(chips); }
      var row = el('div', 'row');
      var cancel = el('div', 'btn', 'Cancel');
      var sendB = el('div', 'btn blue', 'Send');
      bindPress(cancel, close);
      bindPress(sendB, function () {
        var text = ta.value;
        if (!text.replace(/\s/g, '')) { toast('Type a prompt first', true); return; }
        agentOp(a, 'prompt', text, function (r) { if (r.ok) { close(); } });
      });
      row.appendChild(cancel); row.appendChild(sendB);
      sheet.appendChild(row);
      setTimeout(function () { try { ta.focus(); } catch (e) { /* ignore */ } }, 50);
    });
  }

  function openNewSession() {
    if (!(S.config.gates && S.config.gates.agent)) { toast('Agent control is off. Turn it on in Deckhand on your Mac.', true); return; }
    openSheet(function (sheet, close) {
      var agent = 'claude', chosen = null;
      sheet.appendChild(el('h2', null, 'Start an agent'));
      var seg = el('div', 'seg');
      var sc = el('span', 'sel', 'Claude Code');
      var sx = el('span', null, 'Codex');
      seg.appendChild(sc); seg.appendChild(sx);
      bindPress(sc, function () { agent = 'claude'; setClass(sc, 'sel', true); setClass(sx, 'sel', false); });
      bindPress(sx, function () { agent = 'codex'; setClass(sx, 'sel', true); setClass(sc, 'sel', false); });
      sheet.appendChild(seg);
      var list = el('div', 'list');
      list.appendChild(el('div', null, 'Loading projects…'));
      sheet.appendChild(list);
      var row = el('div', 'row');
      var cancel = el('div', 'btn', 'Cancel');
      var start = el('div', 'btn go', 'Start');
      bindPress(cancel, close);
      bindPress(start, function () {
        if (!chosen) { toast('Pick a project first', true); return; }
        send({ t: 'newsession', agent: agent, project: chosen }, function (r) { if (r.ok) { close(); } });
      });
      row.appendChild(cancel); row.appendChild(start);
      sheet.appendChild(row);
      send({ t: 'projects' }, function (r) {
        list.innerHTML = '';
        var items = r.projects || [];
        if (!items.length) { list.appendChild(el('div', null, 'No project folders found on your Mac')); }
        each(items, function (p) {
          var d = el('div', null, p.name);
          d.appendChild(el('small', null, p.recent ? 'Recent' : p.path));
          bindPress(d, function () {
            chosen = p.path;
            each(list.childNodes, function (n) { setClass(n, 'sel', false); });
            setClass(d, 'sel', true);
          });
          list.appendChild(d);
        });
      });
    });
  }

  // ---------------------------------------------------------------- pairing

  function guessName() {
    var ua = navigator.userAgent;
    if (/iPad/.test(ua)) { return 'iPad'; }
    if (/iPhone/.test(ua)) { return 'iPhone'; }
    if (/Android/.test(ua)) { return /Mobile/.test(ua) ? 'Android phone' : 'Android tablet'; }
    if (/Macintosh/.test(ua) && 'ontouchend' in doc) { return 'iPad'; }
    return 'Browser';
  }

  function showPairing(msg) {
    setClass(root, 'pairing', true);
    $('pairerr').textContent = msg || '';
    var name = $('devname');
    if (!name.value) { name.value = storeGet('dh_name') || guessName(); }
    var pin = query('pin');
    if (pin) { $('pin').value = pin; doPair(); }
  }

  var pairing = false;
  function doPair() {
    if (pairing) { return; }
    var pin = $('pin').value.replace(/\D/g, '');
    var name = $('devname').value.replace(/^\s+|\s+$/g, '') || guessName();
    if (pin.length !== 6) { $('pairerr').textContent = 'Enter all 6 digits of the PIN shown on your Mac.'; return; }
    pairing = true;
    $('pairerr').textContent = '';
    xhr('POST', '/api/pair', { pin: pin, name: name }, function (status, data) {
      pairing = false;
      if (status === 200 && data && data.token) {
        S.token = data.token;
        storeSet('dh_token', data.token);
        storeSet('dh_name', name);
        // Drop the PIN from the address but keep ?home= (a phone's start page) and ?theme=.
        if (window.history && window.history.replaceState) { window.history.replaceState(null, '', keptQuery()); }
        S.page = null;
        setClass(root, 'pairing', false);
        connect();
        toast('Paired. This screen is now a deck.');
      } else {
        $('pairerr').textContent = pairError(status, data);
      }
    });
  }

  /* Plain words for the pairing errors the Mac returns (423 closed, 401 wrong PIN, 429 too many). */
  function pairError(status, data) {
    if (status === 423) { return 'Pairing is closed. Open it from the Deckhand menu on your Mac.'; }
    if (status === 401) { return 'That PIN didn\'t match. Check the PIN on your Mac and try again.'; }
    if (status === 429) { return 'Too many tries. Wait a minute, then try again.'; }
    if (!status) { return 'Can\'t reach your Mac. Make sure this device is on the same network.'; }
    return (data && data.error) || ('Pairing didn\'t work (error ' + status + '). Try again.');
  }

  function unpair(msg) {
    S.token = null;
    storeDel('dh_token');
    if (S.ws) { try { S.ws.close(); } catch (e) { /* ignore */ } S.ws = null; }
    showPairing(msg);
  }

  // ---------------------------------------------------------------- boot

  function detectGlass() {
    var s = doc.body.style;
    var ok = ('webkitBackdropFilter' in s) || ('backdropFilter' in s);
    if (query('noglass') === '1') { ok = false; }
    setClass(root, 'noglass', !ok);
  }

  function boot() {
    applyTheme();
    setMode(storeGet('dh_mode'));
    bindPress($('mode'), toggleMode);
    $('mode').addEventListener('keydown', function (e) { if (e.keyCode === 13 || e.keyCode === 32) { e.preventDefault(); toggleMode(); } }, false);
    detectGlass();
    if (window.navigator.standalone) { setClass(root, 'standalone', true); }
    bindPress($('pairbtn'), doPair);
    $('pin').addEventListener('keyup', function (e) { if (e.keyCode === 13) { doPair(); } }, false);
    var resizeTimer = null;
    window.addEventListener('resize', function () {
      if (resizeTimer) { clearTimeout(resizeTimer); }
      resizeTimer = setTimeout(render, 120);
    }, false);
    window.addEventListener('orientationchange', function () { setTimeout(render, 200); }, false);
    doc.addEventListener('gesturestart', function (e) { e.preventDefault(); }, false);
    // Keep the clock ticking on the client; the server re-syncs the offset each minute.
    setInterval(function () {
      for (var id in S.tiles) { if (S.tiles.hasOwnProperty(id) && S.tiles[id].b.kind === 'clock') { paintClock(S.tiles[id]); } }
    }, 1000);
    // Usage tiles: count reset times and reading ages down locally (no fetch; the Mac pushes data).
    setInterval(function () {
      for (var id in S.tiles) { if (S.tiles.hasOwnProperty(id) && S.tiles[id].b.kind === 'usage') { paintUsage(S.tiles[id]); } else if (S.tiles.hasOwnProperty(id) && S.tiles[id].b.kind === 'ticker') { paintTicker(S.tiles[id]); } }
    }, 30000);
    // When the tablet wakes, reconnect promptly instead of waiting on backoff.
    doc.addEventListener('visibilitychange', function () {
      if (!doc.hidden && S.token && !S.ws) { S.retry = 0; connect(); }
    }, false);

    S.token = storeGet('dh_token');
    if (query('pin')) { S.token = null; }
    if (S.token) { connect(); } else { showPairing(); }
  }

  boot();
})();
