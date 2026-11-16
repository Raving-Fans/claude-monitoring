/* Session Deck UI. Bekommt den Zustand von Swift (Deck.render), meldet Aktionen zurueck. */
(function () {
  const bridge = (msg) => { try { window.webkit.messageHandlers.deck.postMessage(msg); } catch (e) { console.log('bridge', msg); } };
  const $ = (s) => document.querySelector(s);
  const list = $('#list'), counts = $('#counts'), deckEl = $('#deck'), toastEl = $('#toast');
  const MINI = new URLSearchParams(location.search).get('mode') === 'mini';
  if (MINI) document.body.classList.add('mini');
  let collapsed = false;
  let state = { now: Date.now() / 1000, sessions: [] };
  let order = [];           // sichtbare Session-IDs in Reihenfolge
  let selected = null;      // ausgewaehlte Session-ID
  let cfg = { hotkey: '⌃⌥Space', theme: 'auto', showBackground: true };
  let renaming = null;
  let lastH = 0;
  let clockOffset = 0;      // Differenz Swift-Zeit zu Browser-Zeit

  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  function kind(s) {
    if (s.phase === 'question' || s.phase === 'permission') return 'ask';
    if (s.phase === 'error') return 'err';
    if (s.phase === 'done' || s.phase === 'unread') return 'done';
    if (s.phase === 'working' && s.alive) return 'work';
    if (s.marked) return 'mark';
    if (s.unread) return 'done';   // blauer Punkt in der Claude-App: Ergebnis liegt ungelesen vor
    return 'off';
  }
  function word(s) {
    switch (s.phase) {
      case 'working': return s.alive ? (s.activity || 'Arbeitet') : 'Beendet';
      case 'question': return 'Rückfrage';
      case 'permission': return s.activity || 'Freigabe nötig';
      case 'done': return s.acknowledged ? 'Fertig, gesehen' : 'Fertig';
      case 'error': return 'Abgebrochen';
      case 'idle': return s.marked ? 'Als ungelesen markiert' : (s.unread ? 'Fertig, noch nicht gelesen' : 'Offen');
      case 'ended': return s.marked ? 'Als ungelesen markiert' : 'Beendet';
      case 'marked': return 'Als ungelesen markiert';
      case 'unread': return 'Fertig, noch nicht gelesen';
    }
    return s.activity || '';
  }
  function detailText(s) {
    if (s.phase === 'working') return '';
    if (s.phase === 'permission') return s.detail || '';
    return s.detail || '';
  }
  function fmtDur(sec) {
    sec = Math.max(0, Math.floor(sec));
    if (sec < 60) return sec + ' s';
    const m = Math.floor(sec / 60), h = Math.floor(m / 60);
    if (h > 0) return h + ':' + String(m % 60).padStart(2, '0') + ' h';
    return m + ' Min';
  }
  function fmtAgo(sec) {
    sec = Math.max(0, Math.floor(sec));
    if (sec < 45) return 'gerade eben';
    const m = Math.round(sec / 60);
    if (m < 60) return 'vor ' + m + ' Min';
    const h = Math.floor(m / 60);
    if (h < 24) return 'vor ' + h + ' Std';
    const d = Math.floor(h / 24);
    return d === 1 ? 'vor 1 Tag' : 'vor ' + d + ' Tagen';
  }
  function now() { return Date.now() / 1000 - clockOffset; }
  function timeText(s) {
    const t = now();
    if (s.phase === 'working' && s.alive) return fmtDur(t - (s.turnStartedAt || s.startedAt));
    if (s.finishedAt) return fmtAgo(t - s.finishedAt);
    return fmtAgo(t - s.lastEventAt);
  }

  function group(sessions) {
    const you = [], run = [], bg = [], marked = [];
    const t = now();
    for (const s of sessions) {
      const k = kind(s);
      // Als ungelesen markierte Chats bleiben sichtbar, bis die Markierung in der Claude-App weg ist.
      if (k === 'mark') { marked.push(s); continue; }
      // Offener Chat ohne Ergebnis (gestartet oder in der App angeklickt): nichts zu tun, nicht anzeigen.
      if ((s.phase === 'idle' || s.phase === 'ended') && !s.unread) continue;
      const needs = (!s.acknowledged || s.marked || s.unread) && (k === 'ask' || k === 'err' || k === 'done');
      // Gesehene oder leere Sessions nach 30 Minuten Ruhe ausblenden, der Prozess darf weiterleben.
      const quiet = t - s.lastEventAt > 1800;
      if (!needs && k !== 'work' && (s.acknowledged || s.phase === 'idle' || s.phase === 'ended') && quiet) continue;
      if (!s.attended && cfg.showBackground) { bg.push(s); continue; }
      if (!s.attended) continue;
      if (needs) you.push(s); else run.push(s);
    }
    const rank = { ask: 0, err: 1, done: 2 };
    you.sort((a, b) => (rank[kind(a)] ?? 3) - (rank[kind(b)] ?? 3) || (b.finishedAt || b.lastEventAt) - (a.finishedAt || a.lastEventAt));
    run.sort((a, b) => (kind(b) === 'work') - (kind(a) === 'work') || b.lastEventAt - a.lastEventAt);
    bg.sort((a, b) => b.lastEventAt - a.lastEventAt);
    marked.sort((a, b) => b.lastEventAt - a.lastEventAt);
    return { you, run, bg, marked };
  }

  function card(s, idx, compact) {
    const k = kind(s);
    const detail = detailText(s);
    const prog = s.progress && s.progress.total > 0 ? s.progress : null;
    const pct = prog ? Math.round(100 * prog.done / prog.total) : 0;
    const sub = s.subagents > 0 ? ` · ${s.subagents} Agent${s.subagents > 1 ? 's' : ''} unterwegs` : '';
    return `
<article class="card${compact ? ' compact' : ''}${s.id === selected ? ' sel' : ''}" data-id="${esc(s.id)}" tabindex="-1">
  ${idx != null && idx < 9 ? `<span class="n">${idx + 1}</span>` : ''}
  <span class="dot ${k}"></span>
  <div class="main">
    <div class="title" title="${esc(s.title)}">${renaming === s.id ? `<input id="rename" value="${esc(s.title)}" maxlength="80">` : esc(s.title)}</div>
    <div class="status ${k}"><span class="w">${esc(word(s))}</span>${sub ? `<span class="d">${esc(sub.slice(3))}</span>` : ''}</div>
    ${!compact && detail ? `<div class="detail ${k === 'ask' ? 'ask' : (k === 'err' ? 'err' : '')}"><span>${esc(detail)}</span></div>` : ''}
    ${!compact && prog && s.phase === 'working' ? `<div class="progress"><div class="track"><div class="fill" style="width:${pct}%"></div></div><b>${prog.done}/${prog.total}</b>${prog.current ? `<span>${esc(prog.current)}</span>` : ''}</div>` : ''}
  </div>
  <div class="side">
    <span class="time ${k}" data-time="${esc(s.id)}">${esc(timeText(s))}</span>
    ${compact ? `<span class="pill src">${esc(s.source)}</span>` : (s.marked && k !== 'mark' ? `<span class="pill markpill">Ungelesen</span>` : (s.project ? `<span class="pill" title="${esc(s.project)}">${esc(s.project)}</span>` : ''))}
    ${compact ? '' : `<span class="meta"><span class="steps">${s.toolCount ? `${s.toolCount} Schritte · ` : ''}${s.desktop ? 'Desktop' : esc(s.source)}</span><span class="go">Reinspringen ↩</span></span>`}
  </div>
</article>`;
  }

  // ===== Mini-Widget =====
  // Die Kacheln werden nicht neu geschrieben, sondern abgeglichen: neue gleiten herein,
  // erledigte klappen weich zu, verschobene wandern (FLIP). Die Fensterhoehe folgt per ResizeObserver.
  const ANIM = 280;
  let miniBuilt = false, mwrap, mcounts, mtiles, mwarn, mbg, mempty, mpromo;
  function buildMini() {
    document.body.innerHTML = `<div class="mini-wrap">
      <div class="mhead"><img src="img/logo.png" alt=""><span class="mt">Claude <span class="g">Monitoring</span></span><span class="mcounts"></span><span class="chev">▼</span></div>
      <div class="mbody"><div class="mwarn gone"></div><div class="mtiles"></div><div class="mempty gone">Keine offene Session.</div><div class="mbg gone"></div>
        <div class="mpromo gone"><div class="mpin"><div class="mptext"><div class="mptitle">Hey, mehr Prozesse automatisieren?</div><div class="mpsub">Melde dich bei Timon: <u>raving-fans.de</u></div></div><span class="mpx" title="Ausblenden">✕</span></div></div></div>
      <div class="mtoast" id="mtoast"></div></div>`;
    mwrap = document.querySelector('.mini-wrap');
    mcounts = mwrap.querySelector('.mcounts');
    mtiles = mwrap.querySelector('.mtiles');
    mwarn = mwrap.querySelector('.mwarn');
    mbg = mwrap.querySelector('.mbg');
    mempty = mwrap.querySelector('.mempty');
    mpromo = mwrap.querySelector('.mpromo');
    const ro = new ResizeObserver(() => reportMiniSize());
    ro.observe(mwrap);
    window.addEventListener('resize', () => { lastH = -1; reportMiniSize(); });
    miniBuilt = true;
  }
  // Meldet die Oberkante der Karte, damit Griff und Klickbereich mitwandern.
  // Waehrend Animationen jede Bildaenderung, sonst nur bei Aenderung.
  function reportMiniSize() {
    const r = mwrap.getBoundingClientRect();
    const top = Math.floor(r.top);
    if (Math.abs(top - lastH) >= 1) { lastH = top; bridge({ a: 'size', top, h: Math.ceil(r.height) }); }
  }
  function tileHTML(s) {
    const k = kind(s);
    let sub = s.phase === 'working' && s.alive ? (s.activity || 'Arbeitet') : word(s);
    if (s.cloud && !/Cloud/.test(sub)) sub += ' · Cloud';
    const detail = s.phase === 'working' ? (s.progress && s.progress.total ? `${s.progress.done}/${s.progress.total} · ${s.progress.current || ''}` : '') : detailText(s);
    return `<span class="mdot"></span>
      <div class="mtext"><div class="mtitle">${esc(s.title)}</div><div class="msub">${esc(sub)}</div></div>
      <span class="mtime" data-time="${esc(s.id)}">${esc(timeText(s))}</span>
      <div class="mdetail${detail ? '' : ' none'}"><div>${esc(detail)}</div></div>`;
  }
  function setVisible(el, show) {
    // weich auf- und zuklappen statt springen
    const open = !el.classList.contains('gone');
    if (show === open) return;
    if (show) {
      el.classList.remove('gone');
      const h = el.scrollHeight; el.style.height = '0px'; el.style.opacity = '0';
      requestAnimationFrame(() => { el.style.height = h + 'px'; el.style.opacity = '1'; });
      setTimeout(() => { el.style.height = ''; el.style.opacity = ''; }, ANIM + 40);
    } else {
      el.style.height = el.offsetHeight + 'px';
      requestAnimationFrame(() => { el.style.height = '0px'; el.style.opacity = '0'; });
      setTimeout(() => { el.classList.add('gone'); el.style.height = ''; el.style.opacity = ''; }, ANIM + 40);
    }
  }
  function renderMini() {
    if (!miniBuilt) buildMini();
    const { you, run, bg, marked } = group(state.sessions);
    const tiles = [...you, ...marked, ...run].filter((s) => s.marked || s.unread || !(s.acknowledged && kind(s) !== 'work'));
    const working = tiles.filter((s) => kind(s) === 'work').length;
    const asks = you.filter((s) => kind(s) === 'ask' || kind(s) === 'err').length;
    const dones = you.filter((s) => kind(s) === 'done').length;
    const bgWork = bg.filter((s) => kind(s) === 'work').length;
    let c = '';
    if (asks) c += `<i class="ask"></i><b>${asks}</b>`;
    if (dones) c += `<i class="done"></i><b>${dones}</b>`;
    if (marked.length) c += `<i class="mark"></i><b>${marked.length}</b>`;
    if (working) c += `<i class="work"></i><b>${working}</b>`;
    if (mcounts.innerHTML !== c) mcounts.innerHTML = c;
    mwrap.classList.toggle('collapsed', collapsed);

    if (mwarn.textContent !== (state.warning || '')) mwarn.textContent = state.warning || '';
    setVisible(mwarn, !!state.warning);
    const bgText = bgWork ? `<i></i>${bgWork} im Hintergrund` : '';
    if (bgWork && mbg.innerHTML !== bgText) mbg.innerHTML = bgText;
    setVisible(mbg, !!bgWork);
    setVisible(mempty, !tiles.length);
    setVisible(mpromo, !!state.promo);

    // FIRST: Positionen der bleibenden Kacheln merken
    const existing = new Map();
    const first = new Map();
    for (const el of mtiles.children) {
      if (el.classList.contains('leaving')) continue;
      existing.set(el.dataset.id, el);
      first.set(el.dataset.id, el.getBoundingClientRect().top);
    }
    const wanted = new Set(tiles.map((s) => s.id));
    // Erledigte Kacheln weich zuklappen
    for (const [id, el] of existing) {
      if (wanted.has(id)) continue;
      el.classList.add('leaving');
      el.style.height = el.offsetHeight + 'px';
      void el.offsetHeight;
      el.style.height = '0px';
      setTimeout(() => el.remove(), ANIM + 40);
      existing.delete(id);
    }
    // Reihenfolge herstellen, neue einfuegen
    let ref = mtiles.firstChild;
    const entered = [];
    for (const s of tiles) {
      while (ref && ref.classList.contains('leaving')) ref = ref.nextSibling;
      const k = kind(s);
      const cls = `tile ${k}${s.marked && k !== 'mark' ? ' marked' : ''}`;
      const html = tileHTML(s);
      let el = existing.get(s.id);
      if (!el) {
        el = document.createElement('div');
        el.dataset.id = s.id;
        el.className = cls + ' entering';
        el.innerHTML = html; el._html = html;
        entered.push(el);
      } else {
        if (el._html !== html) { el.innerHTML = html; el._html = html; }
        if (el.className !== cls) el.className = cls;
      }
      el.title = s.title;
      if (el !== ref) mtiles.insertBefore(el, ref); else ref = ref.nextSibling;
    }
    // Neue Kacheln aufklappen
    for (const el of entered) {
      // natuerliche Hoehe messen, dann aus 0 aufklappen
      el.classList.remove('entering');
      el.style.transition = 'none';
      const h = el.offsetHeight;
      el.classList.add('entering');
      el.style.height = '0px';
      void el.offsetHeight;
      el.style.transition = '';
      requestAnimationFrame(() => { el.classList.remove('entering'); el.style.height = h + 'px'; });
      setTimeout(() => { el.style.height = ''; }, ANIM + 40);
    }
    // FLIP: verschobene Kacheln von alter zu neuer Position gleiten lassen
    for (const [id, el] of existing) {
      const dy = first.get(id) - el.getBoundingClientRect().top;
      if (Math.abs(dy) < 1) continue;
      el.style.transition = 'none';
      el.style.transform = `translateY(${dy}px)`;
      requestAnimationFrame(() => { el.style.transition = ''; el.style.transform = ''; });
    }
  }

  function render() {
    if (MINI) { renderMini(); return; }
    const { you, run, bg, marked } = group(state.sessions);
    order = [...you, ...marked, ...run, ...bg].map((s) => s.id);
    if (selected && !order.includes(selected)) selected = null;
    if (!selected && order.length) selected = order[0];

    let html = state.warning ? `<div class="warn">${esc(state.warning)}</div>` : '';
    let idx = 0;
    if (you.length) {
      html += `<div class="eyebrow">Du bist dran <small>· ${you.length}</small></div>`;
      html += you.map((s) => card(s, idx++, false)).join('');
    }
    if (marked.length) {
      html += `<div class="eyebrow">Als ungelesen markiert <small>· ${marked.length}</small></div>`;
      html += marked.map((s) => card(s, idx++, false)).join('');
    }
    if (run.length) {
      html += `<div class="eyebrow">Läuft gerade <small>· ${run.length}</small></div>`;
      html += run.map((s) => card(s, idx++, false)).join('');
    }
    if (bg.length) {
      html += `<div class="eyebrow off">Im Hintergrund <small>· ${bg.length}</small></div>`;
      html += bg.map((s) => card(s, idx++, true)).join('');
    }
    if (!html) {
      html = `<div class="empty"><h2 class="t">Alles <span class="g">ruhig.</span></h2><p>Sobald eine Claude-Code-Session startet, taucht sie hier auf.<br>Fertige Sessions und Rückfragen stehen oben, ein Klick bringt dich rein.</p></div>`;
    }
    list.innerHTML = html;

    const c = [];
    const asks = you.filter((s) => kind(s) === 'ask' || kind(s) === 'err').length;
    const dones = you.filter((s) => kind(s) === 'done').length;
    const works = run.filter((s) => kind(s) === 'work').length + bg.filter((s) => kind(s) === 'work').length;
    if (asks) c.push(`<b class="ask"><i></i>${asks} ${asks === 1 ? 'Frage' : 'Fragen'}</b>`);
    if (dones) c.push(`<b class="done"><i></i>${dones} fertig</b>`);
    if (marked.length) c.push(`<b class="mark"><i></i>${marked.length} markiert</b>`);
    if (works) c.push(`<b class="work"><i></i>${works} ${works === 1 ? 'läuft' : 'laufen'}</b>`);
    counts.innerHTML = c.join('');

    if (renaming) { const i = $('#rename'); if (i) { i.focus(); i.select(); } }
    reportSize();
  }

  function tickTimes() {
    for (const el of document.querySelectorAll('[data-time]')) {
      const s = state.sessions.find((x) => x.id === el.dataset.time);
      if (s) el.textContent = timeText(s);
    }
  }

  function reportSize() {
    const h = Math.ceil($('.hdr').offsetHeight + list.scrollHeight + $('.foot').offsetHeight + 16);
    if (Math.abs(h - lastH) > 2) { lastH = h; bridge({ a: 'size', h }); }
  }

  function select(id, scroll) {
    selected = id;
    for (const el of list.querySelectorAll('.card')) el.classList.toggle('sel', el.dataset.id === id);
    if (scroll) { const el = list.querySelector(`.card[data-id="${CSS.escape(id)}"]`); if (el) el.scrollIntoView({ block: 'nearest' }); }
  }
  function move(delta) {
    if (!order.length) return;
    const i = Math.max(0, order.indexOf(selected));
    select(order[Math.min(order.length - 1, Math.max(0, i + delta))], true);
  }
  function jump(id) { if (id) bridge({ a: 'jump', id }); }
  function ack(id) {
    if (!id) return;
    const s = state.sessions.find((x) => x.id === id);
    if (!s) return;
    const k = kind(s);
    if (s.marked) { Deck.toast('Die Markierung entfernst du in der Claude-App, dann verschwindet die Kachel.'); return; }
    if (k === 'done' || k === 'ask' || k === 'err' || !s.alive) bridge({ a: s.alive ? 'ack' : 'remove', id });
  }
  function startRename(id) { if (!id) return; renaming = id; render(); }
  function finishRename(commit) {
    const i = $('#rename');
    if (i && commit) bridge({ a: 'rename', id: renaming, title: i.value.trim() });
    renaming = null; render();
  }

  document.addEventListener('click', (e) => {
    if (!MINI) return;
    if (e.target.closest('.mpromo')) {
      bridge({ a: 'promo', act: e.target.closest('.mpx') ? 'close' : 'open' });
      state.promo = false; render();
      return;
    }
    const tile = e.target.closest('.tile');
    if (tile) { jump(tile.dataset.id); return; }
    if (e.target.closest('.mhead')) Deck.toggleCollapse();
  });
  document.addEventListener('contextmenu', (e) => { e.preventDefault(); if (MINI) bridge({ a: 'menu' }); });
  list.addEventListener('click', (e) => {
    const c = e.target.closest('.card'); if (!c) return;
    if (e.target.id === 'rename') return;
    if (renaming) { finishRename(true); return; }
    select(c.dataset.id, false);
    jump(c.dataset.id);
  });
  list.addEventListener('dblclick', (e) => { const c = e.target.closest('.card'); if (c) { e.preventDefault(); startRename(c.dataset.id); } });
  list.addEventListener('mousemove', (e) => { const c = e.target.closest('.card'); if (c && c.dataset.id !== selected && !renaming) select(c.dataset.id, false); });

  document.addEventListener('keydown', (e) => {
    if (renaming) {
      if (e.key === 'Enter') { e.preventDefault(); finishRename(true); }
      if (e.key === 'Escape') { e.preventDefault(); finishRename(false); }
      return;
    }
    if (e.metaKey && !e.ctrlKey && !e.altKey) deckEl.classList.add('keys');
    switch (e.key) {
      case 'ArrowDown': case 'j': e.preventDefault(); move(1); break;
      case 'ArrowUp': case 'k': e.preventDefault(); move(-1); break;
      case 'Enter': e.preventDefault(); jump(selected); break;
      case 'Backspace': case 'Delete': e.preventDefault(); ack(selected); break;
      case 'Escape': e.preventDefault(); bridge({ a: 'hide' }); break;
      case 'r': case 'R': if (!e.metaKey) { e.preventDefault(); startRename(selected); } break;
      default:
        if (/^[1-9]$/.test(e.key)) { const id = order[Number(e.key) - 1]; if (id) { select(id, true); jump(id); } }
    }
  });
  document.addEventListener('keyup', (e) => { if (!e.metaKey) deckEl.classList.remove('keys'); });

  let toastTimer;
  window.Deck = {
    render(s) {
      state = s;
      clockOffset = Date.now() / 1000 - (s.now || Date.now() / 1000);
      render();
    },
    toggleCollapse() {
      collapsed = !collapsed; bridge({ a: 'collapsed', value: collapsed }); render();
    },
    config(c) {
      cfg = Object.assign(cfg, c);
      if (typeof c.collapsed === 'boolean') collapsed = c.collapsed;
      if ($('#hotkey')) $('#hotkey').textContent = cfg.hotkey || '';
      if (cfg.theme === 'light' || cfg.theme === 'dark') document.documentElement.dataset.theme = cfg.theme; else delete document.documentElement.dataset.theme;
      render();
    },
    shown() {
      if (MINI) { render(); return; }
      renaming = null;
      deckEl.classList.remove('in'); void deckEl.offsetWidth; deckEl.classList.add('in');
      const { you } = group(state.sessions);
      if (you.length) select(you[0].id, true);
      render();
    },
    toast(msg) {
      const el = MINI ? document.getElementById('mtoast') : toastEl;
      if (!el) return;
      el.textContent = msg; el.classList.add('on');
      clearTimeout(toastTimer); toastTimer = setTimeout(() => el.classList.remove('on'), 3200);
    },
  };
  setInterval(tickTimes, 1000);
  render();
  requestAnimationFrame(() => deckEl.classList.add('in'));
})();
