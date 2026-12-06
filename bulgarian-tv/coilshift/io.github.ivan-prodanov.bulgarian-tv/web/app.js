/*
 * Bulgarian TV: the TV screen.
 *
 * Plays the channel the helper's /api/stream hands out, like a TV: opens on the last
 * channel, swipe up/down to change channel, tap for the banner and the channel row.
 *
 * Player: hls.js 1.7.4 (hls.min.js, vendored unmodified from the npm tarball
 * hls.js-1.7.4.tgz, integrity sha512-3GlxGdPvT2YHvQYOt+yOzT/DEior/qJVNIylHA77kgeoBTdQQqi70GwefNEUmHQeNGyjC8U62+bruqW/Tpm+tg==,
 * Apache-2.0, see LICENSE-hls.js.txt).
 *
 * The page talks only to its own origin (/api/*) and to the stream URLs the API returns.
 */
'use strict';

(function () {
  const $ = (id) => document.getElementById(id);
  const video = $('video');
  const surface = $('surface');
  const spinner = $('spinner');
  const banner = $('banner');
  const bannerNum = $('banner-num');
  const bannerName = $('banner-name');
  const bannerNow = $('banner-now');
  const strip = $('strip');
  const chip = $('chip');
  const chipText = $('chip-text');
  const card = $('card');
  const cardNum = $('card-num');
  const cardName = $('card-name');
  const cardTitle = $('card-title');
  const cardText = $('card-text');

  const LS_KEY = 'bulgarian-tv.channel';
  const SWIPE_PX = 50;          // vertical travel that counts as a channel swipe
  const TAP_PX = 14;            // movement still counted as a tap
  const ZAP_DELAY_MS = 350;     // tune this long after the last swipe
  const BANNER_MS = 3000;
  const STRIP_MS = 6000;
  const STALL_MS = 15000;       // no playback progress this long: restart once, then the card
  const WAIT_SPINNER_MS = 600;  // buffering this long shows the spinner
  const NOW_REFRESH_MS = 60000;
  const NOW_FRESH_MS = 5 * 60000;
  const RESUME_RESTART_MS = 60000;
  const SOLID_PLAY_S = 10;      // this much clean playback re-arms the one-shot retries
  const API_TIMEOUT_MS = 35000; // the helper answers /api/stream within its 24 s budget
  // A failed channel is never final while the page is in view: it is tried again quietly, behind
  // its card. The car changes its uplink in another network namespace, so Chromium's 'online'
  // event never comes (switching to the phone's Wi-Fi included); a timer has to do it.
  const RETRY_MS = [5000, 10000, 20000, 40000, 60000];  // "isn't playing": backing off to 60 s
  const GEO_RETRY_MS = 30000;   // "Only in Bulgaria": until the car is on a Bulgarian network
  const TAP_CLICK_MS = 500;     // a tap's own click comes within this; then the tap acts anyway

  const CARDS = {
    geo: {
      title: 'Only in Bulgaria',
      text: 'This channel is limited to Bulgarian internet connections. Switch to your phone’s Wi-Fi.',
    },
    unavailable: { title: 'This channel isn’t playing right now.', text: '' },
    offline: { title: 'TV isn’t available right now.', text: '' },
  };

  // hls.js retries a failed request only when it has an HTTP status or navigator.onLine is false.
  // A dropout (an underpass, an LTE handover) fails with no status at all while onLine stays
  // true in the car's network namespace, so hls.js would give up on the first one. These are
  // hls.js 1.7.4's default load policies, with network failures retried too: six retries back
  // off 1, 2, 4, 8, 8, 8 s, about 30 s of dropout ridden out on the buffer. A 4xx (a link gone
  // stale) still fails at once and the page fetches a fresh link.
  const retryDropouts = (cfg, n, isTimeout, resp, retry) =>
    retry || (n < cfg.maxNumRetry && (!resp || !resp.code));
  const errorRetry = (maxNumRetry) =>
    ({ maxNumRetry, retryDelayMs: 1000, maxRetryDelayMs: 8000, shouldRetry: retryDropouts });
  const noDelay = (maxNumRetry) => ({ maxNumRetry, retryDelayMs: 0, maxRetryDelayMs: 0 });

  const HLS_CONFIG = {
    enableWorker: true,
    lowLatencyMode: false,
    maxBufferLength: 30,
    backBufferLength: 30,
    manifestLoadPolicy: { default: { maxTimeToFirstByteMs: Infinity, maxLoadTimeMs: 20000,
      timeoutRetry: noDelay(2), errorRetry: errorRetry(3) } },
    playlistLoadPolicy: { default: { maxTimeToFirstByteMs: 10000, maxLoadTimeMs: 20000,
      timeoutRetry: noDelay(2), errorRetry: errorRetry(6) } },
    fragLoadPolicy: { default: { maxTimeToFirstByteMs: 10000, maxLoadTimeMs: 120000,
      timeoutRetry: noDelay(4), errorRetry: errorRetry(6) } },
  };

  let channels = [];
  let cur = -1;      // the channel tuned (playing, starting or showing its card)
  let shown = -1;    // the channel on the banner and highlighted in the row (ahead of cur while zapping)
  let zapTimer = 0;

  // One session per tune; quiet restarts (retry, stall, resume) reuse it and its counters.
  let sess = null;
  let gen = 0;       // bumps on every (re)start and failure; stale async work checks it
  let hls = null;
  let lastProgressAt = 0;
  let lastTime = -1;
  let waitTimer = 0;

  let soundBlocked = false;  // autoplay with sound was refused: muted until the next tap
  let retryTimer = 0;        // the quiet retry behind a failure card

  let bannerTimer = 0;
  let stripTimer = 0;
  let nowTimer = 0;
  const nowCache = new Map();  // id -> {title, at}

  const now = () => performance.now();
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const numOf = (i) => (channels[i] && channels[i].num != null ? String(channels[i].num) : String(i + 1));
  const wrap = (i) => ((i % channels.length) + channels.length) % channels.length;

  function lsGet() {
    try { return localStorage.getItem(LS_KEY); } catch (e) { return null; }
  }
  function lsSet(v) {
    try { localStorage.setItem(LS_KEY, v); } catch (e) { /* storage off: start on the first channel */ }
  }

  async function getJSON(path, signal) {
    const sigs = [AbortSignal.timeout(API_TIMEOUT_MS)];
    if (signal) sigs.push(signal);
    const r = await fetch(path, { cache: 'no-store', signal: AbortSignal.any(sigs) });
    if (!r.ok) throw new Error('HTTP ' + r.status);
    return r.json();
  }

  /* ---------- overlays ---------- */

  function showSpinner(on) {
    spinner.hidden = !on;
  }

  function showCard(kind, idx) {
    const c = CARDS[kind] || CARDS.unavailable;
    if (idx >= 0 && channels[idx]) {
      cardNum.textContent = numOf(idx);
      cardName.textContent = channels[idx].name;
    } else {
      cardNum.textContent = '';
      cardName.textContent = '';
    }
    cardTitle.textContent = c.title;
    cardText.textContent = c.text;
    card.hidden = false;
  }
  function hideCard() {
    card.hidden = true;
  }

  function nowText(id) {
    const n = nowCache.get(id);
    return n && now() - n.at < NOW_FRESH_MS ? n.title : '';
  }

  function showBanner(idx) {
    const c = channels[idx];
    if (!c) return;
    bannerNum.textContent = numOf(idx);
    bannerName.textContent = c.name;
    bannerNow.textContent = nowText(c.id);
    banner.classList.add('show');
    clearTimeout(bannerTimer);
    bannerTimer = setTimeout(hideBanner, BANNER_MS);
    overlaysChanged();
  }
  function hideBanner() {
    clearTimeout(bannerTimer);
    banner.classList.remove('show');
    overlaysChanged();
  }

  function stripVisible() {
    return strip.classList.contains('show');
  }
  let stripOpenedAt = -1e9;
  function showStrip() {
    const was = stripVisible();
    if (!was) stripOpenedAt = now();
    strip.classList.add('show');
    bumpStrip();
    markStrip(!was);
    overlaysChanged();
  }
  function hideStrip() {
    clearTimeout(stripTimer);
    strip.classList.remove('show');
    overlaysChanged();
  }
  function bumpStrip() {
    clearTimeout(stripTimer);
    stripTimer = setTimeout(hideStrip, STRIP_MS);
  }

  function renderStrip() {
    strip.textContent = '';
    channels.forEach((c, i) => {
      const b = document.createElement('button');
      b.type = 'button';
      b.className = 'badge';
      b.dataset.idx = String(i);
      const n = document.createElement('span');
      n.className = 'num';
      n.textContent = numOf(i);
      const m = document.createElement('span');
      m.className = 'name';
      m.textContent = c.name;
      b.append(n, m);
      strip.append(b);
    });
  }

  function markStrip(center) {
    let el = null;
    for (const b of strip.children) {
      const on = Number(b.dataset.idx) === shown;
      b.classList.toggle('current', on);
      if (on) el = b;
    }
    if (el && stripVisible()) {
      el.scrollIntoView({ block: 'nearest', inline: center ? 'center' : 'nearest', behavior: center ? 'instant' : 'smooth' });
    }
  }

  // "What's on now" refreshes every 60 s, only while the banner or the row is up.
  function overlaysChanged() {
    const up = banner.classList.contains('show') || stripVisible();
    if (up && !nowTimer) {
      nowTimer = setInterval(() => { if (cur >= 0) loadNow(cur); }, NOW_REFRESH_MS);
    } else if (!up && nowTimer) {
      clearInterval(nowTimer);
      nowTimer = 0;
    }
  }

  async function loadNow(idx) {
    const c = channels[idx];
    if (!c) return;
    let title = '';
    try {
      const d = await getJSON('/api/now?ch=' + encodeURIComponent(c.id));
      title = d && typeof d.title === 'string' ? d.title.trim() : '';
    } catch (e) {
      return;
    }
    nowCache.set(c.id, { title, at: now() });
    if (shown === idx) bannerNow.textContent = title;
  }

  function setChip(text) {
    if (text) {
      chipText.textContent = text;
      chip.hidden = false;
    } else {
      chip.hidden = true;
    }
  }

  /* ---------- playback ---------- */

  function teardown() {
    clearTimeout(waitTimer);
    if (hls) {
      const h = hls;
      hls = null;
      try { h.destroy(); } catch (e) { /* already gone */ }
    }
    if (video.hasAttribute('src')) video.removeAttribute('src');
    try { video.load(); } catch (e) { /* nothing loaded */ }
  }

  function resetProgress() {
    lastProgressAt = now();
    lastTime = -1;
  }

  // A user-level tune: fresh counters. Same channel and still fine: nothing to do.
  function tune(idx, force) {
    clearTimeout(zapTimer);
    zapTimer = 0;
    shown = idx;
    markStrip(false);
    if (!force && idx === cur && sess && !sess.failed) return;
    if (sess && sess.abort) sess.abort.abort();  // the old channel's link request, if still out
    clearTimeout(retryTimer);
    cur = idx;
    lsSet(channels[idx].id);
    sess = { idx, failed: false, attached: false, started: false, playBlocked: false,
      netRetry: 0, mediaRecover: 0, stallRestart: 0, solidFrom: -1, abort: null,
      kind: '', quiet: false, retryStep: 0 };
    startStream(false);
    loadNow(idx);
  }

  // quiet: a retry behind the failure card; the card and no spinner stay until it plays.
  async function startStream(quiet) {
    const s = sess;
    const my = ++gen;
    if (s.abort) s.abort.abort();
    s.abort = new AbortController();
    clearTimeout(retryTimer);
    s.failed = false;
    s.attached = false;
    s.started = false;
    s.playBlocked = false;
    s.solidFrom = -1;
    s.quiet = !!quiet;
    teardown();
    if (!quiet) {
      hideCard();
      showSpinner(true);
    }
    const ch = channels[s.idx];
    let d;
    try {
      d = await getJSON('/api/stream?ch=' + encodeURIComponent(ch.id), s.abort.signal);
    } catch (e) {
      if (my !== gen || s !== sess) return;
      retryOrFail(s);
      return;
    }
    if (my !== gen || s !== sess) return;
    if (!d || typeof d.url !== 'string' || !d.url) {
      fail(s, d && d.error === 'geo' ? 'geo' : 'unavailable');
      return;
    }
    attach(s, my, d.url);
  }

  function attach(s, my, url) {
    s.attached = true;
    resetProgress();
    if (window.Hls && window.Hls.isSupported()) {
      const H = window.Hls;
      const h = new H(HLS_CONFIG);
      hls = h;
      h.on(H.Events.ERROR, (ev, data) => onHlsError(s, my, h, data));
      h.on(H.Events.MANIFEST_PARSED, () => { if (my === gen && s === sess) play(s); });
      h.loadSource(url);
      h.attachMedia(video);
    } else if (video.canPlayType('application/vnd.apple.mpegurl')) {
      video.src = url;
      play(s);
    } else {
      fail(s, 'unavailable');
    }
  }

  function onHlsError(s, my, h, data) {
    if (!data || !data.fatal || h !== hls || my !== gen || s !== sess) return;
    const T = window.Hls.ErrorTypes;
    if (data.type === T.MEDIA_ERROR) {
      if (s.mediaRecover === 0) {
        s.mediaRecover = 1;
        h.recoverMediaError();
        play(s);
        return;
      }
      if (s.mediaRecover === 1) {
        s.mediaRecover = 2;
        h.swapAudioCodec();
        h.recoverMediaError();
        play(s);
        return;
      }
      fail(s, 'unavailable');
      return;
    }
    // NETWORK_ERROR (manifest/level/frag/key load 403/404/0: often a link gone stale after
    // the car's public IP changed) and anything else fatal: mint a fresh link once.
    retryOrFail(s);
  }

  function retryOrFail(s) {
    if (s.netRetry < 1) {
      s.netRetry++;
      startStream(s.quiet);
    } else {
      fail(s, 'unavailable');
    }
  }

  function fail(s, kind) {
    if (s !== sess) return;
    gen++;
    if (s.abort) s.abort.abort();
    s.failed = true;
    s.attached = false;
    s.quiet = false;
    s.kind = kind;
    teardown();
    showSpinner(false);
    showCard(kind, s.idx);
    scheduleRetry(s);
  }

  function scheduleRetry(s) {
    clearTimeout(retryTimer);
    if (s !== sess || !s.failed || document.hidden) return;  // visibilitychange picks it up
    const ms = s.kind === 'geo' ? GEO_RETRY_MS : RETRY_MS[Math.min(s.retryStep, RETRY_MS.length - 1)];
    s.retryStep++;
    retryTimer = setTimeout(() => retryQuietly(s), ms);
  }

  // One more go behind the card. A failure brings the card's next retry; it plays: card gone.
  function retryQuietly(s) {
    clearTimeout(retryTimer);
    if (s !== sess || !s.failed || document.hidden) return;
    s.netRetry = 1;      // no second link of its own: the card's own retries pace it
    s.stallRestart = 1;
    startStream(true);
  }

  function play(s) {
    const my = gen;
    video.muted = soundBlocked;
    video.play().then(() => {
      if (my !== gen || s !== sess) return;
      s.playBlocked = false;
      setChip(soundBlocked ? 'Tap for sound' : '');
    }, (err) => {
      if (my !== gen || s !== sess || !err || err.name !== 'NotAllowedError') return; // AbortError: a newer load won
      if (!video.muted) {
        // No autoplay with sound: play muted and ask for one tap.
        soundBlocked = true;
        video.muted = true;
        setChip('Tap for sound');
        video.play().catch((err2) => {
          if (my !== gen || s !== sess || !err2 || err2.name !== 'NotAllowedError') return;
          waitForTap(s);
        });
      } else {
        waitForTap(s);
      }
    });
  }

  // Not even muted autoplay: wait for a tap (no spinner, the watchdog stands down).
  function waitForTap(s) {
    s.playBlocked = true;
    clearTimeout(waitTimer);
    showSpinner(false);
    setChip('Tap to play');
  }

  // Any tap, swipe or key: sound on (the browser allows it inside a user gesture).
  function onActivation() {
    const s = sess;
    const blocked = s && s.playBlocked;
    if (!soundBlocked && !blocked) return;
    soundBlocked = false;
    setChip('');
    video.muted = false;
    if (s && !s.failed && s.attached && (video.paused || blocked)) {
      s.playBlocked = false;
      play(s);
    }
  }
  for (const t of ['pointerup', 'touchend', 'click', 'keydown']) {
    window.addEventListener(t, onActivation, true);
  }

  video.addEventListener('playing', () => {
    clearTimeout(waitTimer);
    if (sess && !sess.failed) {
      sess.started = true;
      showSpinner(false);
      if (sess.quiet) {
        sess.quiet = false;
        hideCard();
      }
    }
  });
  video.addEventListener('waiting', () => {
    clearTimeout(waitTimer);
    waitTimer = setTimeout(() => {
      if (sess && !sess.failed && sess.attached && !sess.playBlocked && !sess.quiet) showSpinner(true);
    }, WAIT_SPINNER_MS);
  });
  video.addEventListener('timeupdate', () => {
    const t = video.currentTime;
    if (t === lastTime) return;
    lastTime = t;
    lastProgressAt = now();
    const s = sess;
    if (!s || s.failed) return;
    if (!video.paused && !spinner.hidden && s.started) showSpinner(false);
    // Clean playback for a while re-arms the one-shot retries for a later failure.
    if (s.solidFrom < 0 || t < s.solidFrom) {
      s.solidFrom = t;
    } else if (t - s.solidFrom >= SOLID_PLAY_S) {
      s.netRetry = 0;
      s.mediaRecover = 0;
      s.stallRestart = 0;
      s.retryStep = 0;
      s.solidFrom = t;
    }
  });
  // Native HLS fallback only; hls.js reports its own errors.
  video.addEventListener('error', () => {
    const s = sess;
    if (hls || !s || s.failed || !s.attached || !video.hasAttribute('src')) return;
    retryOrFail(s);
  });

  // Stall watchdog: no progress for STALL_MS while it should be playing.
  setInterval(() => {
    const s = sess;
    if (!s || s.failed || !s.attached || s.playBlocked || document.hidden) return;
    if (s.started && video.paused) return;
    if (now() - lastProgressAt < STALL_MS) return;
    if (s.stallRestart < 1) {
      s.stallRestart++;
      startStream(false);
    } else {
      fail(s, 'unavailable');
    }
  }, 1000);

  /* ---------- zapping ---------- */

  function select(idx, delay) {
    if (!channels.length) return;
    shown = idx;
    showBanner(idx);
    markStrip(false);
    clearTimeout(zapTimer);
    if (delay > 0) {
      zapTimer = setTimeout(() => tune(idx, false), delay);
    } else {
      tune(idx, false);
    }
  }

  function zap(delta) {
    if (!channels.length) return;
    const base = shown >= 0 ? shown : Math.max(cur, 0);
    select(wrap(base + delta), ZAP_DELAY_MS);
  }

  function onTap() {
    if (!channels.length) return;
    // A tap on a failure card tries the channel again at once (the row still opens).
    if (sess && sess.failed) retryQuietly(sess);
    if (stripVisible()) {
      hideStrip();
      hideBanner();
      return;
    }
    const idx = shown >= 0 ? shown : cur;
    showBanner(idx);
    showStrip();
    const id = channels[idx].id;
    const n = nowCache.get(id);
    if (!n || now() - n.at > NOW_REFRESH_MS) loadNow(idx);
    // Something else paused it (no controls here to resume): the tap resumes.
    const s = sess;
    if (s && !s.failed && s.started && video.paused) play(s);
  }

  /* ---------- input ---------- */

  let gesture = null;
  surface.addEventListener('pointerdown', (e) => {
    if (gesture || (e.pointerType === 'mouse' && e.button !== 0)) return;
    gesture = { id: e.pointerId, x: e.clientX, y: e.clientY, moved: false };
    try { surface.setPointerCapture(e.pointerId); } catch (err) { /* fine without */ }
  });
  surface.addEventListener('pointermove', (e) => {
    if (!gesture || e.pointerId !== gesture.id) return;
    if (Math.abs(e.clientX - gesture.x) > TAP_PX || Math.abs(e.clientY - gesture.y) > TAP_PX) gesture.moved = true;
  });
  // A tap acts on its click, not on pointerup: a touchscreen's click is hit-tested after the
  // finger lifts, so a row opened on pointerup would take the same tap's click on whichever
  // badge it put under the finger, and change channel. If no click comes, the tap acts anyway.
  let tapTimer = 0;
  function tapNow() {
    if (!tapTimer) return;
    clearTimeout(tapTimer);
    tapTimer = 0;
    onTap();
  }
  surface.addEventListener('pointerup', (e) => {
    if (!gesture || e.pointerId !== gesture.id) return;
    const g = gesture;
    gesture = null;
    const dx = e.clientX - g.x;
    const dy = e.clientY - g.y;
    if (Math.abs(dy) >= SWIPE_PX && Math.abs(dy) > Math.abs(dx) * 1.3) {
      zap(dy < 0 ? 1 : -1);  // finger up = channel up
    } else if (!g.moved && Math.abs(dx) <= TAP_PX && Math.abs(dy) <= TAP_PX) {
      clearTimeout(tapTimer);
      tapTimer = setTimeout(tapNow, TAP_CLICK_MS);
    }
  });
  surface.addEventListener('click', tapNow);
  surface.addEventListener('pointercancel', (e) => {
    if (gesture && e.pointerId === gesture.id) gesture = null;
  });

  let wheelAcc = 0;
  let wheelLock = false;
  let wheelIdle = 0;
  surface.addEventListener('wheel', (e) => {
    e.preventDefault();
    clearTimeout(wheelIdle);
    wheelIdle = setTimeout(() => { wheelLock = false; wheelAcc = 0; }, 250);
    if (wheelLock || Math.abs(e.deltaY) <= Math.abs(e.deltaX)) return;
    wheelAcc += e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY;
    if (Math.abs(wheelAcc) >= 40) {
      zap(wheelAcc < 0 ? 1 : -1);  // wheel up = channel up
      wheelAcc = 0;
      wheelLock = true;            // one step per wheel gesture
    }
  }, { passive: false });

  strip.addEventListener('click', (e) => {
    const b = e.target.closest('.badge');
    if (!b) return;
    // The click of the tap that opened the row (a late one) is not a pick.
    if (now() - stripOpenedAt < TAP_CLICK_MS) return;
    bumpStrip();
    const idx = Number(b.dataset.idx);
    if (idx === cur && sess && sess.failed) {
      showBanner(idx);
      tune(idx, true);  // tapping the failed channel again retries it
    } else {
      select(idx, 0);
    }
  });
  strip.addEventListener('pointerdown', bumpStrip);
  strip.addEventListener('scroll', bumpStrip, { passive: true });

  window.addEventListener('keydown', (e) => {
    if (e.altKey || e.ctrlKey || e.metaKey) return;
    const onBadge = e.target instanceof Element && e.target.closest('.badge');
    switch (e.key) {
      case 'ArrowUp':
      case 'PageUp':
        zap(1);
        break;
      case 'ArrowDown':
      case 'PageDown':
        zap(-1);
        break;
      case 'Enter':
      case ' ':
        if (onBadge) return;
        onTap();
        break;
      case 'Escape':
        hideStrip();
        hideBanner();
        break;
      default: {
        if (!/^[1-9]$/.test(e.key)) return;
        const idx = channels.findIndex((c, i) => numOf(i) === e.key);
        if (idx < 0) return;
        select(idx, 0);
      }
    }
    e.preventDefault();
  });

  document.addEventListener('contextmenu', (e) => e.preventDefault());

  let hiddenAt = 0;
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) {
      hiddenAt = now();
      return;
    }
    const away = hiddenAt ? now() - hiddenAt : 0;
    hiddenAt = 0;
    lastProgressAt = now();
    if (away > RESUME_RESTART_MS && cur >= 0) {
      showBanner(cur);
      tune(cur, true);
    } else if (sess && sess.failed) {
      retryQuietly(sess);  // its timer stood down while hidden
    }
  });

  // Back online, where a browser reports it: retry a failed channel now.
  window.addEventListener('online', () => {
    if (sess && sess.failed) retryQuietly(sess);
  });

  /* ---------- start ---------- */

  async function boot() {
    showSpinner(true);
    for (let delay = 2000; ; delay = Math.min(delay * 2, 30000)) {
      try {
        const d = await getJSON('/api/channels');
        const list = d && Array.isArray(d.channels)
          ? d.channels.filter((c) => c && typeof c.id === 'string' && c.id && typeof c.name === 'string')
          : [];
        if (list.length) {
          channels = list;
          break;
        }
      } catch (e) { /* the helper is starting: try again */ }
      showSpinner(false);
      showCard('offline', -1);
      await sleep(delay);
    }
    hideCard();
    renderStrip();
    const saved = lsGet();
    const idx = Math.max(0, channels.findIndex((c) => c.id === saved));
    showBanner(idx);
    tune(idx, true);
  }

  boot();
})();
