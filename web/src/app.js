// iMessage Wrapped 2026: story engine and slides (direction A: Bubbles).
// Runs entirely offline. Reads the stats JSON embedded in the page; makes no network requests.
(function () {
  'use strict';

  // ---------- helpers ----------
  var phone = document.getElementById('phone');
  var ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
  function esc(v) { return String(v == null ? '' : v).replace(/[&<>"']/g, function (c) { return ESC[c]; }); }
  function n(x) { return Number(x || 0).toLocaleString('en-US'); }
  function num(x) { var v = Number(x); return isFinite(v) ? v : 0; }
  var MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  var WEEKDAYS = ['Mondays', 'Tuesdays', 'Wednesdays', 'Thursdays', 'Fridays', 'Saturdays', 'Sundays'];
  function dateLabel(iso) { var p = String(iso || '').slice(0, 10).split('-'); return p.length < 3 ? '' : MONTHS[(+p[1] || 1) - 1] + '\u00a0' + (+p[2]); }
  function hourLabel(h) { h = num(h); return (h % 12 || 12) + ' ' + (h < 12 ? 'AM' : 'PM'); }
  function timeLabel(iso) { var s = String(iso || ''); var h = +s.slice(11, 13), m = s.slice(14, 16); if (!m) return ''; return (h % 12 || 12) + ':' + m + ' ' + (h < 12 ? 'AM' : 'PM'); }
  function dur(s) { s = num(s); if (s < 90) return Math.round(s) + ' sec'; if (s < 5400) return Math.round(s / 60) + ' min'; if (s < 172800) return (s / 3600).toFixed(1).replace(/\.0$/, '') + ' hours'; return (s / 86400).toFixed(1).replace(/\.0$/, '') + ' days'; }
  function ordinal(k) { k = num(k); var s = ['th', 'st', 'nd', 'rd'], v = k % 100; return k + (s[(v - 20) % 10] || s[v] || s[0]); }
  function nameOf(p) { if (p === 'self') return 'You'; if (typeof p === 'string') return p; return (p && p.name) || 'Someone'; }
  function initialsOf(p) { if (p === 'self') return 'Me'; return (p && p.initials) || '#'; }
  function dotted(p) { var i = initialsOf(p); return i === '#' ? '#' : i.split('').join('.') + '.'; }
  // Contact photos, if the app found any: small JPEGs it made on this Mac, keyed by person id.
  var PHOTOS = {};
  function photoOf(p) {
    var id = p === 'self' ? 'self' : p && p.id, src = id && PHOTOS[id];
    return typeof src === 'string' && /^data:image\/jpeg;base64,[A-Za-z0-9+\/=]+$/.test(src) ? src : '';
  }
  function avatar(p, size, primary) {
    var hue = Math.round(num(p && p.hue)) % 360;
    var bg = primary ? 'var(--hi);color:var(--hi-ink)' : 'hsl(' + hue + ' 42% 34%)';
    var ph = photoOf(p);
    return '<div class="av' + (ph ? ' ph' : '') + '" style="width:' + size + 'px;height:' + size + 'px;background:' + bg + ';font-size:' + Math.round(size * 0.36) + 'px">' +
      (ph ? '<img src="' + esc(ph) + '" alt="">' : esc(initialsOf(p))) + '</div>';
  }
  function avail(sec) { return !!(sec && sec.available); }
  // Inside the Mac app, the page talks to the app through one message handler.
  var NATIVE = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.wrapped;
  function post(msg) { if (NATIVE) NATIVE.postMessage(msg); }
  function fmt(v, dec) { return dec ? Number(v).toFixed(dec) : n(Math.round(v)); }
  // a number that counts up when its slide appears
  function cnt(v, suf) { v = num(v); var dec = Math.round(v) === v ? 0 : 1; return '<span data-count="' + v + '" data-dec="' + dec + '" data-suf="' + esc(suf || '') + '">' + fmt(v, dec) + esc(suf || '') + '</span>'; }

  // ---------- welcome (Mac app only, before any data exists) ----------
  // A live iMessage thread: "Wrapped" texts you, you send the reply, and it gets to work.
  function welcome() {
    var yr = new Date().getFullYear();
    var calm = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    var now = new Date(), hh = now.getHours(), mm = ('0' + now.getMinutes()).slice(-2);
    phone.innerHTML =
      '<div class="welcome">' +
        '<div class="contact"><div class="w-av"><span>' + String(yr).slice(-2) + '</span></div><p>Wrapped</p></div>' +
        '<div class="thread" id="w-chat"><p class="stamp">Today ' + ((hh % 12) || 12) + ':' + mm + ' ' + (hh < 12 ? 'AM' : 'PM') + '</p></div>' +
        '<div class="compose" id="w-compose"></div>' +
      '</div>';
    var chat = document.getElementById('w-chat'), compose = document.getElementById('w-compose');

    // Everything below is a little script. A new script cancels the old one.
    var run = 0, timers = [];
    function later(fn, ms) { var r = run; timers.push(setTimeout(function () { if (r === run) fn(); }, calm ? 0 : ms)); }
    function reset() { run++; timers.forEach(clearTimeout); timers = []; }
    function add(html, cls) {
      var el = document.createElement('div');
      el.className = cls; el.innerHTML = html;
      chat.appendChild(el);
      while (chat.children.length > 14) chat.removeChild(chat.children[1]);   // keep the thread short
      return el;
    }
    var typingEl = null;
    function typing(on) {
      if (on && !typingEl) typingEl = add('<i></i><i></i><i></i>', 'bub typing in');
      if (!on && typingEl) { typingEl.remove(); typingEl = null; }
    }
    // Them: dots for a moment, then the message. Calls next() when it lands.
    function say(lines, gap, next) {
      var i = 0;
      (function one() {
        if (i >= lines.length) { if (next) next(); return; }
        var line = lines[i++];
        typing(true);
        later(function () { typing(false); add(line, 'bub in'); later(one, gap || 300); }, Math.min(1000, 380 + line.length * 6));
      })();
    }
    // You: the draft flies up from the compose bar, then Delivered, then Read.
    var receipt = null;
    function send(text, then) {
      compose.innerHTML = '';
      if (receipt) receipt.remove();
      add(esc(text), 'bub me out');
      receipt = add('Delivered', 'receipt');
      later(function () { receipt.textContent = 'Read ' + ((hh % 12) || 12) + ':' + mm + ' ' + (hh < 12 ? 'AM' : 'PM'); }, 650);
      later(then, 900);
    }
    // The compose bar types its own draft; you just hit send (click, or Return).
    function draft(text, onSend) {
      compose.innerHTML =
        '<button type="button" class="field" id="w-send" aria-label="Send: ' + esc(text) + '">' +
          '<span class="draft" id="w-draft"></span><span class="caret"></span>' +
          '<span class="send"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 19V5M5.5 11.5 12 5l6.5 6.5"/></svg></span>' +
        '</button>' +
        '<p class="nudge">Press Return to send</p>';
      var btn = document.getElementById('w-send'), out = document.getElementById('w-draft'), k = 0, ready = false;
      (function tick() {
        out.textContent = text.slice(0, ++k);
        if (k < text.length) later(tick, 45);
        else { ready = true; compose.classList.add('ready'); }
      })();
      function go() { if (!ready) { out.textContent = text; } compose.classList.remove('ready'); send(text, onSend); }
      btn.addEventListener('click', go);
      btn.focus({ preventScroll: true });
      onKey = function (e) { if (e.key === 'Enter') { e.preventDefault(); onKey = null; go(); } };
    }
    // Quick replies. A step that needs an action gets one big, obvious button (cta);
    // otherwise they're small pills.
    var OPEN_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 16 16 8M9.5 8H16v6.5"/></svg>';
    function chips(list, cta) {
      compose.innerHTML = cta
        ? '<div class="chips cta"><button type="button" class="chip-btn cta-btn" data-i="0">' + esc(list[0].label) + OPEN_ICON + '</button>' +
          '<p class="cta-hint">Click, or press Return</p></div>'
        : '<div class="chips">' + list.map(function (c, i) { return '<button type="button" class="chip-btn' + (i === 0 && !c.plain ? ' main' : '') + '" data-i="' + i + '">' + esc(c.label) + '</button>'; }).join('') + '</div>';
      Array.prototype.forEach.call(compose.querySelectorAll('.chip-btn'), function (b) {
        b.addEventListener('click', function () { list[+b.getAttribute('data-i')].go(); });
      });
      var first = compose.querySelector('.chip-btn'); if (first) first.focus({ preventScroll: true });
      onKey = function (e) { if (e.key === 'Enter') { e.preventDefault(); onKey = null; list[0].go(); } };
    }
    var onKey = null;
    document.addEventListener('keydown', function (e) { if (onKey && !e.repeat) onKey(e); });

    function start() { post({ cmd: 'start' }); }
    function retry(label) { reset(); onKey = null; send(label, start); }

    // 1. Hello.
    later(function () {
      say(['Hey 👋',
           'Your ' + yr + ' in texts is ready.',
           'Your top 5, who texts first, how fast you reply, your word of the year. All of it.',
           'Your messages stay secure on your Mac. Neither this app nor your messages ever reach the internet.'], 320,
          function () { later(function () { draft('Let’s see it 👀', start); }, 250); });
    }, 350);

    // 2. What the app reports back.
    var working = [
      'On it.',
      'Counting every text you sent this year…',
      'Ranking your top 5…',
      'Timing how fast you reply…',
      'Picking your word of the year…',
      'Almost there…'
    ];
    window.wrappedStatus = function (st) {
      st = st || {};
      reset(); onKey = null; compose.innerHTML = ''; compose.classList.remove('ready');
      if (st.state === 'working') {
        say(working.slice(0, 1), 300, function () {
          var i = 1;
          (function more() { if (i < working.length) say([working[i++]], 300, function () { later(more, 900); }); else typing(true); })();
        });
      } else if (st.state === 'access') {
        typing(false);
        say(['Last step. macOS needs your OK before I can read Messages.',
             'Click the button below, then switch on <b>iMessage Wrapped</b>. I’ll take it from there.'],
            340, function () {
              var waiting = function () {
                post({ cmd: 'openSettings' });
                reset(); onKey = null;
                send('Opening Settings', function () {
                  say(['I’ll keep an eye out. As soon as it’s on, we’re off.'], 300, function () {
                    typing(true);
                    chips([{ label: 'Open Settings again', plain: true, go: function () { post({ cmd: 'openSettings' }); } }]);
                    onKey = null;
                  });
                });
              };
              chips([{ label: 'Open Settings', go: waiting }], true);
            });
      } else if (st.state === 'granted') {
        typing(false);
        say(['Got it ✅ You’re all set.', 'If macOS asks you to quit, click <b>Later</b>. No need.'], 200);
      } else if (st.state === 'error') {
        typing(false);
        say([esc(st.message || 'Something went wrong.')], 300, function () {
          chips([{ label: 'Try again', go: function () { retry('Try again'); } }], true);
        });
      }
    };
    fit();
    window.addEventListener('resize', fit);
  }

  // ---------- data ----------
  var D = null;
  try {
    var raw = (document.getElementById('wrapped-data') || {}).textContent || '';
    D = raw.trim() ? JSON.parse(raw) : null;
  } catch (e) { D = null; }
  if (!D || !D.meta) {
    if (NATIVE) { welcome(); return; }
    phone.innerHTML = '<div class="empty"><p class="h1">No data yet</p><p class="sub">This page is the empty template. Run <b>./run.sh</b> to make your Wrapped. It reads your messages on this Mac and fills this page in.</p></div>';
    return;
  }
  var M = D.meta;
  if (D.photos && typeof D.photos === 'object') PHOTOS = D.photos;
  var YEAR = M.year || 2026;
  var SITE = 'texts26.xyz';   // printed on shared images so friends can make their own
  var OWNER = M.owner_name ? esc(M.owner_name) : 'there';
  var REDUCED = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // ---------- icons (inline stroke SVG) ----------
  var IC = {
    photo: '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="5" width="18" height="14" rx="3"/><circle cx="9" cy="11" r="2"/><path d="M21 16l-5-5-8 8"/></svg>',
    moon: '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 14.5A8 8 0 1 1 9.5 4a6.5 6.5 0 0 0 10.5 10.5z"/></svg>',
    double: '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 6h11a3 3 0 0 1 3 3v3a3 3 0 0 1-3 3H9l-4 3v-3H4"/><path d="M18 9h1a3 3 0 0 1 3 3v6l-3-2"/></svg>',
    group: '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="9" cy="8" r="3.2"/><path d="M3 19c.8-3.2 3.2-5 6-5s5.2 1.8 6 5"/><circle cx="17" cy="9" r="2.6"/><path d="M16 14.2c2.4.2 4.2 1.8 5 4.8"/></svg>',
    heart: '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 20s-7-4.3-9-8.6C1.6 8.3 3.6 5 6.8 5c2 0 3.3 1.1 5.2 3.1C13.9 6.1 15.2 5 17.2 5c3.2 0 5.2 3.3 3.8 6.4C19 15.7 12 20 12 20z"/></svg>',
    bolt: '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M13 3L5 13h6l-1 8 8-10h-6z"/></svg>',
    star: '<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3l2.6 5.6 6.1.7-4.5 4.2 1.2 6L12 16.6 6.6 19.5l1.2-6L3.3 9.3l6.1-.7z"/></svg>'
  };

  var SHARE_IC = '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 15V3"/><path d="M7.5 7.5L12 3l4.5 4.5"/><path d="M8 10H6.5A2.5 2.5 0 0 0 4 12.5v6A2.5 2.5 0 0 0 6.5 21h11a2.5 2.5 0 0 0 2.5-2.5v-6a2.5 2.5 0 0 0-2.5-2.5H16"/></svg>';

  // ---------- copy tables ----------
  var TYPES = {
    typing: { name: 'Always Typing', line: 'You text first and reply fast.' },
    do_not_disturb: { name: 'Conversation Starter', line: 'You text first, then take your time replying.' },
    instant_reply: { name: 'Quick Replier', line: 'You don’t always text first, but you answer fast.' },
    left_on_read: { name: 'Replies When Ready', line: 'People reach out, and you get back to them later.' }
  };
  var BADGES = {
    late_night: { name: 'Late-Night Texter', ic: 'moon', bg: '#5E5CE6', fg: '#fff', v: function (v) { return v + '% after midnight'; } },
    group_chat: { name: 'Group Chat Regular', ic: 'group', bg: '#FF9F0A', fg: '#2B1700', v: function (v) { return v + '% in groups'; } },
    tapbacks: { name: 'Tapback Fan', ic: 'heart', bg: '#FF375F', fg: '#fff', v: function (v) { return n(v) + ' reactions'; } },
    double_texter: { name: 'Double Texter', ic: 'double', bg: 'var(--blue)', fg: '#fff', v: function (v) { return n(v) + ' times'; } },
    bursts: { name: 'Rapid-Fire Texter', ic: 'bolt', bg: '#FFD60A', fg: '#2B2400', v: function (v) { return v + ' texts in a row'; } },
    photos: { name: 'Photo Sharer', ic: 'photo', bg: 'var(--green)', fg: 'var(--green-ink)', v: function (v) { return n(v) + ' sent'; } }
  };
  var TAP = { 2000: '❤️', 2001: '👍', 2002: '👎', 2003: '😂', 2004: '‼️', 2005: '❓' };
  var CLOCK = { early_bird: 'an early bird', nine_to_five: 'a daytime texter', evening: 'an evening texter', night_owl: 'a night owl' };

  function typeVisual(id, big) {
    var cls = big ? ' huge' : '';
    if (id === 'do_not_disturb') return '<div class="bub typing' + cls + ' pop" style="background:#5E5CE6;color:#fff;align-items:center">' + IC.moon.replace(/width="18" height="18"/, 'width="40" height="40"') + '</div>';
    if (id === 'instant_reply') return '<div class="col pop"><div class="bub me" style="font-size:26px;font-weight:800;padding:18px 26px">On it!</div><p class="receipt">Delivered</p></div>';
    if (id === 'left_on_read') return '<div class="col pop"><div class="bub" style="font-size:22px;padding:18px 24px">you up?</div><p class="receipt left">Read 2:14 AM</p></div>';
    return '<div class="bub typing' + cls + ' pop" aria-label="Typing indicator"><i></i><i></i><i></i></div>';
  }

  // ---------- slides ----------
  // Each slide gets its own iOS color (see the t-* themes in app.css).
  var S = [];
  function slide(id, ok, html, opts) { if (ok) S.push({ id: id, html: html, opts: opts || {} }); }
  function icon(name, px) { return IC[name].replace(/width="\d+" height="\d+"/, 'width="' + px + '" height="' + px + '"'); }
  var ELL = 'min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap';

  // 1. Intro: your first text of the year, shown the way Messages would show it
  (function () {
    var f = avail(D.intro) && D.intro.first_sent;
    if (!f) return;
    var said = M.text_mode && f.text;
    slide('intro', true,
      '<h1 class="h1 xl pop">Your ' + YEAR + '<br>in texts</h1>' +
      '<p class="sub mt14 pop">It started with your first text of the year:</p>' +
      '<div class="card col mt32 pop" style="padding:24px 24px 20px;gap:10px">' +
        '<div class="col gap8" style="align-items:center">' + avatar(f.person, 64, false) +
          '<p style="font-size:17px;font-weight:700;max-width:100%;' + ELL + '">' + esc(nameOf(f.person)) + '</p></div>' +
        '<p class="stamp mt6">' + esc(dateLabel(f.at)) + ' at ' + esc(timeLabel(f.at)) + '</p>' +
        (said ? '<div class="bub me pop" style="animation-delay:.6s;font-size:22px;max-width:88%">' + esc(f.text) + '</div><p class="receipt pop" style="animation-delay:.9s">Delivered</p>'
              : '<div class="bub me pop" style="animation-delay:.6s">Your first text of the year</div>') +
      '</div>',
      { theme: 'blue' });
  })();

  // 2. The big number: one number, one line, then who sent what
  (function () {
    var t = D.totals;
    if (!avail(t)) return;
    var line = n(Math.round(num(t.per_day))) + ' a day';
    if (t.change_pct != null) line += num(t.change_pct) >= 0 ? ', up ' + num(t.change_pct) + '% from ' + (YEAR - 1) : ', down ' + Math.abs(num(t.change_pct)) + '% from ' + (YEAR - 1);
    slide('total', true,
      '<p class="lbl pop" style="font-size:15px">Texts sent and received in ' + YEAR + '</p>' +
      '<p class="mega num mt14 pop" data-fit="56">' + cnt(t.total) + '</p>' +
      '<p class="sub mt18 pop" style="font-size:22px;color:var(--ink);font-weight:600">' + esc(line) + '</p>' +
      '<div class="duo mt32 pop">' +
        '<div><p class="big num">' + cnt(t.sent) + '</p><p class="sub">sent by you</p></div>' +
        '<div><p class="big num">' + cnt(t.received) + '</p><p class="sub">sent to you</p></div>' +
      '</div>',
      { theme: 'green' });
  })();

  // 2b. Your busiest day
  (function () {
    var bd = avail(D.totals) && D.totals.busiest_day;
    if (!bd || !bd.date) return;
    slide('busiest', true,
      '<p class="lbl pop" style="font-size:15px">Your busiest day</p>' +
      '<p class="mega mt14 pop" data-fit="56">' + esc(dateLabel(bd.date)) + '</p>' +
      '<p class="big mt18 pop" style="font-size:40px">' + cnt(bd.count, ' texts') + '</p>' +
      (bd.top_chat ? '<div class="bub mt32 pop">Mostly in <b>' + esc(bd.top_chat) + '</b> 🔥</div>' : ''),
      { theme: 'yellow' });
  })();

  // 3. Top 5
  (function () {
    var tp = D.top_people;
    if (!avail(tp) || !tp.items || !tp.items.length) return;
    var max = Math.max.apply(null, tp.items.map(function (x) { return num(x.exchanged); })) || 1;
    var rows = tp.items.map(function (x, i) {
      var first = i === 0, w = Math.max(6, Math.round(num(x.exchanged) / max * 100));
      return '<div class="rank-row pop' + (first ? ' first' : '') + '">' +
        (first ? '<div class="ringed" style="box-shadow:0 0 0 3px rgba(255,255,255,.9)">' + avatar(x.person, 62, true) + '</div>' : '<div style="margin:0 7px">' + avatar(x.person, 48, false) + '</div>') +
        '<div class="meta"><div class="line"><p class="nm" data-fit="15">' + (i + 1) + '. ' + esc(nameOf(x.person)) + '</p><p class="ct num">' + n(x.exchanged) + '</p></div>' +
        '<div class="pbar" style="width:' + w + '%;opacity:' + (first ? 1 : (0.8 - i * 0.1).toFixed(2)) + '"></div></div></div>';
    }).join('');
    var newIds = {};
    ((D.time_machine && D.time_machine.new_in_top10) || []).forEach(function (p) { if (p && p.id) newIds[p.id] = 1; });
    var fresh = tp.items.filter(function (x) { return x.person && newIds[x.person.id]; })[0];
    slide('top5', true,
      '<h1 class="h1 xl pop">Your top 5</h1><p class="sub mt10 pop">The people you texted most, one-on-one</p>' +
      '<div class="col gap22 mt32">' + rows + '</div>' +
      (fresh ? '<div class="card row gap14 mtauto pop">' + IC.star + '<p style="font-size:16px;line-height:1.35"><b>' + esc(nameOf(fresh.person)) + '</b> wasn’t in your top 10 last year</p></div>' : ''),
      { theme: 'purple' });
  })();

  // 4. Your #1
  (function () {
    var o = D.number_one;
    if (!avail(o)) return;
    var st = o.streak || {}, bd = o.biggest_day || {};
    slide('one', true,
      '<div class="col pop" style="align-items:center"><p class="lbl" style="font-size:15px">Your #1</p>' +
        '<div class="ringed mt18">' + avatar(o.person, 128, true) + '</div></div>' +
      '<h1 class="h1 xl tc mt18 pop" data-fit="40" data-wrap style="' + ELL + '">' + esc(nameOf(o.person)) + '</h1>' +
      '<div class="grid2 mt24">' +
        '<div class="card hi pop"><p class="big num">' + cnt(o.share_of_sent_pct, '%') + '</p><p>of the texts you sent</p></div>' +
        '<div class="card pop"><p class="big num">' + cnt(st.days, ' days') + '</p><p>in a row' + (st.start ? ', ' + esc(dateLabel(st.start)) + '–' + esc(dateLabel(st.end)) : '') + '</p></div>' +
        '<div class="card pop"><p class="big num">' + cnt(o.late_night_pct, '%') + '</p><p>after midnight</p></div>' +
        '<div class="card pop"><p class="big num">' + cnt(bd.count) + '</p><p>texts on ' + esc(dateLabel(bd.date)) + ', your biggest day</p></div>' +
      '</div>' +
      (o.texting_since ? '<div class="bub mt24 pop">Texting since ' + esc(o.texting_since) + '. Still going 💬</div>' : ''),
      { theme: 'pink' });
  })();

  // 5. Group chats: your busiest ones, ranked
  (function () {
    var g = D.groups;
    if (!avail(g) || !g.top) return;
    var list = (g.ranked && g.ranked.length ? g.ranked : [g.top]).slice(0, 5);
    var max = Math.max.apply(null, list.map(function (x) { return num(x.messages); })) || 1;
    var rows = list.map(function (x, i) {
      var first = i === 0, w = Math.max(6, Math.round(num(x.messages) / max * 100));
      return '<div class="rank-row pop' + (first ? ' first' : '') + '"><div class="gnum">' + (i + 1) + '</div>' +
        '<div class="meta"><div class="line"><p class="nm" data-fit="15">' + esc(x.name) + '</p><p class="ct num">' + n(x.messages) + '</p></div>' +
        '<div class="pbar" style="width:' + w + '%;opacity:' + (first ? 1 : (0.8 - i * 0.1).toFixed(2)) + '"></div>' +
        '<p class="gmeta">' + n(x.members) + ' people, ' + num(x.your_share_pct) + '% of it from you</p></div></div>';
    }).join('');
    slide('groups', true,
      '<h1 class="h1 pop" style="font-size:56px">Your group chats</h1><p class="sub mt10 pop">The busiest of the ' + n(g.count_active) + ' you were active in</p>' +
      '<div class="col gap14 mt24">' + rows + '</div>' +
      '<div class="card mt24 pop"><p style="font-size:18px;line-height:1.35"><b>' + num(g.group_share_of_sent_pct) + '%</b> of the texts you sent went to group chats</p></div>',
      { theme: 'orange' });
  })();

  // 5b. Your top group: who talks the most in there? The top 3, and where you land.
  (function () {
    var g = D.groups;
    if (!avail(g) || !g.top) return;
    var t = g.top, lb = t.leaderboard || [], you = num(t.your_rank);
    function row(x) {
      var me = x.person === 'self';
      var nm = me ? 'You' : x.person ? nameOf(x.person) : 'Not in your contacts';
      var medal = ['🥇', '🥈', '🥉'][num(x.rank) - 1];
      return '<div class="lb-row pop' + (me ? ' me' : '') + '"><p class="lb-rank num' + (medal ? ' medal' : '') + '">' + (medal || num(x.rank)) + '</p>' +
        avatar(x.person || null, 44, me) +
        '<p class="grow" style="font-size:19px;font-weight:700;' + ELL + '">' + esc(nm) + '</p>' +
        '<div class="col" style="align-items:flex-end;flex:none"><p class="num" style="font-size:21px;font-weight:800">' + num(x.pct) + '%</p>' +
        '<p class="lb-sub num">' + n(x.messages) + ' texts</p></div></div>';
    }
    var rows = lb.map(function (x, i) {
      var gap = i > 0 && num(x.rank) > num(lb[i - 1].rank) + 1;
      return (gap ? '<p class="lb-gap pop" aria-hidden="true">⋮</p>' : '') + row(x);
    }).join('');
    var line = you === 1 ? 'Me. I’m the biggest yapper 🗣️' : you === 2 ? 'So close to #1 😤' : you <= 3 ? 'Podium finish 🥉' : 'Lurking at #' + you + ' 👀';
    slide('yap', true,
      '<div class="row gap14 pop"><div class="av" style="width:56px;height:56px;flex:none;background:var(--hi);color:var(--hi-ink)">' + icon('group', 28) + '</div>' +
        '<div class="col" style="min-width:0"><p class="lbl">Your #1 group chat</p><p class="sub" style="font-size:15px">' + n(t.messages) + ' texts with ' + n(t.members) + ' people</p></div></div>' +
      '<h1 class="h1 mt14 pop" data-fit="26" style="font-size:46px;' + ELL + '">' + esc(t.name) + '</h1>' +
      (lb.length
        ? '<p class="lbl mt24 pop">Who talks the most</p><div class="col gap8 mt10">' + rows + '</div>' +
          '<div class="bub me mtauto pop" style="align-self:flex-end;font-weight:700">' + esc(line) + '</div>'
        : '<div class="col gap10 mt32"><div class="bub pop">So who talks the most in here?</div>' +
          '<div class="bub me pop">' + (you === 1 ? 'Me. I’m the biggest yapper 🗣️' : 'I’m the ' + esc(ordinal(you)) + ' biggest yapper') + '</div>' +
          '<p class="receipt pop">' + num(t.your_share_pct) + '% of the chat is you</p></div>'),
      { theme: 'mint' });
  })();

  // 6. Your clock + texting map
  (function () {
    var c = D.clock;
    if (!avail(c) || !c.hours) return;
    var mx = Math.max.apply(null, c.hours) || 1;
    var bars = c.hours.map(function (v, h) { return '<i class="' + (h === c.peak_hour ? 'peak' : '') + '" style="height:' + Math.max(2, Math.round(num(v) / mx * 100)) + '%;animation-delay:' + (h * 18) + 'ms"></i>'; }).join('');
    slide('clock', true,
      '<h1 class="h1 pop" style="font-size:56px">You’re ' + esc(CLOCK[c.label] || 'a texter') + '</h1>' +
      '<p class="sub mt14 pop">Your busiest hour is <b style="color:var(--accent)">' + esc(hourLabel(c.peak_hour)) + '</b>, and ' + num(c.late_night_pct) + '% of your texts come after midnight.</p>' +
      '<div class="mt32 pop"><div class="hours" style="height:240px">' + bars + '</div><div class="axis"><span>12 AM</span><span>6 AM</span><span>12 PM</span><span>6 PM</span><span>11 PM</span></div></div>',
      { theme: 'night' });
  })();

  // 7. Reply speed
  (function () {
    var r = D.replies;
    if (!avail(r)) return;
    var parts = [];
    if (r.fastest_to_you) parts.push('<div class="bub pop"><b>' + esc(nameOf(r.fastest_to_you.person)) + '</b> replies to you in ' + esc(dur(r.fastest_to_you.median_sec)) + ' ⚡</div><p class="receipt left pop">Fastest to you</p>');
    if (r.you_fastest_to) parts.push('<div class="bub me pop">I reply to <b>' + esc(nameOf(r.you_fastest_to.person)) + '</b> in ' + esc(dur(r.you_fastest_to.median_sec)) + '</div><p class="receipt pop">Your fastest</p>');
    if (r.you_slowest_to) parts.push('<div class="bub pop"><b>' + esc(nameOf(r.you_slowest_to.person)) + '</b> usually waits ' + esc(dur(r.you_slowest_to.median_sec)) + ' for you 🐢</div><p class="receipt left pop">Your slowest</p>');
    slide('replies', true,
      '<p class="lbl pop">Your usual reply time</p>' +
      '<p class="mega mt10 pop" data-fit="48" style="font-size:104px;letter-spacing:-4px">' + esc(dur(r.your_median_sec)) + '</p>' +
      '<p class="sub mt10 pop">When a text comes in after a quiet stretch, not mid-conversation</p>' +
      '<div class="col gap8 mt32">' + parts.join('') + '</div>',
      { theme: 'cyan' });
  })();

  // 7b, 7c. Left on read: one slide each way. Only conversations someone started count, so a
  // chat that just ended doesn't look like being ignored.
  function onReadSlide(id, list, title, sub, bubble, theme) {
    if (!list || !list.length) return;
    var a = list[0];
    var rest = list.slice(1, 3).map(function (x) {
      return '<div class="row gap14 pop">' + avatar(x.person, 46, false) +
        '<p class="grow" style="font-size:20px;font-weight:700;' + ELL + '">' + esc(nameOf(x.person)) + '</p>' +
        '<div class="col" style="align-items:flex-end;flex:none"><p class="num" style="font-size:24px;font-weight:800">' + num(x.pct) + '%</p>' +
        '<p class="sub" style="font-size:13px">' + n(x.ignored) + ' of ' + n(x.openers) + '</p></div></div>';
    }).join('');
    slide(id, true,
      '<h1 class="h1 pop" style="font-size:56px">' + title + '</h1><p class="sub mt10 pop">' + sub + '</p>' +
      '<div class="card hi col mt24 pop" style="align-items:center;padding:24px 20px">' +
        '<div class="ringed">' + avatar(a.person, 96, false) + '</div>' +
        '<p class="mt10" style="font-size:26px;font-weight:800;max-width:100%;' + ELL + '">' + esc(nameOf(a.person)) + '</p>' +
        '<p class="mega num" style="font-size:96px;margin-top:4px">' + cnt(a.pct, '%') + '</p>' +
        '<p style="font-size:16px;font-weight:600">' + n(a.ignored) + ' of ' + n(a.openers) + ' went unanswered</p>' +
      '</div>' +
      (rest ? '<div class="col gap14 mt24">' + rest + '</div>' : '') +
      bubble,
      { theme: theme });
  }
  (function () {
    var r = D.replies;
    if (!avail(r)) return;
    onReadSlide('onread-them', r.left_you_on_read, 'Who leaves you on read',
      'Conversations you started that got no reply for a day',
      '<div class="col mtauto"><div class="bub me pop" style="align-self:flex-end">hello??</div><p class="receipt pop">Read</p></div>', 'purple');
    onReadSlide('onread-you', r.you_left_on_read, 'Who you leave on read',
      'Conversations they started that you didn’t answer for a day',
      '<div class="col mtauto"><div class="bub pop">you alive?</div><p class="receipt left pop">Read</p></div>', 'pink');
  })();

  // 8. Who texts first
  (function () {
    var s = D.starts;
    if (!avail(s)) return;
    var rows = (s.by_person || []).slice().sort(function (a, b) { return num(b.you_start_pct) - num(a.you_start_pct); }).map(function (x) {
      var p = Math.max(0, Math.min(100, num(x.you_start_pct)));
      return '<div class="col gap8 pop"><div class="row" style="justify-content:space-between;font-size:16px"><span style="' + ELL + '"><b>' + esc(nameOf(x.person)) + '</b></span><span class="muted" style="flex:none;margin-left:10px">you start ' + p + '%</span></div><div class="split"><i style="width:' + p + '%"></i></div></div>';
    }).join('');
    slide('starts', true,
      '<h1 class="h1 pop">Who texts first</h1>' +
      '<div class="row gap18 mt18 pop"><p class="mega num" style="font-size:112px;flex:none;overflow:visible;padding-right:6px">' + cnt(s.your_pct, '%') + '</p><p class="sub" style="color:var(--ink);font-size:22px;font-weight:700;line-height:1.25">of the time,<br>it’s you</p></div>' +
      '<div class="col gap18 mt24">' + rows + '</div>' +
      (s.most_double_texted ? '<div class="col mtauto"><div class="bub me pop" style="align-self:flex-end">I double-texted <b>' + n(s.double_texts) + '</b> times</div>' +
        '<p class="receipt pop">' + n(s.most_double_texted.count) + ' of them to ' + esc(nameOf(s.most_double_texted.person)) + '</p></div>' : ''),
      { theme: 'red' });
  })();

  // 9. Tapbacks
  (function () {
    var t = D.tapbacks;
    if (!avail(t)) return;
    var top = t.your_top || {};
    var cells = Object.keys(t.by_type_sent || {}).map(function (k) {
      var e = k === '2006' ? (top.type === 2006 ? top.emoji : '✨') : TAP[k];
      return { k: k, e: e || '•', c: num(t.by_type_sent[k]) };
    }).sort(function (a, b) { return b.c - a.c; }).slice(0, 6).map(function (x) {
      return '<div class="tap pop' + (String(top.type) === x.k ? ' mine' : '') + '"><span class="e">' + esc(x.e) + '</span><span class="c num">' + n(x.c) + '</span></div>';
    }).join('');
    slide('taps', true,
      '<h1 class="h1 xl pop">Tapbacks</h1><p class="sub mt10 pop">' + n(t.sent_total) + ' sent and ' + n(t.received_total) + ' received</p>' +
      '<div class="row gap18 mt24 pop"><div class="bub" style="padding:20px 24px;background:#fff"><span class="emoji-hero">' + esc(top.emoji || TAP[top.type] || '❤️') + '</span></div><div class="col gap6"><p class="big num" style="font-size:48px">' + cnt(top.count) + '</p><p class="sub">times, your go-to reaction</p></div></div>' +
      '<div class="taps mt24">' + cells + '</div>' +
      (t.biggest_fan ? '<div class="card mtauto pop row gap14">' + icon('heart', 26) + '<p style="font-size:16px;line-height:1.35"><b>' + esc(nameOf(t.biggest_fan.person)) + '</b> loved your texts ' + n(t.biggest_fan.count) + ' times. Your biggest fan.</p></div>' : ''),
      { theme: 'berry' });
  })();

  // 10. Texting type + badges
  (function () {
    var p = D.persona;
    if (!avail(p)) return;
    var T = TYPES[p.type] || TYPES.typing;
    var badges = (p.badges || []).map(function (b) {
      var B = BADGES[b.id];
      if (!B) return '';
      return '<div class="badge pop"><div class="ic" style="background:' + B.bg + ';color:' + B.fg + '">' + IC[B.ic] + '</div><div class="col"><b>' + B.name + '</b><span class="v">' + esc(B.v(b.value)) + '</span></div></div>';
    }).join('');
    slide('type', true,
      '<p class="lbl pop" style="font-size:15px">Your texting type is</p>' +
      '<div class="mt18 col">' + typeVisual(p.type, true) + '</div>' +
      '<h1 class="h1 xl mt18 pop">' + esc(T.name) + '</h1>' +
      '<p class="mt10 pop" style="font-size:19px;line-height:1.4;color:var(--ink2)">' + esc(T.line) + '</p>' +
      '<div class="grid2 mt24">' +
        '<div class="card hi pop"><p class="big num">' + cnt(p.texts_first_pct, '%') + '</p><p>of the time, you text first</p></div>' +
        '<div class="card pop"><p class="big num">' + esc(dur(p.reply_median_sec)) + '</p><p>is your usual reply time</p></div>' +
      '</div>' +
      (badges ? '<div class="col gap8 mt24">' + badges + '</div>' : ''),
      { theme: 'blue' });
  })();

  // 11. Texting Twin
  (function () {
    var t = D.twin;
    if (!avail(t)) return;
    function trait(x) {
      var L = { lol: '“lol”', lmao: '“lmao”', haha: '“haha”', skull: 'with 💀', sob: 'with 😭' };
      switch (x.id) {
        case 'laugh': return x.value === 'skull' || x.value === 'sob' ? 'We both laugh ' + L[x.value] : 'We both say ' + (L[x.value] || 'lol');
        case 'emoji': return 'Same favorite emoji: ' + x.value;
        case 'lowercase': return 'we both type in lowercase';
        case 'capitals': return 'We both start with a capital letter';
        case 'bursts': return 'We both send texts in bursts';
        case 'one_text': return 'We both say it all in one text';
        case 'short': return 'We both keep it short';
        case 'long': return 'We both write paragraphs';
        case 'fast': return 'We both reply in under 2 min';
        case 'slow': return 'We both take our time replying';
        case 'periods': return 'We both end texts with a period.';
      }
      return '';
    }
    var traits = (t.shared || []).map(trait).filter(Boolean);
    var me = { id: 'self', initials: M.owner_name ? String(M.owner_name).slice(0, 1).toUpperCase() : 'Me', hue: 210 };
    slide('twin', true,
      '<h1 class="h1 xl tc pop">Your Texting Twin</h1><p class="sub tc mt10 pop">The person who texts the most like you</p>' +
      '<div class="row mt32 pop" style="justify-content:center">' +
        '<div class="ringed" style="margin-right:-20px;position:relative;z-index:1">' + avatar(me, 120, true) + '</div>' +
        '<div class="ringed">' + avatar(t.person, 120, false) + '</div>' +
      '</div>' +
      '<p class="h1 tc mt24 pop" data-fit="28" style="' + ELL + '">' + esc(nameOf(t.person)) + '</p>' +
      '<div class="row mt14 pop" style="justify-content:center"><span class="chip solid" style="font-size:20px;padding:10px 20px">' + cnt(t.match_pct, '% match') + '</span></div>' +
      '<div class="col gap8 mt32"><div class="bub pop">What do we have in common?</div>' +
        (traits.length ? traits : ['Pretty much the same texting style']).map(function (x) { return '<div class="bub me pop">' + esc(x) + '</div>'; }).join('') + '</div>',
      { theme: 'mint' });
  })();

  // 12. Time Machine (who's new)
  (function () {
    var t = D.time_machine;
    if (!avail(t)) return;
    var all = t.new_in_top10 || [], extra = all.length > 5 ? all.length - 4 : 0;
    var rows = all.slice(0, extra ? 4 : 5).map(function (p) {
      return '<div class="row gap14 pop">' + avatar(p, 48, false) + '<p class="grow" data-fit="15" style="font-size:21px;font-weight:700;' + ELL + '">' + esc(nameOf(p)) + '</p><span class="chip solid">New</span></div>';
    }).join('') + (extra ? '<p class="sub pop" style="padding-left:62px">and ' + extra + ' more</p>' : '');
    var c = t.biggest_climber;
    slide('new', true,
      '<h1 class="h1 xl pop">New this year</h1><p class="sub mt10 pop">In your ' + YEAR + ' top 10, but not in ' + (YEAR - 1) + '’s</p>' +
      '<div class="col gap14 mt32">' + (rows || '<p class="sub pop">Same crew as last year. Loyal.</p>') + '</div>' +
      (c ? '<div class="bub me mt32 pop">Biggest climber: <b>' + esc(nameOf(c.person)) + '</b>, ' + (c.from == null ? 'from nowhere' : 'from #' + num(c.from)) + ' to #' + num(c.to) + ' 📈</div>' : '') +
      (t.years_of_history ? '<p class="sub mt24 pop">This Mac holds ' + num(t.years_of_history) + ' years of your texts.</p>' : ''),
      { theme: 'yellow' });
  })();

  // 13. Your camera roll: how much you shared, which way it flows, and who sends you the most
  (function () {
    var a = D.attachments;
    if (!avail(a)) return;
    var sent = num(a.photos_sent) + num(a.videos_sent), got = num(a.photos_received) + num(a.videos_received), all = sent + got;
    var days = Math.max(1, Math.round((Date.parse(String(M.window_end).slice(0, 10)) - Date.parse(String(M.window_start).slice(0, 10))) / 864e5) + 1);
    var perDay = all / days, perDayTxt = perDay >= 1.5 ? n(Math.round(perDay)) + ' a day' : perDay >= 0.2 ? 'about ' + n(Math.round(perDay * 7)) + ' a week' : '';
    var flow = '';
    if (sent && got) {
      var r = got / sent;
      flow = r >= 1.3 ? 'For every one you send, you get ' + (r >= 2 ? Math.round(r) : r.toFixed(1)) + ' back'
        : r <= 1 / 1.3 ? 'You send ' + (1 / r >= 2 ? Math.round(1 / r) : (1 / r).toFixed(1)) + '× more than you get back'
        : 'You send about as many as you get';
    }
    // a little camera roll: abstract "photos" (sunsets, sea, grass, city lights), with videos
    // marked the way Photos marks them, in proportion to how many videos you shared
    var looks = [['#FF9A5A', '#FF4E6A'], ['#5AC8FA', '#0A6CF5'], ['#7BE495', '#2E9E5B'], ['#FFD86B', '#FF8A3D'],
                 ['#C49BFF', '#6A3DE8'], ['#2C3E70', '#0B1230'], ['#FFC3D8', '#FF6FA3'], ['#9FE7F5', '#3FA7C4']];
    var vids = num(a.videos_sent) + num(a.videos_received), vidTiles = all ? Math.min(6, Math.max(vids ? 1 : 0, Math.round(vids / all * 24))) : 0;
    var roll = '';
    for (var k = 0; k < 24; k++) {
      var lk = looks[(k * 5 + (k >> 3)) % looks.length], vid = vidTiles && k % Math.floor(24 / vidTiles) === 3;
      roll += '<i style="--k:' + k + ';background:linear-gradient(' + (135 + (k % 4) * 30) + 'deg,' + lk[0] + ',' + lk[1] + ')">' +
        (vid ? '<span class="vid">▶ 0:' + (10 + (k * 7) % 49) + '</span>' : '') + '</i>';
    }
    var extras = [[a.links_sent, 'links sent'], [a.voice_memos_sent, 'voice memos sent'], [a.videos_sent, 'videos sent']]
      .filter(function (x) { return num(x[0]) > 0; }).map(function (x) { return '<span class="chip"><b class="num">' + n(x[0]) + '</b> ' + x[1] + '</span>'; }).join('');
    var ts = a.top_sharer;
    slide('media', true,
      '<p class="lbl pop">Your camera roll</p>' +
      '<p class="mega num mt10 pop" data-fit="56" style="font-size:112px">' + cnt(all) + '</p>' +
      '<p class="sub pop" style="font-size:20px;color:var(--ink);font-weight:600">photos and videos shared' + (perDayTxt ? ', ' + perDayTxt : '') + '</p>' +
      '<div class="roll mt18 pop">' + roll + '</div>' +
      (sent && got ? '<div class="mt18 pop"><div class="row" style="justify-content:space-between;font-size:15px;font-weight:700"><span>' + n(sent) + ' sent</span><span>' + n(got) + ' received</span></div>' +
        '<div class="ratio mt6"><b style="width:' + Math.round(sent / all * 100) + '%"></b></div>' +
        (flow ? '<p class="sub mt6" style="font-size:15px">' + esc(flow) + '</p>' : '') + '</div>' : '') +
      (extras ? '<div class="row gap8 mt14 pop" style="flex-wrap:wrap">' + extras + '</div>' : '') +
      (ts ? '<div class="card hi row gap14 mtauto pop" style="padding:14px 18px">' + avatar(ts.person, 52, false) +
        '<div class="col" style="min-width:0"><p style="font-size:13px;font-weight:700;text-transform:uppercase;letter-spacing:.6px;opacity:.75">Your personal photographer</p>' +
        '<p style="font-size:17px;line-height:1.3;' + ELL + '"><b>' + esc(nameOf(ts.person)) + '</b> sent you ' + n(ts.photos) + ' photos and videos</p></div></div>' : ''),
      { theme: 'purple' });
  })();

  // 14. Words (text mode only)
  (function () {
    var w = D.words;
    if (!avail(w) || !M.text_mode) return;
    var emo = (w.top_emoji || []).map(function (e) { return '<div class="tap pop"><span class="e">' + esc(e.emoji) + '</span><span class="c num">' + n(e.count) + '</span></div>'; }).join('');
    var L = w.laughs || {};
    var laughs = [['lol', L.lol], ['lmao', L.lmao], ['haha', L.haha], ['💀', L.skull], ['😭', L.sob]].filter(function (x) { return x[1]; })
      .map(function (x) { return '<span class="chip">' + esc(x[0]) + ' <b class="num">' + n(x[1]) + '</b></span>'; }).join('');
    var sl = w.slang || [], sg = sl[0], lg = w.longest;
    var more = sl.slice(1, 5).map(function (x) { return '<span class="chip">' + esc(x.word) + ' <b class="num">' + n(x.count) + '</b></span>'; }).join('');
    slide('words', true,
      '<h1 class="h1 xl pop">Your words</h1>' +
      (sg ? '<div class="col gap6 mt24"><div class="bub me pop" style="font-size:44px;font-weight:900;padding:16px 26px;letter-spacing:-1px">' + esc(sg.word) + '</div><p class="receipt pop">Your top slang</p></div>' +
        '<p class="sub mt10 pop">You said it ' + n(sg.count) + ' times this year.</p>' +
        (more ? '<div class="row gap8 mt10 pop" style="flex-wrap:wrap">' + more + '</div>' : '') : '') +
      (emo ? '<p class="lbl mt24 pop">Top emoji</p><div class="taps mt10" style="grid-template-columns:repeat(5,minmax(0,1fr))">' + emo + '</div>' : '') +
      (laughs ? '<p class="lbl mt24 pop">How you laugh</p><div class="row gap8 mt10 pop" style="flex-wrap:wrap">' + laughs + '</div>' : '') +
      (lg ? '<div class="card mtauto pop"><p style="font-size:16px;line-height:1.4">Your longest text was <b>' + n(lg.chars) + ' characters</b>, to ' + esc(nameOf(lg.person)) + ' on ' + esc(dateLabel(lg.date)) + '.</p></div>' : ''),
      { theme: 'green' });
  })();

  // 15. Share card
  var hideNames = false;
  // "Maya C.": first name and last initial. Unknown numbers stay as the masked number.
  function shortName(p) {
    if (!p || typeof p !== 'object') return nameOf(p);
    var nm = String(p.name || '').trim(), ini = String(p.initials || '');
    if (!p.known || !nm) return nm || 'Someone';
    var parts = nm.split(/\s+/);
    if (parts.length > 1) return parts[0] + ' ' + parts[parts.length - 1].charAt(0).toUpperCase() + '.';
    if (ini.length >= 2 && ini.charAt(0).toUpperCase() === nm.charAt(0).toUpperCase()) return nm + ' ' + ini.charAt(ini.length - 1).toUpperCase() + '.';
    return nm;
  }
  // The small stats on the card's right side: up to four that this year's data has.
  function shareStats() {
    var out = [];
    if (!hideNames && avail(D.groups) && D.groups.top) out.push(['#1 group chat', D.groups.top.name]);
    if (avail(D.replies)) out.push(['Usual reply time', dur(D.replies.your_median_sec)]);
    var w = avail(D.words) ? D.words : {};
    if (w.slang && w.slang[0]) out.push(['Top slang', w.slang[0].word]);
    if (w.top_emoji && w.top_emoji[0]) out.push(['Top emoji', w.top_emoji[0].emoji]);
    if (out.length < 4 && avail(D.starts)) out.push(['You text first', num(D.starts.your_pct) + '%']);
    return out.slice(0, 4);
  }
  function shareNames() {
    var items = (D.top_people && D.top_people.items) || [];
    if (!avail(D.top_people)) return [];
    return items.slice(0, 5).map(function (x, i) { return (i + 1) + ' ' + (hideNames ? dotted(x.person) : shortName(x.person)); });
  }
  (function () {
    var p = avail(D.persona) ? D.persona : {}, T = TYPES[p.type];
    var hasTop = shareNames().length > 0;
    slide('share', true,
      '<p class="sub tc pop" style="font-weight:600">That’s a wrap. Your year on one card:</p>' +
      '<div class="share-card mt14 pop">' +
        '<div class="row" style="justify-content:space-between;font-size:13px;font-weight:600"><p>' + YEAR + ' Wrapped</p><p>iMessage</p></div>' +
        '<p class="lbl" style="margin-top:22px">Texts in ' + YEAR + '</p>' +
        '<p class="num" data-fit="36" style="font-family:var(--display);font-weight:900;font-size:68px;line-height:1.05;letter-spacing:-2px;white-space:nowrap;overflow:hidden">' + n(D.totals && D.totals.total) + '</p>' +
        (T ? '<p class="lbl" style="margin-top:16px">Texting type</p>' +
        '<p data-fit="26" style="margin:2px 0 0;font-family:var(--display);font-weight:900;font-size:40px;line-height:1.1;letter-spacing:-1.2px;white-space:nowrap;overflow:hidden">' + esc(T.name) + '</p>' : '') +
        '<div class="grid2" style="gap:14px;margin-top:20px">' +
          (hasTop ? '<div style="min-width:0"><p class="lbl" style="margin-bottom:6px">Top 5</p><p id="share-names" style="font-size:16px;line-height:1.55;font-weight:600"></p></div>' : '') +
          '<div class="col gap10" id="share-stats" style="min-width:0"></div>' +
        '</div>' +
      '</div>' +
      '<div class="controls mt18 live pop">' +
        '<label class="toggle"><input type="checkbox" id="hide-names"> Initials only</label>' +
        '<button type="button" class="btn" id="save-png">' + (NATIVE ? SHARE_IC + ' Share image' : 'Save image') + '</button>' +
      '</div>' +
      '<p class="sub mt10 pop" id="save-note" style="text-align:center;font-size:13px">' + (NATIVE ? 'Send it or save it. Nothing leaves your Mac unless you share it.' : 'Saves to your Downloads folder. Nothing is uploaded.') + '</p>' +
      (NATIVE ? '<div class="endlink live"><button type="button" class="link" id="uninstall">Done with it? Uninstall iMessage Wrapped</button></div>' : ''),
      { last: true, theme: 'ink' });
  })();

  // ---------- PNG export (drawn by hand on a canvas, no network, no foreignObject) ----------
  function rectOf(el) { var r = el.getBoundingClientRect(); return { x: r.left, y: r.top, w: r.width, h: r.height }; }
  function savePng(mode) {
    var W = 1080, H = 1920, cv = document.createElement('canvas');
    cv.width = W; cv.height = H;
    var x = cv.getContext('2d');
    var FONT = '-apple-system, BlinkMacSystemFont, "SF Pro Display", "Helvetica Neue", sans-serif';
    function txt(s, X, Y, size, weight, color, align) { x.font = weight + ' ' + size + 'px ' + FONT; x.fillStyle = color; x.textAlign = align || 'left'; x.fillText(s, X, Y); }
    // shrink to fit a width, then cut with an ellipsis if it still doesn't fit
    function fitTxt(s, X, Y, maxW, size, minSize, weight, color, align) {
      s = String(s);
      for (; size > minSize; size -= 2) { x.font = weight + ' ' + size + 'px ' + FONT; if (x.measureText(s).width <= maxW) break; }
      x.font = weight + ' ' + size + 'px ' + FONT;
      if (x.measureText(s).width > maxW) { while (s.length > 1 && x.measureText(s + '…').width > maxW) s = s.slice(0, -1); s = s.trim() + '…'; }
      txt(s, X, Y, size, weight, color, align);
    }
    function rr(X, Y, w, h, r) { x.beginPath(); if (x.roundRect) x.roundRect(X, Y, w, h, r); else x.rect(X, Y, w, h); }
    x.fillStyle = '#000'; x.fillRect(0, 0, W, H);
    var cx = 60, cy = 260, cw = 960, ch = 1320;
    var grad = x.createLinearGradient(cx, cy, cx + cw * 0.55, cy + ch);
    grad.addColorStop(0, '#47A3FF'); grad.addColorStop(0.45, '#0A6CF5'); grad.addColorStop(1, '#5B35E6');
    x.fillStyle = grad; rr(cx, cy, cw, ch, [84, 84, 84, 28]); x.fill();
    txt(YEAR + ' Wrapped', cx + 56, cy + 84, 36, 600, '#fff');
    txt('iMessage', cx + cw - 56, cy + 84, 36, 600, '#fff', 'right');
    var p = avail(D.persona) ? D.persona : {}, T = TYPES[p.type];
    txt('TEXTS IN ' + YEAR, cx + 56, cy + 200, 34, 600, '#fff');
    fitTxt(n(D.totals && D.totals.total), cx + 50, cy + 340, cw - 106, 150, 80, 900, '#fff');
    if (T) { txt('TEXTING TYPE', cx + 56, cy + 450, 34, 600, '#fff'); fitTxt(T.name, cx + 52, cy + 560, cw - 108, 96, 56, 900, '#fff'); }
    var names = shareNames(), stats = shareStats(), rx = names.length ? cx + 520 : cx + 56, colW = cx + cw - 56 - rx;
    var gy = T ? cy + 700 : cy + 560;
    if (names.length) {
      txt('TOP 5', cx + 56, gy, 34, 600, '#fff');
      // one size for the whole list, so the names line up
      var nW = rx - cx - 56 - 32, nSize = 44;
      for (; nSize > 32; nSize -= 2) { x.font = '600 ' + nSize + 'px ' + FONT; if (names.every(function (s) { return x.measureText(s).width <= nW; })) break; }
      names.forEach(function (s, i) { fitTxt(s, cx + 56, gy + 72 + i * 64, nW, nSize, nSize, 600, '#fff'); });
    }
    stats.forEach(function (st, i) {
      var y = gy + i * 140;
      txt(st[0].toUpperCase(), rx, y, 30, 600, '#fff');
      fitTxt(st[1], rx, y + 62, colW, 46, 30, 700, '#fff');
    });
    // footer: where friends can get their own
    x.font = '500 40px ' + FONT; var a1 = 'Get yours at ', w1 = x.measureText(a1).width;
    x.font = '700 40px ' + FONT; var w2 = x.measureText(SITE).width;
    txt(a1, (W - w1 - w2) / 2, cy + ch + 140, 40, 500, '#8E8E93');
    txt(SITE, (W - w1 - w2) / 2 + w1, cy + ch + 140, 40, 700, '#fff');
    var fname = 'imessage-wrapped-' + YEAR + '.png';
    if (NATIVE) {
      var btn = document.getElementById('save-png');
      post({ cmd: mode === 'share' ? 'share' : 'save', data: cv.toDataURL('image/png'), name: fname, anchor: btn ? rectOf(btn) : null });
      return;
    }
    cv.toBlob(function (blob) {
      if (!blob) return;
      var url = URL.createObjectURL(blob), a = document.createElement('a');
      a.href = url; a.download = 'imessage-wrapped-' + YEAR + '.png';
      document.body.appendChild(a); a.click(); a.remove();
      setTimeout(function () { URL.revokeObjectURL(url); }, 2000);
      var note = document.getElementById('save-note');
      if (note) note.textContent = 'Saved to Downloads as imessage-wrapped-' + YEAR + '.png';
    }, 'image/png');
  }

  // ---------- build DOM ----------
  var ARW_L = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg>';
  var ARW_R = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 5l7 7-7 7"/></svg>';
  phone.innerHTML =
    '<div class="top" id="top"><div class="bars" id="bars"></div><div class="hdr"><p class="brand">' + YEAR + ' Wrapped</p><p class="muted">iMessage</p></div></div>' +
    '<button type="button" class="nav prev" tabindex="-1" aria-label="Previous slide"></button>' +
    '<button type="button" class="nav next" tabindex="-1" aria-label="Next slide"></button>' +
    S.map(function (s, i) { return '<section class="slide t-' + (s.opts.theme || 'blue') + '" data-i="' + i + '" aria-hidden="true">' + s.html + '</section>'; }).join('') +
    '<div class="arrows" id="arrows"><button type="button" class="arw prev" id="arw-prev" aria-label="Previous slide">' + ARW_L + '</button>' +
    (NATIVE ? '<button type="button" class="arw-share" id="arw-share" aria-label="Share this slide">' + SHARE_IC + '<span>Share</span></button>' : '') +
    '<button type="button" class="arw next" id="arw-next" aria-label="Next slide">' + ARW_R + '</button>' +
    '<p class="snapurl" aria-hidden="true">Get yours at <b>' + SITE + '</b></p></div>';
  var slides = phone.querySelectorAll('.slide');
  Array.prototype.forEach.call(slides, function (el) {
    Array.prototype.forEach.call(el.querySelectorAll('.pop'), function (p, i) { p.style.setProperty('--i', i); });
  });
  // shrink-to-fit pass, once: the stage is always laid out at the same size (see .phone in app.css)
  Array.prototype.forEach.call(phone.querySelectorAll('[data-fit]'), function (el) {
    var min = num(el.getAttribute('data-fit')) || 14, fs = parseFloat(getComputedStyle(el).fontSize), guard = 60;
    while (el.scrollWidth > el.clientWidth + 1 && fs - 2 >= min && guard--) { fs -= 2; el.style.fontSize = fs + 'px'; }
    // still too long: let it wrap onto two lines instead of cutting the name off
    if (el.scrollWidth > el.clientWidth + 1 && el.hasAttribute('data-wrap')) { el.style.whiteSpace = 'normal'; el.style.display = '-webkit-box'; el.style.webkitBoxOrient = 'vertical'; el.style.webkitLineClamp = '2'; el.style.lineHeight = '1.02'; }
  });
  var namesEl = document.getElementById('share-names');
  var statsEl = document.getElementById('share-stats');
  function paintNames() {
    if (namesEl) namesEl.innerHTML = shareNames().map(esc).join('<br>');
    if (statsEl) statsEl.innerHTML = shareStats().map(function (x) {
      return '<div style="min-width:0"><p class="lbl" style="margin-bottom:2px">' + esc(x[0]) + '</p><p style="font-size:19px;font-weight:700;line-height:1.25;' + ELL + '">' + esc(x[1]) + '</p></div>';
    }).join('');
  }
  paintNames();
  var hide = document.getElementById('hide-names');
  if (hide) hide.addEventListener('change', function () { hideNames = hide.checked; paintNames(); });
  var save = document.getElementById('save-png');
  if (save) save.addEventListener('click', function () { savePng('share'); });
  var un = document.getElementById('uninstall');
  if (un) un.addEventListener('click', function () { post({ cmd: 'uninstall' }); });
  window.wrappedSave = function () { if (D) savePng('save'); };
  window.wrappedSaved = function (name) { var note = document.getElementById('save-note'); if (note) note.textContent = 'Saved as ' + name; };

  // ---------- story engine: you move it along (click, the arrow buttons, or the arrow keys) ----------
  var idx = 0;
  var barsEl = document.getElementById('bars'), topEl = document.getElementById('top'), arrowsEl = document.getElementById('arrows');
  var prevB = document.getElementById('arw-prev'), nextB = document.getElementById('arw-next'), shareB = document.getElementById('arw-share');
  // Share this slide: the app takes a picture of it as it is (buttons and progress bars
  // hidden), then opens the Mac share menu next to the button.
  var snapping = false;
  if (shareB) shareB.addEventListener('click', function () {
    if (snapping) return;
    snapping = true;
    var anchor = rectOf(shareB);
    phone.classList.add('snap');
    requestAnimationFrame(function () { requestAnimationFrame(function () {
      post({ cmd: 'shareSlide', name: 'iMessage Wrapped ' + YEAR + ' ' + (idx + 1) + '.png', rect: rectOf(phone), anchor: anchor });
    }); });
    snapTimer = setTimeout(window.wrappedSnapDone, 4000);   // in case the app never answers
  });
  var snapTimer = 0;
  window.wrappedSnapDone = function () { clearTimeout(snapTimer); phone.classList.remove('snap'); snapping = false; };
  function countUp(el) {
    var target = num(el.getAttribute('data-count')), dec = num(el.getAttribute('data-dec')), suf = el.getAttribute('data-suf') || '';
    if (REDUCED || !target) { el.textContent = fmt(target, dec) + suf; return; }
    var t0 = performance.now();
    (function step(now) {
      var k = Math.min(1, (now - t0) / 1100), e = 1 - Math.pow(1 - k, 3);
      el.textContent = fmt(k < 1 ? (dec ? target * e : Math.round(target * e)) : target, dec) + suf;
      if (k < 1) requestAnimationFrame(step);
    })(t0);
  }
  function go(i) {
    if (i < 0 || i >= S.length) return;
    idx = i;
    var th = 't-' + (S[idx].opts.theme || 'blue');
    topEl.className = 'top ' + th;
    arrowsEl.className = 'arrows ' + th;
    barsEl.innerHTML = S.map(function (_, k) { return '<div class="bar' + (k < idx ? ' done' : k === idx ? ' on' : '') + '"><i></i></div>'; }).join('');
    prevB.classList.toggle('off', idx === 0);
    nextB.classList.toggle('off', idx === S.length - 1);
    if (shareB) shareB.classList.toggle('off', idx === S.length - 1);
    Array.prototype.forEach.call(slides, function (el, k) { var on = k === idx; el.classList.toggle('on', on); el.setAttribute('aria-hidden', on ? 'false' : 'true'); });
    Array.prototype.forEach.call(slides[idx].querySelectorAll('[data-count]'), countUp);
  }
  Array.prototype.forEach.call(phone.querySelectorAll('.nav, .arw'), function (btn) {
    var dir = btn.classList.contains('prev') ? -1 : 1;
    btn.addEventListener('click', function () { go(idx + dir); });
  });
  document.addEventListener('keydown', function (e) {
    var tag = (e.target && e.target.tagName) || '';
    if (tag === 'INPUT' || (tag === 'BUTTON' && (e.key === ' ' || e.key === 'Enter'))) return;
    if (e.key === 'ArrowRight' || e.key === ' ' || e.key === 'Enter') { e.preventDefault(); go(idx + 1); }
    else if (e.key === 'ArrowLeft') { e.preventDefault(); go(idx - 1); }
  });

  function fit() {
    var k = Math.min(window.innerWidth / phone.offsetWidth, window.innerHeight / phone.offsetHeight);
    k = window.innerWidth < 500 ? k : Math.min(k * 0.96, 1.25);
    phone.style.transform = 'scale(' + k + ')';
    phone.style.borderRadius = window.innerWidth < 500 ? '0' : '28px';
  }
  window.addEventListener('resize', fit);
  fit();
  go(0);
})();
