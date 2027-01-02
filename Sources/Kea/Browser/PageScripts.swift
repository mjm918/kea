import Foundation

/// Scripts Kea runs inside pages. They run in their own world, apart from the page's
/// own scripts, and they do not change the page: no added attributes, no replaced functions.
/// The one exception is Dev View's recorder (`devRecorder`): it runs only on local sites, or after
/// the user turns recording on for a tab.
enum PageScripts {
    /// Develop › Disable Styles: every style sheet off, inline styles gone, as pages load and change.
    static let noStyles = """
    (() => {
      const off = () => {
        for (const sheet of document.styleSheets) { try { sheet.disabled = true; } catch (e) {} }
        try { document.adoptedStyleSheets = []; } catch (e) {}
        document.querySelectorAll('[style]').forEach((el) => el.removeAttribute('style'));
      };
      document.addEventListener('DOMContentLoaded', off);
      document.addEventListener('load', off, true);
      window.addEventListener('load', off);
      new MutationObserver(off).observe(document, { childList: true, subtree: true });
    })();
    """

    /// Dev View, always on and unseen by the page: errors the page throws, kept in Kea's own world.
    static let devErrors = #"""
    (function () {
      if (window.top !== window || window.__keaDev) return;
      const errs = []; let n = 0;
      function add(level, message, source) {
        const last = errs[errs.length - 1];
        if (last && last.m === message && last.s === source) { last.c = (last.c || 1) + 1; return; }
        errs.push({ id: 'e' + (++n), k: level, m: String(message).slice(0, 4000), s: source || '', t: Date.now() });
        if (errs.length > 300) errs.shift();
      }
      window.addEventListener('error', function (e) {
        const t = e.target;
        if (t && t !== window && t.tagName) {
          const url = t.currentSrc || t.src || t.href;
          if (url) add('error', 'Could not load ' + url, '');
          return;
        }
        add('error', e.message || 'Script error', (e.filename || '').split('/').pop() + (e.lineno ? ':' + e.lineno : ''));
      }, true);
      window.addEventListener('unhandledrejection', function (e) {
        let r = '';
        try { const x = e.reason; r = x && x.message ? (x.name || 'Error') + ': ' + x.message : (x && x.stack) || String(x); } catch (x) {}
        add('error', 'Unhandled promise: ' + (r || 'no reason given'), '');
      });
      document.addEventListener('securitypolicyviolation', function (e) {
        add('error', 'Refused to load ' + (e.blockedURI || 'something') + ': it breaks the Content Security Policy (' + e.violatedDirective + ')', e.sourceFile ? e.sourceFile + ':' + e.lineNumber : '');
      });
      Object.defineProperty(window, '__keaDev', { value: { errs: errs }, enumerable: false });
    })();
    """#

    /// Reads what Dev View kept, in Kea's world: errors, and every request the page made from its timings.
    static let devRead = #"""
    const d = window.__keaDev;
    const res = performance.getEntriesByType('resource').slice(-400).map(function (r) {
      return { url: r.name, kind: r.initiatorType, ms: Math.round(r.duration), bytes: r.transferSize || r.encodedBodySize || 0,
               status: r.responseStatus || 0, t: Math.round(performance.timeOrigin + r.startTime) };
    });
    return { errs: d ? d.errs.slice() : [], res: res };
    """#

    /// Dev View's recorder, in the page's own world: console messages, and the full details of fetch and
    /// XMLHttpRequest calls, so a request can be copied as cURL. Only local sites, unless `force`.
    static func devRecorder(force: Bool) -> String {
        #"""
        (function () {
          const force = \#(force ? "true" : "false");
          if (window.top !== window) return;
          const KEY = Symbol.for('kea.dev');
          if (!force || window[KEY]) return;
          const logs = [], reqs = []; let n = 0;
          // Puts back what was wrapped, so the Web Inspector shows the page's own lines, not Kea's.
          const undo = [];
          function fmt(a) {
            try {
              if (typeof a === 'string') return a;
              if (a instanceof Error) return a.stack || a.message;
              if (a instanceof Element) return '<' + a.tagName.toLowerCase() + (a.id ? '#' + a.id : '') + '>';
              const j = JSON.stringify(a);
              return j === undefined ? String(a) : j.slice(0, 2000);
            } catch (e) { return String(a); }
          }
          ['log', 'info', 'warn', 'error', 'debug'].forEach(function (level) {
            const orig = console[level];
            if (typeof orig !== 'function') return;
            const wrapped = console[level] = function () {
              try {
                const msg = Array.prototype.map.call(arguments, fmt).join(' ').slice(0, 4000);
                let src = '';
                try {
                  const line = (new Error().stack || '').split('\n')[1] || '';
                  const m = line.match(/(https?:[^\s)]+?):(\d+)(:\d+)?\)?$/);
                  if (m) src = m[1].split('/').pop() + ':' + m[2];
                } catch (e) {}
                const last = logs[logs.length - 1];
                if (last && last.m === msg && last.s === src) last.c = (last.c || 1) + 1;
                else logs.push({ id: 'c' + (++n), k: level === 'warn' ? 'warning' : level === 'debug' ? 'log' : level, m: msg, s: src, t: Date.now() });
                if (logs.length > 500) logs.shift();
              } catch (e) {}
              return orig.apply(this, arguments);
            };
            undo.push(function () { if (console[level] === wrapped) console[level] = orig; });
          });
          function keep(r) { reqs.push(r); if (reqs.length > 300) reqs.shift(); return r; }
          function bodyText(b) {
            if (b == null) return undefined;
            if (typeof b === 'string') return b.slice(0, 20000);
            if (b instanceof URLSearchParams) return b.toString().slice(0, 20000);
            return '[' + ((b.constructor && b.constructor.name) || 'data') + ']';
          }
          const ofetch = window.fetch;
          if (typeof ofetch === 'function') {
            window.fetch = function (input, init) {
              const start = performance.now();
              const r = keep({ id: 'r' + (++n), kind: 'fetch', t: Date.now(), headers: [] });
              try {
                const req = (typeof Request !== 'undefined' && input instanceof Request) ? input : null;
                r.url = new URL(req ? req.url : String(input), location.href).href;
                r.method = String((init && init.method) || (req && req.method) || 'GET').toUpperCase();
                new Headers((init && init.headers) || (req && req.headers) || undefined).forEach(function (v, k) { r.headers.push([k, v]); });
                r.body = bodyText(init && init.body);
              } catch (e) {}
              const p = ofetch.apply(this, arguments);
              p.then(function (res) { r.status = res.status; r.ms = Math.round(performance.now() - start); },
                     function (err) { r.status = 0; r.error = String((err && err.message) || err); r.ms = Math.round(performance.now() - start); });
              return p;
            };
            const wrappedFetch = window.fetch;
            undo.push(function () { if (window.fetch === wrappedFetch) window.fetch = ofetch; });
          }
          const X = window.XMLHttpRequest && XMLHttpRequest.prototype;
          if (X) {
            const open = X.open, send = X.send, set = X.setRequestHeader;
            X.open = function (method, url) {
              try { this.__kea = { id: 'r' + (++n), kind: 'xhr', method: String(method || 'GET').toUpperCase(), url: new URL(String(url), location.href).href, headers: [], t: Date.now() }; } catch (e) {}
              return open.apply(this, arguments);
            };
            X.setRequestHeader = function (k, v) { try { this.__kea && this.__kea.headers.push([String(k), String(v)]); } catch (e) {} return set.apply(this, arguments); };
            X.send = function (body) {
              const r = this.__kea;
              if (r) {
                const start = performance.now();
                r.body = bodyText(body);
                keep(r);
                this.addEventListener('loadend', function () { r.status = this.status; r.ms = Math.round(performance.now() - start); if (!this.status) r.error = 'No reply'; });
              }
              return send.apply(this, arguments);
            };
            undo.push(function () { X.open = open; X.send = send; X.setRequestHeader = set; });
          }
          Object.defineProperty(window, Symbol.for('kea.dev.off'), { value: function () { undo.splice(0).forEach(function (f) { f(); }); }, enumerable: false });
          Object.defineProperty(window, KEY, { value: function () { return { logs: logs.slice(), reqs: reqs.slice() }; }, enumerable: false });
        })();
        """#
    }

    /// The colour at the top edge of the page, for the toolbar.
    /// The site's colours: the top of the page, the page behind it, and what it uses to stand out.
    static let siteColor = #"""
    (function () {
      function solid(c) {
        const m = /rgba?\(([^)]+)\)/.exec(c || '');
        if (!m) return null;
        const p = m[1].split(/[ ,\/]+/).filter(Boolean).map(parseFloat);
        if (p.length >= 4 && p[3] < 0.9) return null;
        return 'rgb(' + Math.round(p[0]) + ',' + Math.round(p[1]) + ',' + Math.round(p[2]) + ')';
      }
      const root = document.documentElement;
      // A page that sets no background shows white, or near black when it says it has a dark side.
      function blank() {
        const said = getComputedStyle(root).colorScheme || '';
        const dark = /dark/.test(said) && (!/light/.test(said) || matchMedia('(prefers-color-scheme: dark)').matches);
        return dark ? 'rgb(30,30,30)' : 'rgb(255,255,255)';
      }
      const page = (document.body && solid(getComputedStyle(document.body).backgroundColor))
        || solid(getComputedStyle(root).backgroundColor) || blank();
      let bar = null;
      const x = Math.floor(innerWidth / 2);
      for (const y of [2, 14]) {
        if (bar) break;
        for (const el of document.elementsFromPoint(x, y)) {
          bar = solid(getComputedStyle(el).backgroundColor);
          if (bar) break;
        }
      }
      function seen(el) {
        const r = el.getBoundingClientRect();
        return r.width >= 24 && r.height >= 14 && r.bottom > 0 && r.top < innerHeight * 2;
      }
      function gather(selector, prop) {
        const out = [];
        let looked = 0;
        for (const el of document.querySelectorAll(selector)) {
          if (++looked > 80 || out.length >= 24) break;
          if (!seen(el)) continue;
          const c = solid(getComputedStyle(el)[prop]);
          if (c) out.push(c);
        }
        return out;
      }
      const said = getComputedStyle(root).accentColor;
      return {
        bar: bar || page,
        scrolled: scrollY > 8,
        page: page,
        accent: said && said !== 'auto' ? (solid(said) || '') : '',
        buttons: gather('button, [role="button"], input[type="submit"], a[class*="btn" i], a[class*="button" i]', 'backgroundColor'),
        links: gather('a[href]', 'color'),
        buttonPairs: (function () {
          const out = [];
          let looked = 0;
          for (const el of document.querySelectorAll('button, [role="button"], input[type="submit"], a[class*="btn" i], a[class*="button" i]')) {
            if (++looked > 80 || out.length >= 24) break;
            if (!seen(el)) continue;
            const s = getComputedStyle(el);
            const fill = solid(s.backgroundColor);
            if (fill) out.push(fill + '|' + (solid(s.color) || ''));
          }
          return out;
        })()
      };
    })()
    """#

    /// Facts used to spot "are you human?" pages.
    static let pageFacts = #"""
    (function () {
      const frames = [];
      for (const f of document.querySelectorAll('iframe')) {
        if (f.closest('.grecaptcha-badge')) continue;
        const r = f.getBoundingClientRect();
        const cs = getComputedStyle(f);
        if (r.width >= 150 && r.height >= 50 && cs.visibility !== 'hidden' && cs.display !== 'none' && f.src) frames.push(f.src.slice(0, 300));
      }
      const widget = !!document.querySelector('.g-recaptcha:not(.grecaptcha-badge), .h-captcha, .cf-turnstile, #px-captcha, #challenge-form, #captcha-container, [data-callback][data-sitekey]');
      const text = document.body ? (document.body.innerText || '') : '';
      return { title: document.title || '', bodyText: text.slice(0, 4000), visibleFrames: frames.slice(0, 20), hasCheckWidget: widget };
    })()
    """#

    /// The visible text of the page. Field values are never part of it.
    static let pageText = #"""
    (function () { return document.body ? (document.body.innerText || '').slice(0, 200000) : ''; })()
    """#

    /// Reports things that failed to load and things that point at blocked hosts, so the app can count them.
    /// Tells Kea what was pressed, so a new window (`PopupGuard`) or another app (`AppLinkRule`) the page opens right
    /// after can be judged.
    /// Runs in every frame, in Kea's own world, before the page's scripts: the page cannot change what it says.
    /// It reads only shape and kind (a link, a video, something to see or not), never words or values.
    static let pressWatch = #"""
    (function () {
      const kea = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.kea;
      if (!kea) return;
      function up(n) { return n.parentElement || (n.getRootNode && n.getRootNode().host) || null; }
      function closest(n, selector) {
        for (let e = n, i = 0; e && i < 60; e = up(e), i++) { if (e.matches && e.matches(selector)) return e; }
        return null;
      }
      function alpha(color) {
        if (!color || color === 'transparent') return 0;
        const m = /\(([^)]+)\)/.exec(color);
        if (!m) return 1;
        const parts = m[1].split(/[\s,\/]+/).filter(function (p) { return /^[\d.]+%?$/.test(p); });
        if (parts.length < 4) return 1;
        const a = parts[3];
        return a.endsWith('%') ? parseFloat(a) / 100 : parseFloat(a);
      }
      // One press sends several events. The first one starts it: the mouse button going down, or the click WebKit makes
      // of a key or of a press by VoiceOver. A click on a label makes a second one like that, right after the first.
      let counted = false, at = 0;
      function part(e) {
        const now = Date.now(), fresh = !counted || now - at > 1000;
        if (e.type === 'keydown') { if (e.repeat) at = now; else counted = false; return ''; }
        at = now;
        const made = e.type === 'click' && e.detail === 0;
        if (made && !fresh) return '';
        if (made || e.type === 'pointerdown') { counted = true; return 'start'; }
        return 'more';
      }
      function note(e) {
        if (!e.isTrusted) return;
        const which = part(e);
        const key = e.type === 'keydown';
        if (key && e.key !== 'Enter' && e.key !== ' ') return;
        try {
          let el = (e.composedPath && e.composedPath()[0]) || e.target;
          if (el && el.nodeType !== 1) el = el.parentElement;
          if (!el || el.nodeType !== 1) el = document.documentElement;
          const vw = Math.max(1, window.innerWidth), vh = Math.max(1, window.innerHeight);
          const isBig = function (n) {
            if (n === document.documentElement || n === document.body) return true;
            const r = n.getBoundingClientRect();
            return r.width * r.height >= 0.2 * vw * vh || (r.width >= 480 && r.height >= 270);
          };
          const box = el.getBoundingClientRect();
          const x = key ? box.left + box.width / 2 : e.clientX, y = key ? box.top + box.height / 2 : e.clientY;
          // A link, and whether it is one you can read or see.
          const a = closest(el, 'a[href], area[href]');
          let link = '';
          if (a) {
            const href = typeof a.href === 'string' ? a.href : (a.href && a.href.baseVal) || '';
            try { link = new URL(href, document.baseURI).href; } catch (err) {}
          }
          const control = closest(el, 'button, a[href], area[href], input, select, textarea, summary, label, [role="button"], [role="link"], [role="menuitem"], [role="tab"], [role="option"]');
          // The work area of an app (a drawing, a sheet, a text editor) is large and opens links by script.
          const surface = closest(el, 'canvas, [contenteditable=""], [contenteditable="true"], [role="application"], [role="document"], [role="textbox"], [role="grid"]');
          // The whole thing that takes the press: the outermost box that shows the hand pointer. A play sign
          // drawn on a poster is small, the poster is not.
          let region = el;
          if (getComputedStyle(el).cursor === 'pointer') {
            for (let n = up(el), i = 0; n && i < 60; n = up(n), i++) {
              if (getComputedStyle(n).cursor !== 'pointer') break;
              region = n;
            }
          }
          const big = isBig(a || region);
          const whole = a || region;
          const wr = whole.getBoundingClientRect();
          const fills = whole === document.documentElement || whole === document.body
            || Math.max(0, Math.min(wr.right, vw) - Math.max(wr.left, 0)) * Math.max(0, Math.min(wr.bottom, vh) - Math.max(wr.top, 0)) >= 0.85 * vw * vh;
          // Something to see: not faded out, and with words, a picture or a small filled shape.
          let opacity = 1;
          for (let n = el, i = 0; n && i < 60; n = up(n), i++) {
            const o = parseFloat(getComputedStyle(n).opacity);
            if (!isNaN(o)) opacity *= o;
          }
          const style = getComputedStyle(el);
          const large = isBig(el);
          const words = Array.prototype.some.call(el.childNodes, function (n) { return n.nodeType === 3 && n.nodeValue.trim().length > 1; });
          const drawn = /^(img|svg|canvas|picture|video|input|select|textarea|button)$/.test(el.localName) || !!closest(el, 'svg')
            || (style.backgroundImage && style.backgroundImage !== 'none');
          const inside = !large && (((el.textContent || '').trim().length > 0) || !!(el.querySelector && el.querySelector('img, svg, canvas, picture, video')));
          const filled = !large && alpha(style.backgroundColor) > 0.1;
          const seen = opacity >= 0.2 && style.visibility !== 'hidden' && (words || drawn || inside || filled);
          // On a video player: a video under the pointer, a video in the same small box, or a frame that is all video.
          const isVideo = function (n) {
            if (!n || n.localName !== 'video') return false;
            const r = n.getBoundingClientRect();
            return r.width >= 200 && r.height >= 110;
          };
          let player = false, under = [];
          try { under = document.elementsFromPoint(x, y) || []; } catch (err) {}
          player = under.some(isVideo);
          // A see-through or large thing lying over a frame: players sit in frames.
          if (!player && (!seen || big)) {
            player = under.some(function (n) {
              if (!/^(iframe|embed|object)$/.test(n.localName) || n === el) return false;
              const r = n.getBoundingClientRect();
              return r.width >= 200 && r.height >= 110;
            });
          }
          for (let n = el, i = 0; n && i < 6 && !player; n = up(n), i++) {
            if (n === document.body || n === document.documentElement) break;
            const v = n.localName === 'video' ? n : (n.querySelector && n.querySelector('video'));
            if (!v) continue;
            const outer = n.getBoundingClientRect(), inner = v.getBoundingClientRect();
            player = isVideo(v) && outer.width * outer.height <= 2.5 * inner.width * inner.height;
            break;
          }
          if (!player && window.top !== window) {
            for (const v of document.querySelectorAll('video')) {
              const r = v.getBoundingClientRect();
              const w = Math.min(r.right, vw) - Math.max(r.left, 0), h = Math.min(r.bottom, vh) - Math.max(r.top, 0);
              if (w > 0 && h > 0 && w * h >= 0.5 * vw * vh) { player = true; break; }
            }
          }
          kea.postMessage({ type: 'press', link: link, seen: !!seen, player: !!player, control: (!!control && !isBig(control)) || !!surface, big: !!big, fills: !!fills,
                             part: which, key: e.type === 'click' && e.detail === 0 });
        } catch (err) {}
      }
      for (const type of ['pointerdown', 'mousedown', 'mouseup', 'click', 'auxclick', 'keydown']) window.addEventListener(type, note, true);
    })();
    """#

    static let blockCounter = #"""
    (function () {
      if (window.top !== window) return;
      const seen = new Set();
      let timer = null, scans = 0;
      function post(urls) {
        const fresh = urls.filter(function (u) { return u && /^https?:/.test(u) && !seen.has(u); });
        if (!fresh.length) return;
        for (const u of fresh) seen.add(u);
        try { window.webkit.messageHandlers.kea.postMessage({ type: 'loads', urls: fresh.slice(0, 200) }); } catch (e) {}
      }
      document.addEventListener('error', function (e) {
        const t = e.target;
        if (t && t !== window && (t.src || t.href)) post([t.src || t.href]);
      }, true);
      function scan() {
        timer = null;
        if (scans++ > 30) return;
        const urls = [];
        for (const el of document.querySelectorAll('script[src], iframe[src], img[src], link[rel="stylesheet"][href]')) urls.push(el.src || el.href);
        post(urls);
      }
      function later() { if (!timer) timer = setTimeout(scan, 1200); }
      new MutationObserver(later).observe(document.documentElement, { childList: true, subtree: true });
      document.addEventListener('DOMContentLoaded', later);
      window.addEventListener('load', later);
    })();
    """#

    /// Wraps a plugin's page script. Unless the user allowed the plugin to see them, password and card
    /// fields read as empty inside the plugin's world. That guard is a safety net, not a wall: the user is
    /// told that code inside a page can see what is typed there, and decides with that in mind.
    static func pluginScript(sites: [String], js: String, css: String, seesSecrets: Bool) -> String {
        let sitesJSON = (try? String(data: JSONSerialization.data(withJSONObject: sites), encoding: .utf8)) ?? "[]"
        let cssJSON = (try? String(data: JSONSerialization.data(withJSONObject: [css]), encoding: .utf8)) ?? "[\"\"]"
        return #"""
        (function () {
          const sites = \#(sitesJSON);
          const host = location.hostname.toLowerCase();
          if (sites.length && !sites.some(function (s) { s = s.toLowerCase(); return host === s || host.endsWith('.' + s); })) return;
          const secret = new WeakSet();
          function isSecret(el) {
            if (\#(seesSecrets ? "true" : "false")) return false;
            if (secret.has(el)) return true;
            const ac = (el.getAttribute && el.getAttribute('autocomplete') || '').toLowerCase();
            if (el.type === 'password' || ac.indexOf('password') >= 0 || ac.indexOf('one-time-code') >= 0 || ac.indexOf('cc-') === 0) { secret.add(el); return true; }
            return false;
          }
          for (const proto of [HTMLInputElement.prototype, HTMLTextAreaElement.prototype]) {
            const d = Object.getOwnPropertyDescriptor(proto, 'value');
            if (!d) continue;
            Object.defineProperty(proto, 'value', { configurable: false, enumerable: d.enumerable,
              get: function () { return isSecret(this) ? '' : d.get.call(this); },
              set: function (v) { if (!isSecret(this)) d.set.call(this, v); } });
          }
          const NativeFormData = FormData;
          globalThis.FormData = function (form) {
            const data = new NativeFormData(form);
            if (form) for (const el of form.elements) if (el.name && isSecret(el)) data.delete(el.name);
            return data;
          };
          const css = \#(cssJSON)[0];
          if (css) { const style = document.createElement('style'); style.textContent = css; (document.head || document.documentElement).appendChild(style); }
          \#(js)
        })();
        """#
    }

    /// Everything the agent tools need: reading the page as an outline, finding an element by its ref,
    /// and the facts the safety rules look at. Called as `__keaPage.<name>(…)`.
    static let agent = #"""
    (function () {
      if (globalThis.__keaPage) return;
      // A page can give an image the name "activeElement", and the document then answers with that image. So the
      // document is asked through the browser's own getters. A page cannot reach those in Kea's world.
      // Always the document of now: a pop-up gets another one when its page arrives, and this script stays.
      const document = (function () {
        const own = {};
        for (const name of ['activeElement', 'body', 'documentElement', 'title']) {
          const get = Object.getOwnPropertyDescriptor(Document.prototype, name).get;
          Object.defineProperty(own, name, { get: function () { return get.call(globalThis.document); } });
        }
        for (const name of ['querySelectorAll', 'getElementById', 'elementFromPoint', 'createRange', 'createTreeWalker']) {
          const ask = Document.prototype[name];
          own[name] = function () { return ask.apply(globalThis.document, arguments); };
        }
        return own;
      })();
      // A form hands out its fields by name: one called "getAttribute" takes the place of the form's own.
      // So a form is never asked by its own methods.
      const E = Element.prototype;
      function attr(el, name) { return E.getAttribute.call(el, name); }
      const askChildren = Object.getOwnPropertyDescriptor(E, 'children').get, askShadow = Object.getOwnPropertyDescriptor(E, 'shadowRoot').get;
      function childrenOf(el) { return askChildren.call(el); }
      const S = { next: 1, ids: new WeakMap(), els: new Map() };

      function refFor(el) {
        let id = S.ids.get(el);
        if (!id) { id = 'e' + (S.next++); S.ids.set(el, id); S.els.set(id, new WeakRef(el)); }
        return id;
      }
      function byRef(ref) {
        const w = S.els.get(ref);
        const el = w && w.deref();
        return el && el.isConnected ? el : null;
      }
      function clean(text, max) {
        const t = (text || '').replace(/\s+/g, ' ').trim();
        return t.length > max ? t.slice(0, max - 1) + '…' : t;
      }
      function shown(el) {
        const cs = getComputedStyle(el);
        if (cs.display === 'none' || cs.visibility === 'hidden' || cs.visibility === 'collapse') return false;
        if (attr(el, 'aria-hidden') === 'true') return false;
        return true;
      }
      function hasBox(el) {
        const r = el.getBoundingClientRect();
        return r.width > 0 && r.height > 0;
      }
      function isSecret(el) {
        const ac = (attr(el, 'autocomplete') || '').toLowerCase();
        return el.type === 'password' || ac.indexOf('password') >= 0 || ac.indexOf('one-time-code') >= 0 || ac.indexOf('cc-') === 0;
      }
      function roleOf(el) {
        const explicit = attr(el, 'role');
        if (explicit) return explicit;
        const tag = el.tagName.toLowerCase();
        if (tag === 'a') return (attr(el, 'href') !== null) ? 'link' : '';
        if (tag === 'button' || tag === 'summary') return 'button';
        if (tag === 'select') return 'combobox';
        if (tag === 'textarea') return 'textbox';
        if (tag === 'input') {
          const t = (el.type || 'text').toLowerCase();
          if (t === 'hidden') return '';
          if (t === 'checkbox') return 'checkbox';
          if (t === 'radio') return 'radio';
          if (t === 'submit' || t === 'button' || t === 'reset' || t === 'image') return 'button';
          if (t === 'range') return 'slider';
          if (t === 'search') return 'searchbox';
          if (t === 'file') return 'file';
          return 'textbox';
        }
        if (el.isContentEditable && (!el.parentElement || !el.parentElement.isContentEditable)) return 'textbox';
        return '';
      }
      const interactiveRoles = new Set(['link', 'button', 'checkbox', 'radio', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio',
        'option', 'switch', 'combobox', 'textbox', 'searchbox', 'slider', 'spinbutton', 'treeitem', 'file']);
      function labelOf(el) {
        const aria = attr(el, 'aria-label');
        if (aria) return clean(aria, 80);
        const by = attr(el, 'aria-labelledby');
        if (by) {
          const t = by.split(/\s+/).map(function (id) { const n = document.getElementById(id); return n ? n.innerText : ''; }).join(' ');
          if (t.trim()) return clean(t, 80);
        }
        const tag = el.tagName.toLowerCase();
        if (tag === 'input' || tag === 'select' || tag === 'textarea') {
          if (el.labels && el.labels.length) { const t = clean(el.labels[0].innerText, 80); if (t) return t; }
          const t = (el.type || '').toLowerCase();
          if (t === 'submit' || t === 'button' || t === 'reset') return clean(el.value || t, 80);
          return clean(attr(el, 'placeholder') || attr(el, 'title') || attr(el, 'name') || '', 80);
        }
        const text = clean(el.innerText, 80);
        if (text) return text;
        const img = el.querySelector('img[alt], svg[aria-label]');
        if (img) return clean(attr(img, 'alt') || attr(img, 'aria-label'), 80);
        return clean(attr(el, 'title') || '', 80);
      }
      function q(text) { return '"' + text.replace(/"/g, "'") + '"'; }

      function describe(el, role) {
        const tag = el.tagName.toLowerCase();
        let line = '[' + refFor(el) + '] ' + role + ' ' + q(labelOf(el));
        if (role === 'link') {
          const href = attr(el, 'href') || '';
          if (href && href[0] !== '#' && href.indexOf('javascript:') !== 0) line += ' → ' + clean(href, 90);
        } else if (tag === 'select') {
          const opts = Array.prototype.slice.call(el.options, 0, 30).map(function (o) { return clean(o.text, 40); });
          line += ' value=' + q(clean(el.selectedOptions[0] ? el.selectedOptions[0].text : '', 40)) + ' options: ' + opts.join(' | ');
          if (el.options.length > 30) line += ' | … ' + (el.options.length - 30) + ' more';
        } else if (role === 'checkbox' || role === 'radio' || role === 'switch') {
          const on = tag === 'input' ? el.checked : attr(el, 'aria-checked') === 'true';
          line += on ? ' (checked)' : ' (not checked)';
        } else if (role === 'textbox' || role === 'searchbox' || role === 'spinbutton') {
          if (tag === 'input' || tag === 'textarea') {
            if (isSecret(el)) line += ' (secret: you cannot read or type here)';
            else if (el.value) line += ' value=' + q(clean(el.value, 120));
            const t = (el.type || '').toLowerCase();
            if (t && t !== 'text' && t !== 'textarea') line += ' type=' + t;
          } else {
            const t = clean(el.innerText, 120);
            if (t) line += ' value=' + q(t);
          }
        }
        if (el.disabled || attr(el, 'aria-disabled') === 'true') line += ' (disabled)';
        if (el.required) line += ' (required)';
        const expanded = attr(el, 'aria-expanded');
        if (expanded) line += expanded === 'true' ? ' (open)' : ' (closed)';
        if (attr(el, 'aria-selected') === 'true' || attr(el, 'aria-current')) line += ' (selected)';
        return line;
      }

      const blockTags = new Set(['p', 'li', 'td', 'th', 'dd', 'dt', 'figcaption', 'blockquote', 'pre', 'label', 'legend', 'caption', 'address']);
      const skipTags = new Set(['script', 'style', 'noscript', 'template', 'head', 'meta', 'link', 'svg', 'canvas', 'video', 'audio', 'object', 'embed', 'br', 'hr']);

      function outline(limit) {
        const out = [];
        let size = 0, cut = false;
        function push(depth, text) {
          if (cut) return;
          const line = '  '.repeat(Math.min(depth, 6)) + text;
          size += line.length + 1;
          if (size > limit) { cut = true; return; }
          out.push(line);
        }
        function ownText(el) {
          let t = '';
          for (const n of el.childNodes) if (n.nodeType === 3) t += n.nodeValue;
          return clean(t, 300);
        }
        function walk(el, depth) {
          if (cut) return;
          const tag = el.tagName.toLowerCase();
          if (skipTags.has(tag)) return;
          if (!shown(el)) return;
          if (tag === 'iframe') { if (hasBox(el)) push(depth, 'frame ' + q(clean(el.title || el.name || '', 60)) + ' (its content is not read) ' + clean(el.src || '', 90)); return; }
          if (tag === 'img') { const alt = clean(attr(el, 'alt') || '', 80); if (alt && hasBox(el)) push(depth, 'image ' + q(alt)); return; }
          const role = roleOf(el);
          if (interactiveRoles.has(role)) {
            if (hasBox(el) || tag === 'option') push(depth, describe(el, role));
            // Links and buttons carry their text in the name. Other controls may hold more controls.
            if (role === 'link' || role === 'button' || role === 'option' || tag === 'select' || tag === 'input' || tag === 'textarea') return;
          } else if (/^h[1-6]$/.test(tag)) {
            const t = clean(el.innerText, 160);
            if (t) push(depth, '#'.repeat(Number(tag[1])) + ' ' + t);
            if (!el.querySelector('a, button, input')) return;
          } else if (tag === 'form') {
            push(depth, 'form ' + q(clean(attr(el, 'aria-label') || attr(el, 'name') || '', 60)) + ':');
            depth += 1;
          } else if (tag === 'nav' || tag === 'main' || tag === 'header' || tag === 'footer' || tag === 'aside' || role === 'dialog' || role === 'alert' || role === 'alertdialog' || tag === 'dialog') {
            push(depth, (role || tag) + (attr(el, 'aria-label') ? ' ' + q(clean(attr(el, 'aria-label'), 60)) : '') + ':');
            depth += 1;
          } else if (tag === 'label' && el.control) {
            // The control carries this text as its name already.
            for (const child of childrenOf(el)) walk(child, depth);
            return;
          } else if (blockTags.has(tag) && !el.querySelector('a, button, input, select, textarea, [role], p, li, div')) {
            const t = clean(el.innerText, 300);
            if (t && hasBox(el)) push(depth, t);
            return;
          } else {
            const t = ownText(el);
            if (t && hasBox(el)) push(depth, t);
          }
          for (const child of childrenOf(el)) walk(child, depth);
          const shadow = askShadow.call(el);
          if (shadow) for (const child of shadow.children) walk(child, depth);
        }
        if (document.body) walk(document.body, 0);
        if (cut) out.push('… the page goes on. Scroll and read again, or use find.');
        return out.join('\n');
      }

      function formFacts(el) {
        const form = el.form || E.closest.call(el, 'form');
        const facts = { formSubmitName: '', formHasPassword: false, formHasPayment: false, formIsSearch: false, submitsForm: false };
        if (!form) return facts;
        const fields = Array.prototype.slice.call(E.querySelectorAll.call(form, 'input, textarea, select'));
        facts.formHasPassword = fields.some(function (f) { return f.type === 'password'; });
        facts.formHasPayment = fields.some(function (f) { return (attr(f, 'autocomplete') || '').toLowerCase().indexOf('cc-') === 0; });
        const texty = fields.filter(function (f) { return f.tagName === 'TEXTAREA' || ['text', 'search', 'email', 'tel', 'url', 'number', ''].indexOf((f.type || '').toLowerCase()) >= 0; });
        const action = (attr(form, 'action') || '').toLowerCase();
        facts.formIsSearch = attr(form, 'role') === 'search' || !!E.closest.call(form, '[role="search"]')
          || fields.some(function (f) { return f.type === 'search'; })
          || (texty.length === 1 && (/^(q|query|search|s|k|keyword|keywords|term)$/i.test(texty[0].name || '') || /search|find|query/.test(action)));
        const submit = E.querySelector.call(form, 'button[type="submit"], input[type="submit"], input[type="image"], button:not([type])');
        if (submit) facts.formSubmitName = labelOf(submit);
        const tag = el.tagName.toLowerCase(), type = (attr(el, 'type') || '').toLowerCase();
        facts.submitsForm = (tag === 'button' && (type === 'submit' || type === '')) || (tag === 'input' && (type === 'submit' || type === 'image'));
        return facts;
      }

      function frameOf(el) { const r = el.getBoundingClientRect(); return [r.left, r.top]; }
      /// Waits until a gliding page has come to rest: at most two and a half seconds, for a long way on a busy Mac.
      async function stillness(el, from) {
        let last = from, same = 0, moved = false;
        const end = performance.now() + 2500;
        for (let i = 0; performance.now() < end && same < 3; i++) {
          await new Promise(function (r) { setTimeout(r, 40); });
          const now = frameOf(el), still = Math.abs(now[0] - last[0]) < 0.6 && Math.abs(now[1] - last[1]) < 0.6;
          if (!still) moved = true;
          same = still && (moved || i > 4) ? same + 1 : 0;
          last = now;
        }
      }
      function spotOf(el) {
        const lines = el.getClientRects();
        const all = el.getBoundingClientRect();
        const r = lines.length ? lines[0] : all;
        if (r.width < 1 || r.height < 1) return { error: 'hidden' };
        // The part of it that is on screen.
        const left = Math.max(r.left, 0), top = Math.max(r.top, 0), right = Math.min(r.right, innerWidth), bottom = Math.min(r.bottom, innerHeight);
        const w = Math.max(right - left, 1), h = Math.max(bottom - top, 1);
        // Its real middle, and the nearest place on screen to that. A click only counts where the thing itself is.
        const mx = r.left + r.width / 2, my = r.top + r.height / 2;
        const cx = Math.min(Math.max(mx, 1), innerWidth - 2), cy = Math.min(Math.max(my, 1), innerHeight - 2);
        const onIt = cx >= r.left && cx <= r.right && cy >= r.top && cy <= r.bottom;
        function hitAt(x, y) { return document.elementFromPoint(x, y); }
        // A little right of the middle and lower down, so the arrow leaves the words free. Only when that is surely
        // the same thing: not a button that sits inside it.
        const sx = Math.min(Math.max(left + w / 2 + Math.min(w * 0.22, 60), 1), innerWidth - 2), sy = Math.min(Math.max(top + h * 0.62, 1), innerHeight - 2);
        const side = hitAt(sx, sy);
        const own = side && (side === el || el.contains(side)) ? side.closest('a, button, input, select, textarea, [role="button"], [role="link"], [role="checkbox"], [role="menuitem"]') : null;
        let x = cx, y = cy, ok = false, sure = false, hit = null;
        // The same part of it as in the middle: a small cross at the end of it is not what was meant.
        if (side && (side === el || el.contains(side) && side === hitAt(cx, cy)) && (!own || own === el || own.contains(el))) { x = sx; y = sy; ok = sure = true; hit = side; }
        else {
          hit = hitAt(cx, cy);
          ok = onIt && !!hit && (hit === el || el.contains(hit) || hit.contains(el));
          if (!ok && onIt && hit) {
            const label = hit.closest('label');
            ok = !!label && (label.control === el || label.contains(el));
          }
          // Hitting only what it lies in can also mean it is scrolled out of sight in there: not sure before it was brought into view.
          sure = ok && (hit === el || el.contains(hit));
        }
        const round = parseFloat(getComputedStyle(el).borderTopLeftRadius) || 0;
        const edge = Math.min(24, innerHeight / 10);
        return { x: x, y: y, left: left, top: top, w: w, h: h, round: Math.min(round, h / 2), ok: ok, sure: sure,
                 inside: (r.top >= edge && r.bottom <= innerHeight - edge || r.height > innerHeight - 2 * edge && r.top < innerHeight / 2 && r.bottom > innerHeight / 2) && mx >= 1 && mx <= innerWidth - 2,
                 off: !onIt, covered: ok || !hit ? '' : clean(hit.tagName.toLowerCase() + ' ' + (hit.innerText || ''), 80) };
      }

      globalThis.__keaPage = {
        outline: function (limit) {
          return { url: location.href, title: document.title, outline: outline(limit || 24000),
                   scroll: Math.round(scrollY) + ' of ' + Math.max(0, Math.round(document.documentElement.scrollHeight - innerHeight)) };
        },
        facts: function (ref) {
          const el = byRef(ref);
          if (!el) return null;
          const tag = el.tagName.toLowerCase();
          return Object.assign({ role: roleOf(el), name: labelOf(el), tag: tag, type: (attr(el, 'type') || '').toLowerCase(),
            autocomplete: attr(el, 'autocomplete') || '', href: attr(el, 'href') || '',
            disabled: !!el.disabled, editable: tag === 'input' || tag === 'textarea' || el.isContentEditable }, formFacts(el));
        },
        /// The last look right before the act: what it is now, where it is, and what lies over it. Nothing moves.
        look: function (ref) {
          const el = byRef(ref);
          return el ? { facts: this.facts(ref), spot: spotOf(el) } : null;
        },
        /// What has the keyboard, if anything.
        keyboard: function () {
          const ref = this.focused();
          return ref ? { ref: ref, facts: this.facts(ref) } : { none: true };
        },
        /// Brings the element into view when it is not, and says where it is and where to click it.
        /// `glide`: the page moves there in steps you can follow.
        locate: async function (ref, glide) {
          const el = byRef(ref);
          if (!el) return { error: 'gone' };
          let spot = spotOf(el);
          if (spot.error || !spot.sure || !spot.inside) {
            const from = frameOf(el);
            el.scrollIntoView({ block: 'center', inline: 'center', behavior: glide ? 'smooth' : 'instant' });
            if (glide) await stillness(el, from);
            if (!el.isConnected) return { error: 'gone' };
            spot = spotOf(el);
            // A page that takes its time, or does its own scrolling: go there at once.
            if (glide && (spot.error || !spot.ok || !spot.inside)) {
              el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
              spot = spotOf(el);
            }
          }
          return spot;
        },
        /// Up to `most` parts of the page that are on screen now, from the top down: what a reader's eye would stop at.
        rows: function (most) {
          const wide = innerWidth, tall = innerHeight, found = [];
          const parts = document.querySelectorAll('h1, h2, h3, h4, li, tr, article, p, [role="listitem"], [role="row"], label, figure, form');
          for (let i = 0; i < parts.length && i < 3000 && found.length < 160; i++) {
            const r = parts[i].getBoundingClientRect();
            if (r.width < Math.min(160, wide * 0.3) || r.height < 14 || r.height > tall * 0.34) continue;
            if (r.top < 4 || r.bottom > tall - 4 || r.left < -4 || r.right > wide + 4) continue;
            if (!shown(parts[i]) || !(parts[i].innerText || '').trim()) continue;
            found.push({ x: r.left, y: r.top, w: r.width, h: r.height });
          }
          found.sort(function (a, b) { return a.y - b.y || b.w - a.w; });
          const rows = [];
          for (const r of found) { const last = rows[rows.length - 1]; if (!last || r.y >= last.y + last.h - 2) rows.push(r); }
          if (rows.length <= most) return rows;
          const out = [];
          for (let i = 0; i < most; i++) out.push(rows[Math.round(i * (rows.length - 1) / (most - 1))]);
          return out;
        },
        /// Puts the caret in a field and selects what is there, ready to be typed over.
        focusForTyping: function (ref, clear) {
          const el = byRef(ref);
          if (!el) return 'gone';
          if (document.activeElement !== el) el.focus();
          if (clear) {
            if (typeof el.select === 'function') el.select();
            else if (el.isContentEditable) { const range = document.createRange(); range.selectNodeContents(el); const sel = getSelection(); sel.removeAllRanges(); sel.addRange(range); }
          } else if (typeof el.setSelectionRange === 'function') {
            try { el.setSelectionRange(el.value.length, el.value.length); } catch (e) {}
          }
          return document.activeElement === el ? 'ok' : 'nofocus';
        },
        /// The ref of the element that has the keyboard, if any.
        focused: function () {
          let el = document.activeElement;
          while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
          return el && el !== document.body && el !== document.documentElement ? refFor(el) : null;
        },
        /// The keyboard is still in this field, and it takes no secret.
        holds: function (ref) {
          const el = byRef(ref);
          let at = document.activeElement;
          while (at && at.shadowRoot && at.shadowRoot.activeElement) at = at.shadowRoot.activeElement;
          return !!el && !!at && (at === el || el.isContentEditable && el.contains(at)) && !isSecret(el) && !isSecret(at);
        },
        valueOf: function (ref) {
          const el = byRef(ref);
          if (!el) return null;
          if (isSecret(el)) return '';
          return el.value !== undefined ? String(el.value) : (el.innerText || '');
        },
        choose: function (ref, wanted) {
          const el = byRef(ref);
          if (!el || el.tagName !== 'SELECT') return 'notselect';
          const want = String(wanted).trim().toLowerCase();
          const options = Array.prototype.slice.call(el.options);
          const match = options.find(function (o) { return o.text.trim().toLowerCase() === want || o.value.toLowerCase() === want; })
            || options.find(function (o) { return o.text.trim().toLowerCase().indexOf(want) >= 0; });
          if (!match) return 'nooption';
          if (match.disabled) return 'disabled';
          el.value = match.value;
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return 'ok:' + match.text.trim();
        },
        scrollBy: async function (direction, glide) {
          const step = Math.round(innerHeight * 0.8);
          if (direction === 'top') scrollTo(0, 0);
          else if (direction === 'bottom') scrollTo(0, document.documentElement.scrollHeight);
          else {
            scrollBy({ top: direction === 'up' ? -step : step, behavior: glide ? 'smooth' : 'instant' });
            if (glide) await stillness(document.documentElement, frameOf(document.documentElement));
          }
          return Math.round(scrollY) + ' of ' + Math.max(0, Math.round(document.documentElement.scrollHeight - innerHeight));
        },
        find: function (text) {
          const want = String(text).toLowerCase();
          const hits = [];
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          let node;
          while ((node = walker.nextNode()) && hits.length < 12) {
            const value = node.nodeValue;
            const at = value.toLowerCase().indexOf(want);
            if (at < 0 || !node.parentElement || !shown(node.parentElement) || !hasBox(node.parentElement)) continue;
            const target = node.parentElement.closest('a, button, [role="button"], [role="link"], label') || node.parentElement;
            const role = roleOf(target);
            hits.push((interactiveRoles.has(role) ? '[' + refFor(target) + '] ' + role + ' ' : '') + q(clean(value.slice(Math.max(0, at - 60), at + 120), 180)));
          }
          return hits;
        }
      };
    })();
    """#
}
