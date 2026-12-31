// A shared Nest in any browser. The key is the part of the link after the #, which browsers never send: the page is
// unlocked here, and the server cannot read it. Everything in a Nest is put down as text and plain shapes, never as
// markup, so nothing in it can become a part of this page's own code.
'use strict';
(() => {
  const $ = (id) => document.getElementById(id);
  const table = $('table'), room = $('room'), page = $('page'), loose = $('loose'), arrows = $('arrows'), others = $('others'), perch = $('perch'), sign = $('sign'), card = $('card'), say = $('say');
  const NS = 'http://www.w3.org/2000/svg', PAGE = 480, still = matchMedia('(prefers-reduced-motion: reduce)');
  const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
  const shape = (tag, set) => { const e = document.createElementNS(NS, tag); for (const k in set) e.setAttribute(k, set[k]); return e; };
  const num = (v, or = 0) => (typeof v === 'number' && isFinite(v) ? v : or);
  const web = (v) => { try { const u = new URL(v); return ['https:', 'http:', 'mailto:'].includes(u.protocol) ? u.href : null; } catch { return null; } };
  const ink = (i) => 'var(--i' + Math.min(5, Math.max(0, num(i) | 0)) + ')';
  const tell = (title, text) => { say.replaceChildren(el('b', '', title), document.createTextNode(text)); say.hidden = false; };

  // MARK: The lock

  const b64 = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
  const hex = (b) => Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
  const utf = (s) => new TextEncoder().encode(s);
  let id = '', lock, names;
  async function keys() {
    const at = location.pathname.split('/').pop(), secret = location.hash.slice(1);
    if (!/^[\w-]{22}$/.test(at) || !/^[\w-]{22}$/.test(secret)) return false;
    id = hex(b64(at));
    const raw = await crypto.subtle.importKey('raw', b64(secret), 'HKDF', false, ['deriveKey']);
    const from = (info) => ({ name: 'HKDF', hash: 'SHA-256', salt: utf('kea nest 1'), info: utf(info) });
    lock = await crypto.subtle.deriveKey(from('data'), raw, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
    names = await crypto.subtle.deriveKey(from('names'), raw, { name: 'HMAC', hash: 'SHA-256', length: 256 }, false, ['sign']);
    return true;
  }
  const nameOf = async (what) => hex(new Uint8Array(await crypto.subtle.sign('HMAC', names, utf(what)))).slice(0, 40);
  const open = async (bytes, name) => new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: bytes.slice(0, 12), additionalData: utf(id + '|' + name) }, lock, bytes.slice(12)));
  async function seal(text) {
    const iv = crypto.getRandomValues(new Uint8Array(12)), box = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: utf(id + '|say') }, lock, utf(text)));
    const all = new Uint8Array(12 + box.length); all.set(iv); all.set(box, 12);
    let s = ''; for (const b of all) s += String.fromCharCode(b);
    return btoa(s);
  }

  // MARK: Getting it

  let nest = null, webName = '', head = 0, epoch = '', busy = false, again = false;
  const pictures = new Map(), locked = new Map();
  const kind = (b) => (b[0] === 0x89 ? 'image/png' : b[0] === 0xff ? 'image/jpeg' : b[0] === 0x47 ? 'image/gif' : b[0] === 0x52 ? 'image/webp' : String.fromCharCode(...b.slice(4, 8)) === 'ftyp' ? 'image/heic' : 'image/png');

  async function get() {
    if (busy) { again = true; return; }
    busy = true;
    try {
      for (;;) {
        const r = await fetch('/v1/nest/' + id + '?since=' + head, { cache: 'no-store' });
        if (r.status === 410) return gone();
        if (r.status === 404) return nest || tell('There is no such Nest', 'The link may be cut off. Ask for it again.');
        if (!r.ok) throw new Error(r.status);
        const got = await r.json();
        if (epoch && epoch !== got.epoch) { epoch = got.epoch; head = 0; continue; }
        epoch = got.epoch;
        let page = null;
        for (const row of got.rows || []) {
          head = Math.max(head, row.rev);
          if (row.n === webName) page = row; else locked.set(row.n, b64(row.b));
        }
        if (page) {
          let plain;
          try { plain = await open(b64(page.b), webName); } catch { return tell('This link does not fit', 'The part after the # is the key, and it is not right. Ask for the link again.'); }
          nest = JSON.parse(new TextDecoder().decode(plain));
          for (const [k, most] of [['pieces', 3000], ['blocks', 20000], ['arrows', 3000]]) if (Array.isArray(nest[k])) nest[k] = nest[k].slice(0, most);
          draw();
        }
        await unlockPictures();
        if (!got.more) break;
      }
      if (!nest) {
        // Something is there. Does the key open it?
        const [first] = locked;
        if (first) { try { await open(first[1], first[0]); } catch { return tell('This link does not fit', 'The part after the # is the key, and it is not right. Ask for the link again.'); } }
        tell('Nothing here yet', 'The Nest is still on its way. Leave this page open.');
      }
    } catch (e) {
      if (!nest) { tell('The Nest could not be loaded', 'Trying again…'); setTimeout(get, 4000); }
    } finally {
      busy = false;
      if (again) { again = false; get(); }
    }
  }

  async function unlockPictures() {
    if (!nest) return;
    for (const p of nest.pieces) {
      if (!p.img || pictures.has(p.img) || !locked.has(p.img)) continue;
      try {
        const bytes = await open(locked.get(p.img), p.img);
        pictures.set(p.img, URL.createObjectURL(new Blob([bytes], { type: kind(bytes) })));
      } catch { pictures.set(p.img, ''); }
      locked.delete(p.img);
      document.querySelectorAll('img[data-img="' + CSS.escape(p.img) + '"]').forEach((i) => { i.src = pictures.get(p.img); });
    }
  }

  function gone() { nest = null; document.body.classList.add('gone'); room.hidden = true; ears && ears.close(); tell('This Nest is no longer shared', 'Whoever sent you the link stopped sharing it.'); }

  let ears = null;
  function listen() {
    ears = new EventSource('/v1/nest/' + id + '/events');
    ears.addEventListener('head', (e) => { if (+e.data !== head) get(); });
    ears.addEventListener('gone', gone);
    // A full or busy server says no, and the browser does not ask again by itself.
    ears.onerror = () => { if (ears.readyState === 2 && !document.body.classList.contains('gone')) setTimeout(() => { get(); listen(); }, 20000 + Math.random() * 20000); };
    ears.addEventListener('say', (e) => heard(e.data));
  }

  // MARK: Words

  const TAGS = { title: 'h1', heading: 'h2', section: 'h3', small: 'h4', text: 'p' };
  function run(r) {
    let node = document.createTextNode(String(r.t ?? ''));
    const wrap = (tag) => { const e = el(tag); e.append(node); node = e; };
    const s = num(r.s);
    if (s & 16) wrap('code'); if (s & 8) wrap('mark'); if (s & 4) wrap('s'); if (s & 2) wrap('em'); if (s & 1) wrap('strong');
    const to = r.l && web(r.l);
    if (to) { wrap('a'); node.href = to; node.target = '_blank'; node.rel = 'noopener noreferrer'; }
    return node;
  }

  function line(b, before, after) {
    if (b.k === 'line') return el('hr');
    if (b.k === 'piece') { const e = el('div', 'place'); e.dataset.place = b.p; return e; }
    const list = ['bullet', 'number', 'todo'].includes(b.k);
    const e = el(TAGS[b.k] || 'div', '');
    const words = list ? el('div', 'words') : e;
    words.append(...(b.r || []).map(run));
    if (list) {
      e.className = 'item' + (['bullet', 'number', 'todo'].includes(after) ? ' near' : '') + (b.d ? ' done' : '');
      e.style.marginLeft = 25 * num(b.i) + 'px';
      const lead = el('div', 'lead', b.k === 'number' ? num(b.n, 1) + '.' : b.k === 'bullet' ? '•' : null);
      if (b.k === 'todo') { const t = el('span', 'tick'); t.setAttribute('role', 'img'); t.setAttribute('aria-label', b.d ? 'Done' : 'To do'); lead.append(t); lead.addEventListener('click', () => come(lead, 'Tick it off in Kea')); }
      e.append(lead, words);
    }
    if (b.k === 'quote' || b.k === 'code') e.className = b.k + (before === b.k ? '' : ' first') + (after === b.k ? '' : ' last');
    if (!list && !(b.r || []).length && b.k !== 'text') e.append(' ');
    e.addEventListener('dblclick', () => { getSelection().removeAllRanges(); come(e, 'Write with them in Kea'); });
    return e;
  }

  // MARK: Pieces

  const ICONS = {
    bolt: 'M9.200 1.500 3.500 9h3.700l-.7 5.500L12.500 7H8.700z', photo: 'M3 3h10a1.500 1.500 0 0 1 1.500 1.500v7A1.500 1.500 0 0 1 13 13H3a1.500 1.500 0 0 1-1.500-1.500v-7A1.500 1.500 0 0 1 3 3zm1.800 1.800a1.300 1.300 0 1 0 0 2.600 1.300 1.300 0 0 0 0-2.600zM3 11.500h10L9.800 7.200 7.300 10.300 5.600 8.600z',
    crop: 'M4 1.500v9.500a1 1 0 0 0 1 1h9.500M1.500 4H11a1 1 0 0 1 1 1v9.500', pencil: 'm2.500 13.500.8-3.300L10.900 2.600a1.300 1.300 0 0 1 1.900 0l.6.6a1.300 1.300 0 0 1 0 1.900l-7.600 7.600z',
  };
  const CAP = { live: 'bolt', area: 'crop', picture: 'photo', drawing: 'pencil', note: null };
  function caption(p, k) {
    const text = p.k === 'live' ? (p.frame ? 'Live ' : '') + (p.host || '') : p.k === 'area' ? (p.host ? 'Part of ' + p.host : '') : p.cap;
    if (!text) return null;
    const c = el('div', 'cap'), icon = CAP[p.k];
    if (icon) { const s = shape('svg', { viewBox: '0 0 16 16', width: 11, height: 11 }); s.append(shape('path', icon === 'crop' ? { d: ICONS.crop, fill: 'none', stroke: 'currentColor', 'stroke-width': 1.7, 'stroke-linecap': 'round' } : { d: ICONS[icon], fill: 'currentColor', 'fill-rule': 'evenodd' })); c.append(s); }
    c.append(el('span', '', text));
    c.style.transform = 'scale(' + 1 / k + ')';
    c.style.maxWidth = p.w * k + 'px';
    return c;
  }

  // A site that will not be shown inside another page, or a part of one, which only Kea can find again.
  function away(p) {
    const box = el('div', p.h > 190 ? 'away tall' : 'away'), name = p.title || p.host || 'A website', title = el('b'), to = p.url && web(p.url);
    title.append(el('i', '', (p.host || name).slice(0, 1).toUpperCase()), el('span', '', name));
    box.append(title, el('div', 'quiet', p.held ? 'The person who shared this kept its address to themselves.' : p.k === 'link' ? p.host || '' : 'This site opens in its own tab here. In Kea it is live, right in the Nest.'));
    if (to) { const a = el('a', 'press', 'Open'); a.href = to; a.target = '_blank'; a.rel = 'noopener noreferrer'; box.append(a); }
    return box;
  }

  function inside(p) {
    switch (p.k) {
      case 'note': return el('div', 'note', p.text || '');
      case 'picture': case 'sticker': {
        const i = el('img'); i.alt = p.cap || (p.k === 'sticker' ? 'Sticker' : 'Picture'); i.draggable = false;
        if (p.img) { i.dataset.img = p.img; if (pictures.get(p.img)) i.src = pictures.get(p.img); }
        else if (nest.art && nest.art[p.art]) i.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(nest.art[p.art]);
        return i;
      }
      case 'live': {
        const to = p.frame && web(p.frame);
        if (!to || !to.startsWith('https:')) return away(p);
        const f = el('iframe', 'site'); f.title = p.title || p.host || 'Live page'; f.loading = 'lazy'; f.allow = 'fullscreen; encrypted-media; picture-in-picture';
        // It is the real site and works like one, but it cannot take this page away.
        f.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox allow-presentation');
        f.referrerPolicy = to.startsWith('https://www.youtube-nocookie.com/') ? 'strict-origin' : 'no-referrer';
        f.src = to;
        return f;
      }
      case 'area': case 'link': return away(p);
      case 'sheet': {
        const t = el('table', p.headed ? 'headed' : ''), cols = (p.cols || []).map((c) => num(c, 96));
        const g = el('colgroup'); for (const c of cols) { const col = el('col'); col.style.width = c + 'px'; g.append(col); }
        t.append(g); t.style.width = cols.reduce((a, b) => a + b, 0) + 'px';
        const body = el('tbody');
        for (const row of p.rows || []) { const tr = el('tr'); for (const c of row) { const td = el('td', [c.n && 'n', c.b && 'b', c.bad && 'bad'].filter(Boolean).join(' '), c.t); td.title = c.t.length > 10 ? c.t : ''; tr.append(td); } body.append(tr); }
        t.append(body);
        return t;
      }
      case 'drawing': {
        const s = shape('svg', { class: 'art', viewBox: '0 0 ' + num(p.w, 1) + ' ' + num(p.h, 1), role: 'img', 'aria-label': p.cap || 'Drawing' });
        for (const l of p.paths || []) s.append(shape('path', { d: String(l.d), fill: 'none', 'stroke-width': num(l.w, 2.5), 'stroke-linecap': 'round', 'stroke-linejoin': 'round', style: 'stroke:' + (l.m && !l.ink ? 'var(--i4)' : ink(l.ink)) + (l.m ? ';opacity:.38' : '') }));
        return s;
      }
      case 'shape': {
        const all = el('div'), s = shape('svg', { class: 'art', viewBox: '0 0 ' + num(p.w, 1) + ' ' + num(p.h, 1), 'aria-hidden': 'true' }), d = String(p.d || '');
        s.append(shape('path', { d, style: 'fill:var(--card)' }), shape('path', { d, 'stroke-width': 2.5, 'stroke-linejoin': 'round', style: 'fill:color-mix(in srgb,' + ink(p.ink) + ' 13%,transparent);stroke:' + ink(p.ink) }));
        const [l, t, r, b] = (p.room || [0, 0, 0, 0]).map((v) => num(v) * 100 + '%'), on = el('div', 'on', p.text || '');
        on.style.inset = t + ' ' + r + ' ' + b + ' ' + l;
        all.append(s, on);
        return all;
      }
      case 'ready': {
        const all = el('div');
        for (const b of p.boxes || []) {
          const e = el('div', ['bx', b.k, b.b && 'b', b.q && 'q', b.c && 'c', b.on && 'yes'].filter(Boolean).join(' '), b.k === 'words' ? b.t : null);
          e.style.cssText = 'left:' + num(b.x) + 'px;top:' + num(b.y) + 'px;width:' + num(b.w) + 'px;height:' + num(b.h) + 'px';
          const mark = b.k === 'arrow' ? ['M3 8h9M8.500 4.500 12 8l-3.500 3.500', 'var(--ink2)'] : b.k === 'sign' ? (b.on ? ['m3 8.500 3.300 3.300L13 5', 'var(--i3)'] : ['m4 4 8 8M12 4l-8 8', 'var(--i2)']) : b.k === 'dot' && b.on ? ['m4.500 8.300 2.500 2.500 4.500-5', '#fff'] : null;
          if (mark) { const s = shape('svg', { viewBox: '0 0 16 16', width: '100%', height: '100%' }); s.append(shape('path', { d: mark[0], fill: 'none', 'stroke-width': 2, 'stroke-linecap': 'round', 'stroke-linejoin': 'round', style: 'stroke:' + mark[1] })); e.append(s); }
          all.append(e);
        }
        return all;
      }
    }
    return el('div');
  }

  const made = new Map();
  // One element for each piece, kept as long as it is there: a website that is moved must not start again.
  function piece(p, inText, fit = 1) {
    let e = made.get(p.id);
    if (!e) { e = el('div'); e.append(el('div', 'turn')); e.firstChild.append(el('div', 'face')); made.set(p.id, e); hold(e, p.id); }
    const k = num(p.s, 1) * fit, turn = inText ? 0 : num(p.turn), w = num(p.w, 100), h = num(p.h, 60), look = p.look || 'plain';
    e.className = ['piece', look, p.square && 'square', p.flat && 'flat', p.clear && 'clear', 'pull'].filter(Boolean).join(' ');
    e.style.width = w * k + 'px'; e.style.height = h * k + 'px';
    e.style.setProperty('--k', k);
    if (p.ink) e.style.setProperty('--tape', ink(p.ink)); else e.style.removeProperty('--tape');
    const t = e.firstChild, face = t.firstChild;
    t.style.width = face.style.width = w + 'px'; t.style.height = face.style.height = h + 'px';
    t.style.transform = turn ? 'translate(' + w * k / 2 + 'px,' + h * k / 2 + 'px) rotate(' + turn + 'deg) scale(' + k + ') translate(' + -w / 2 + 'px,' + -h / 2 + 'px)' : k === 1 ? '' : 'scale(' + k + ')';
    const { x, y, s, turn: _, ...what } = p, key = JSON.stringify(p.k === 'live' && p.frame ? [p.frame] : [what, p.art && nest.art[p.art]]);
    if (e.dataset.key !== key) { e.dataset.key = key; face.replaceChildren(inside(p)); }
    const width = { line: 2, thick: 6, dash: 2.5 }[look];
    face.querySelector(':scope > .edge')?.remove();
    if (width && !p.clear) { const edge = el('div', 'edge'); edge.style.border = width / k + 'px ' + (look === 'dash' ? 'dashed ' : 'solid ') + ink(p.ink); face.append(edge); }
    t.querySelector(':scope > .cap')?.remove();
    const cap = caption(p, k);
    if (cap) t.append(cap);
    e.style.marginBottom = inText ? (cap ? 26 : 0) + (look === 'print' ? 40 : 0) + 'px' : '';
    if (inText) { e.style.left = e.style.top = ''; e.style.zIndex = ''; }
    return e;
  }

  // Puts children in order and moves only those that are out of place.
  function order(parent, want) {
    let at = parent.firstChild;
    for (const e of want) { if (e === at) at = at.nextSibling; else parent.insertBefore(e, at); }
    while (at) { const next = at.nextSibling; at.remove(); at = next; }
  }

  // MARK: Laying it out

  let small = false, scale = 1, mid = 0, top = 118;
  const lines = new Map();
  function draw() {
    if (!nest) return;
    say.hidden = true; room.hidden = false; page.hidden = false;
    document.title = nest.title || 'A Nest';
    small = innerWidth < 720;
    document.body.classList.toggle('small', small);
    const by = new Map(nest.pieces.map((p) => [p.id, p])), inText = new Set(), want = [], seen = new Set();
    nest.blocks.forEach((b, i) => {
      const before = nest.blocks[i - 1]?.k, after = nest.blocks[i + 1]?.k, key = JSON.stringify([b, before, after]);
      let e = lines.get(b.id);
      if (!e || e.dataset.key !== key) { e = line(b, before, after); e.dataset.key = key; e.dataset.line = b.id; lines.set(b.id, e); }
      seen.add(b.id); want.push(e);
      if (b.k === 'piece' && by.has(b.p)) inText.add(b.p);
    });
    for (const k of lines.keys()) if (!seen.has(k)) lines.delete(k);
    for (const [k, e] of made) if (!by.has(k)) { e.remove(); made.delete(k); }
    order(page, want);
    const wide = small ? innerWidth - 44 : PAGE - 76;
    for (const b of nest.blocks) {
      const p = b.k === 'piece' && by.get(b.p);
      if (!p) continue;
      const fit = Math.min(1, wide / (num(p.w, 1) * num(p.s, 1))), grow = small && ['picture', 'live', 'area', 'drawing'].includes(p.k) ? wide / (num(p.w, 1) * num(p.s, 1)) : fit;
      order(lines.get(b.id), [piece(p, true, grow)]);
    }
    const free = nest.pieces.filter((p) => !inText.has(p.id));
    if (small) sides(free); else tableful(free);
    wire(inText);
    if (!bird.at) settle();
  }

  const box = (p) => { const a = Math.abs(num(p.turn)) * Math.PI / 180, c = Math.abs(Math.cos(a)), s = Math.abs(Math.sin(a)), w = num(p.w) * num(p.s, 1), h = num(p.h) * num(p.s, 1); return { w: w * c + h * s, h: w * s + h * c }; };

  function tableful(free) {
    loose.classList.remove('stack');
    let left = PAGE / 2 + 40, right = PAGE / 2 + 40, low = 0;
    for (const p of free) { const b = box(p); left = Math.max(left, b.w / 2 - num(p.x) + 40); right = Math.max(right, num(p.x) + b.w / 2 + 40); low = Math.max(low, num(p.y) + b.h / 2 + 60); }
    for (const a of nest.arrows || []) if (a.lane) right += 40;
    // Everything beside the page can be seen without scrolling sideways, as long as it stays readable.
    const need = Math.max(left, right) * 2;
    scale = Math.min(1, Math.max(0.55, table.clientWidth / need));
    const seen = table.clientWidth / scale;
    const L = Math.max(left, Math.min(seen - right, seen / 2)), W = Math.max(L + right, seen);
    mid = Math.max(L, left);
    page.style.left = mid - PAGE / 2 + 'px'; page.style.top = top + 'px';
    order(loose, free.map((p, i) => {
      const e = piece(p, false), w = num(p.w) * num(p.s, 1), h = num(p.h) * num(p.s, 1);
      e.style.left = mid + num(p.x) - w / 2 + 'px'; e.style.top = top + num(p.y) - h / 2 + 'px'; e.style.zIndex = i + 1;
      return e;
    }));
    const H = top + Math.max(page.offsetHeight + 90, low + 40);
    room.style.width = W + 'px'; room.style.height = Math.max(H, table.clientHeight / scale) + 'px';
    room.style.transform = scale === 1 ? '' : 'scale(' + scale + ')';
    room.style.marginRight = W * (scale - 1) + 'px'; room.style.marginBottom = num(parseFloat(room.style.height)) * (scale - 1) + 'px';
    foot().style.cssText = 'left:' + (mid - PAGE / 2) + 'px;width:' + PAGE + 'px;top:' + (top + page.offsetHeight + 22) + 'px';
    if (!tableful.seen) { tableful.seen = true; table.scrollLeft = mid * scale - table.clientWidth / 2; }
  }

  // On a phone what lies left of the page and what lies right of it come under the text, each as it lies together.
  const boards = [];
  function sides(free) {
    scale = 1; boards.length = 0; page.style.left = page.style.top = '';
    room.style.cssText = '';
    const want = [];
    for (const side of [free.filter((p) => num(p.x) >= 0), free.filter((p) => num(p.x) < 0)]) {
      if (!side.length) continue;
      let l = 1e9, t = 1e9, r = -1e9, b = -1e9;
      for (const p of side) { const k = box(p), cap = (p.cap || p.host ? 26 : 0) + (p.look === 'print' ? 40 : 0); l = Math.min(l, p.x - k.w / 2); r = Math.max(r, p.x + k.w / 2); t = Math.min(t, p.y - k.h / 2 - (p.look === 'print' || p.look === 'tape' ? 14 : 0)); b = Math.max(b, p.y + k.h / 2 + cap); }
      if ((nest.arrows || []).some((a) => a.lane)) r += 60;
      const wide = innerWidth - 44, k = Math.min(1.25, wide / (r - l)), e = sides[side === want.first ? 0 : want.length] ||= el('div', 'side');
      e.style.height = (b - t) * k + 'px';
      const all = side.map((p, i) => { const c = piece(p, false, k), w = p.w * num(p.s, 1) * k, h = p.h * num(p.s, 1) * k; c.style.left = (p.x - l) * k - w / 2 + 'px'; c.style.top = (p.y - t) * k - h / 2 + 'px'; c.style.zIndex = i + 1; return c; });
      order(e, all);
      want.push(e);
    }
    order(loose, want);
    foot().style.cssText = '';
  }

  function foot() { let f = room.querySelector('.foot'); if (!f) { f = el('p', 'foot', 'Written by whoever sent you this link. Only people with the link can read it.'); room.append(f); } return f; }

  // MARK: Arrows. The same arithmetic as in Kea.

  function bend(a, b, lane) {
    const gap = 7, c = (x1, y1, ax, ay, bx, by, x2, y2) => ({ x1, y1, ax, ay, bx, by, x2, y2 });
    if (lane > 0 && a.h && b.h) {
      const far = 26 + 46 * lane, sx = Math.abs(b.x - a.x) - (a.w + b.w) / 2, sy = Math.abs(b.y - a.y) - (a.h + b.h) / 2;
      if (sx >= sy) { const y1 = a.y + a.h / 2 + gap, y2 = b.y + b.h / 2 + gap, low = Math.max(y1, y2) + far; return c(a.x, y1, a.x, low, b.x, low, b.x, y2); }
      const x1 = a.x + a.w / 2 + gap, x2 = b.x + b.w / 2 + gap, out = Math.max(x1, x2) + far; return c(x1, a.y, out, a.y, out, b.y, x2, b.y);
    }
    const dx = b.x - a.x, dy = b.y - a.y, side = !a.h || !b.h || Math.abs(dx) - (a.w + b.w) / 2 >= Math.abs(dy) - (a.h + b.h) / 2;
    if (side) { const w = dx >= 0 ? 1 : -1, x1 = a.x + w * (a.w / 2 + gap), x2 = b.x - w * (b.w / 2 + gap), pull = Math.max(Math.abs(x2 - x1) * 0.45, 18) * w; return c(x1, a.y, x1 + pull, a.y, x2 - pull, b.y, x2, b.y); }
    const w = dy >= 0 ? 1 : -1, y1 = a.y + w * (a.h / 2 + gap), y2 = b.y - w * (b.h / 2 + gap), pull = Math.max(Math.abs(y2 - y1) * 0.45, 18) * w;
    return c(a.x, y1, a.x, y1 + pull, b.x, y2 - pull, b.x, y2);
  }
  const at = (c, t) => { const u = 1 - t, m = (a, b, d, e) => u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * d + t * t * t * e; return { x: m(c.x1, c.ax, c.bx, c.x2), y: m(c.y1, c.ay, c.by, c.y2) }; };

  function wire(inText) {
    room.querySelectorAll('.words-on').forEach((e) => e.remove());
    const z = room.getBoundingClientRect(), put = [];
    const place = (end) => {
      const node = end.p ? made.get(end.p)?.firstChild : lines.get(end.b);
      if (!node || !node.isConnected) return null;
      const r = node.getBoundingClientRect(), p = page.getBoundingClientRect();
      if (end.b) return { x: (p.left + p.right) / 2 / scale - z.left / scale, y: (r.top - z.top) / scale + Math.min(11, r.height / scale / 2), w: p.width / scale - 44, h: 0 };
      return { x: ((r.left + r.right) / 2 - z.left) / scale, y: ((r.top + r.bottom) / 2 - z.top) / scale, w: r.width / scale, h: r.height / scale };
    };
    for (const a of nest.arrows || []) {
      // On a phone an arrow between the text and what now lies under it would only be in the way.
      if (small) { const f = a.from.p && made.get(a.from.p)?.parentNode, t = a.to.p && made.get(a.to.p)?.parentNode; if (!f || f !== t || inText.has(a.from.p)) continue; }
      const f = place(a.from), t = place(a.to);
      if (!f || !t) continue;
      const c = bend(f, t, num(a.lane)), n = (v) => v.toFixed(1);
      let d = 'M' + n(c.x1) + ' ' + n(c.y1) + 'C' + [c.ax, c.ay, c.bx, c.by, c.x2, c.y2].map(n).join(' ');
      if (a.head) { const b = at(c, 0.94), g = Math.atan2(c.y2 - b.y, c.x2 - b.x), w = [2.6, -2.6].map((v) => n(c.x2 + Math.cos(g + v) * 11) + ' ' + n(c.y2 + Math.sin(g + v) * 11)); d += 'M' + w[0] + 'L' + n(c.x2) + ' ' + n(c.y2) + 'L' + w[1]; }
      put.push(shape('path', { d, fill: 'none', 'stroke-width': 2, 'stroke-linecap': 'round', 'stroke-linejoin': 'round', style: 'stroke:' + (a.ink ? ink(a.ink) : 'var(--ink2)') }));
      if (a.text) { const m = at(c, 0.5), w = el('div', 'words-on', a.text); w.style.left = m.x + 'px'; w.style.top = m.y + 'px'; arrows.before(w); }
    }
    arrows.replaceChildren(...put);
    if (small) arrows.style.zIndex = 1; else arrows.style.zIndex = '';
  }

  // MARK: The bird. It sits on the page, and flies over when somebody tries to change something.

  const bird = { x: 0, y: 0, at: false, shuts: 0, t: 0, card: false };
  const GET = 'https://github.com/mjm918/kea/releases/latest', ABOUT = 'https://github.com/mjm918/kea';
  const phone = /iPhone|iPad|Android/i.test(navigator.userAgent) || (/Mac/.test(navigator.platform) && navigator.maxTouchPoints > 1), mac = /Mac/.test(navigator.platform) && !phone;
  const home = () => (small ? { x: 14, y: 38 } : { x: mid - PAGE / 2 + 6, y: top - 82 });
  const asleep = () => bird.shuts >= 2;
  function put(x, y, ms) { bird.x = x; bird.y = y; perch.style.transition = ms ? 'transform ' + ms + 'ms cubic-bezier(.45,.05,.2,1)' : 'none'; perch.style.transform = 'translate(' + x + 'px,' + y + 'px)'; }
  function settle() {
    const h = home();
    put(h.x, h.y, 0); perch.hidden = false; bird.at = true;
    const get = $('get');
    get.textContent = phone ? 'Send to My Mac' : mac ? 'Get Kea for Mac' : 'See Kea';
    get.onclick = want;
    signs();
  }
  function signs() {
    sign.hidden = bird.card || bird.away;
    if (!small) { sign.style.left = home().x + 90 + 'px'; sign.style.top = top - 58 + 'px'; } else sign.style.left = sign.style.top = '';
  }
  function want() {
    if (phone) {
      if (navigator.share) navigator.share({ title: nest?.title || 'A Nest', url: location.href }).catch(() => {});
      else navigator.clipboard?.writeText(location.href).then(() => { $('get').textContent = 'Link Copied'; setTimeout(() => { $('get').textContent = 'Send to My Mac'; }, 2000); });
      return;
    }
    window.open(mac ? GET : ABOUT, '_blank', 'noopener');
  }
  // Kea takes links of its own kind. Nothing happens when it is not on this Mac, so the card says what then.
  function have(note) { location.href = 'kea:nest?link=' + encodeURIComponent(location.href); setTimeout(() => { note.textContent = 'If nothing opened, Kea is not on this Mac yet. Get it first, then press I Have Kea.'; }, 1600); }

  function come(target, title) {
    if (asleep() || !nest) return;
    clearTimeout(bird.t);
    const r = target.getBoundingClientRect(), z = room.getBoundingClientRect();
    const x = small ? Math.min(innerWidth - 110, Math.max(8, r.left)) : Math.max(8, (r.left - z.left) / scale + 14), y = Math.max(4, (r.top - z.top) / scale - 81);
    const far = Math.hypot(x - bird.x, y - bird.y), ms = still.matches || far < 4 ? 0 : Math.round(Math.min(820, 320 + far * 0.8));
    card.hidden = true; bird.card = false; bird.away = true; signs();
    if (ms) perch.classList.add('flap');
    put(x, y, ms);
    bird.t = setTimeout(() => {
      perch.classList.remove('flap'); perch.classList.add('hop');
      show(title, x, y);
      bird.t = setTimeout(() => perch.classList.remove('hop'), 360);
    }, ms + 20);
  }
  function show(title, x, y) {
    const text = el('span'), note = el('span', 'quiet', phone ? 'Only Kea can change a Nest. It is a browser for the Mac, and free. Send the link there.' : mac ? 'Only Kea can change a Nest. It is free and opens this same one.' : 'Only Kea can change a Nest. It is a browser for the Mac, so here you can look at it and use its live pages.');
    text.append(el('b', '', title), el('br'), note);
    const x_ = el('button', 'x'); x_.type = 'button'; x_.setAttribute('aria-label', 'Close');
    const s = shape('svg', { viewBox: '0 0 16 16', width: 12, height: 12 }); s.append(shape('path', { d: 'm3.500 3.500 9 9m0-9-9 9', fill: 'none', stroke: 'currentColor', 'stroke-width': 1.9, 'stroke-linecap': 'round' })); x_.append(s);
    x_.onclick = () => { bird.shuts++; back(); };
    const top_ = el('div', 'top'), row = el('div', 'row'); top_.append(text, x_);
    if (mac) { const h = el('button', '', 'I Have Kea'); h.type = 'button'; h.onclick = () => have(note); row.append(h); }
    const g = el('button', 'main', phone ? 'Send to My Mac' : mac ? 'Get Kea for Mac' : 'See Kea'); g.type = 'button'; g.onclick = want; row.append(g);
    card.replaceChildren(top_, row);
    card.hidden = false; bird.card = true;
    if (!small) {
      const edge = (table.scrollLeft + table.clientWidth) / scale - 306, low = table.scrollTop / scale + 10;
      card.style.left = Math.max(10, Math.min(edge, x + 86)) + 'px'; card.style.top = Math.max(low, y - 74) + 'px';
    }
    signs();
  }
  function back() {
    clearTimeout(bird.t);
    card.hidden = true; bird.card = false;
    const h = home(), far = Math.hypot(h.x - bird.x, h.y - bird.y), ms = still.matches || far < 4 ? 0 : 640;
    if (ms) perch.classList.add('flap');
    put(h.x, h.y, ms);
    bird.t = setTimeout(() => { perch.classList.remove('flap'); bird.away = false; $('lid').style.opacity = asleep() ? 1 : 0; signs(); }, ms + 20);
  }
  $('bird').onclick = () => { if (asleep()) { bird.shuts = 0; $('lid').style.opacity = 0; return; } if (bird.card) back(); else { bird.away = true; show('Made in Kea', bird.x, bird.y + (small ? 0 : 60)); } };
  // The eye follows the pointer.
  addEventListener('pointermove', (e) => {
    if (perch.hidden || asleep() || e.pointerType !== 'mouse') return;
    const r = $('bird').getBoundingClientRect(), dx = e.clientX - r.left - r.width * 0.66, dy = e.clientY - r.top - r.height * 0.29, d = Math.hypot(dx, dy) || 1, k = Math.min(1, d / 160) * 21;
    $('pupil').style.transform = 'translate(' + dx / d * k + 'px,' + dy / d * k + 'px)';
  }, { passive: true });
  addEventListener('keydown', (e) => { if (e.key === 'Escape' && bird.card) back(); });

  // A thing gives a little when it is pulled, and goes back: it can be moved, but not here.
  function hold(e, pid) {
    e.addEventListener('dblclick', () => { const p = nest?.pieces.find((q) => q.id === pid); if (p && !['live', 'area', 'link', 'picture'].includes(p.k)) { getSelection().removeAllRanges(); come(e, 'Write with them in Kea'); } });
    e.addEventListener('pointerdown', (down) => {
      if (down.button || down.pointerType !== 'mouse' || down.target.closest('a, button')) return;
      let asked = false;
      const move = (m) => {
        const dx = m.clientX - down.clientX, dy = m.clientY - down.clientY, d = Math.hypot(dx, dy);
        if (d < 4) return;
        const give = 30 * (1 - Math.exp(-d / 90));
        e.style.transition = 'none'; e.style.transform = 'translate(' + dx / d * give + 'px,' + dy / d * give + 'px)';
        getSelection().removeAllRanges();
        if (d > 26 && !asked) { asked = true; come(e, 'Things move in Kea'); }
      };
      const up = () => { removeEventListener('pointermove', move); removeEventListener('pointerup', up); removeEventListener('pointercancel', up); e.style.transition = ''; e.style.transform = ''; };
      addEventListener('pointermove', move); addEventListener('pointerup', up); addEventListener('pointercancel', up);
    });
  }

  // MARK: Who else is here

  const me = hex(crypto.getRandomValues(new Uint8Array(6))), folk = new Map();
  async function speak(what) { try { await fetch('/v1/nest/' + id + '/say', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ b: await seal(JSON.stringify({ who: me, ...what })) }) }); } catch { /* the next one gets there */ } }
  async function heard(text) {
    let m;
    try { m = JSON.parse(new TextDecoder().decode(await open(b64(text), 'say'))); } catch { return; }
    if (!m || typeof m.who !== 'string' || m.who === me || folk.size > 60) return;
    if (m.t === 'hello') { answer(); return; }
    if (m.t === 'bye') { drop(m.who); return; }
    if (m.t !== 'point' || small) return;
    let f = folk.get(m.who);
    if (!f) {
      f = { e: el('div', 'other') };
      const s = shape('svg', { viewBox: '0 0 26 34', width: 20, height: 26 });
      s.append(shape('path', { d: 'M3 2v25.600l6-5.800 4.200 9.600 4.100-1.700-4.100-9.400h8.100z', stroke: '#fff', 'stroke-width': 2.2, 'stroke-linejoin': 'round' }));
      f.e.append(s, el('span')); others.append(f.e); folk.set(m.who, f);
    }
    const tint = /^#[0-9a-f]{6}$/i.test(m.tint) ? m.tint : '#5856D6';
    f.e.querySelector('path').style.fill = f.e.lastChild.style.background = tint;
    f.e.lastChild.textContent = String(m.name || 'Someone').slice(0, 30);
    f.e.style.transform = 'translate(' + (mid + num(m.x)) + 'px,' + (top + num(m.y)) + 'px)';
    clearTimeout(f.t); f.t = setTimeout(() => drop(m.who), 8000);
  }
  // Many who look at once must not all shout: one answer at most every few seconds, and not all at the same moment.
  let said = 0, soon = 0;
  function answer() {
    if (soon) return;
    soon = setTimeout(() => { soon = 0; said = Date.now(); speak({ t: 'here', kind: 'browser' }); }, Math.max(5000 - (Date.now() - said), 0) + Math.random() * 1200);
  }
  function drop(who) { const f = folk.get(who); if (f) { clearTimeout(f.t); f.e.remove(); folk.delete(who); } }

  // MARK: Start

  let turn = 0;
  addEventListener('resize', () => { cancelAnimationFrame(turn); turn = requestAnimationFrame(() => { const was = small; draw(); if (nest) { if (bird.card || was !== small) back(); else if (!bird.away) { const h = home(); put(h.x, h.y, 0); signs(); } } }); });
  addEventListener('hashchange', () => location.reload());
  addEventListener('pagehide', () => { if (id && lock) speak({ t: 'bye' }); });
  (async () => {
    if (!window.crypto?.subtle) return tell('This browser cannot open it', 'The page is locked, and this browser is too old to open the lock.');
    let ok = false;
    try { ok = await keys(); } catch { ok = false; }
    if (!ok) return tell('The link is cut off', 'Its last part is the key to the page. Ask for the whole link again.');
    webName = await nameOf('web');
    await get();
    if (document.body.classList.contains('gone')) return;
    listen();
    speak({ t: 'here', kind: 'browser' });
    setInterval(() => { if (!document.hidden) speak({ t: 'here', kind: 'browser' }); }, 25000);
  })();
})();
