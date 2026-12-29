import Foundation

/// Two things WebKit does differently from Chrome, which break sites that were only ever tried in Chrome.
/// The script runs in the page itself, before the page's own scripts, in the main frame only.
public enum SiteFixes {
    /// What Kea calls in the page when a new page is about to load here (`true`), or did not come after all (`false`).
    public static func leaving(_ on: Bool) -> String { "window[Symbol.for('kea.leave')]?.(\(on)); null" }

    /// Whether opening `new` over `old` takes the page away. A jump inside the page does not.
    public static func leaves(from old: URL?, to new: URL, reload: Bool) -> Bool {
        guard let old else { return false }
        if reload || new.fragment == nil { return true }
        func bare(_ url: URL) -> String { String(url.absoluteString.prefix { $0 != "#" }) }
        return bare(old) != bare(new)
    }

    public static let script = dates + requests

    /// Dates such as "2026-01-02 03:04:05 UTC" or "2026-01-02 03:04:05 +0800", the way Rails and others write
    /// them. Chrome and Firefox read them, WebKit says "Invalid Date" because of the space before the zone.
    /// Only a date WebKit could not read is looked at again; everything else is WebKit's own answer.
    /// It is handed over with two digits everywhere: "2026-1-2 03:04:05Z" WebKit reads hours off.
    static let dates = #"""
    (function () {
      const N = Date, parse = N.parse, apply = Reflect.apply, make = Reflect.construct;
      if (!isNaN(parse('2026-01-02 03:04:05 UTC'))) return;
      const getTime = N.prototype.getTime, setTime = N.prototype.setTime, exec = RegExp.prototype.exec;
      const spaced = /^\s*(\d{4})-(\d{1,2})-(\d{1,2}) (\d{1,2}):(\d{2})(?::(\d{2}(?:\.\d+)?))? (?:(?:utc|gmt|z)|([+-]\d{2})(?::?(\d{2}))?)\s*$/i;
      function two(part) { return part.length < 2 ? '0' + part : part; }
      function again(text) {
        const m = apply(exec, spaced, [text]);
        if (!m) return NaN;
        return parse(m[1] + '-' + two(m[2]) + '-' + two(m[3]) + 'T' + two(m[4]) + ':' + m[5] + ':' + (m[6] || '00') + (m[7] ? m[7] + ':' + (m[8] || '00') : 'Z'));
      }
      function D(a, b, c, d, e, f, g) {
        const made = new.target;
        if (!made) return N();
        const n = arguments.length;
        if (n === 0) return made === D ? new N() : make(N, [], made);
        if (n > 1) return make(N, arguments, made === D ? N : made);
        const date = made === D ? new N(a) : make(N, [a], made);
        if (typeof a === 'string' && isNaN(apply(getTime, date, []))) {
          const t = again(a);
          if (t === t) apply(setTime, date, [t]);
        }
        return date;
      }
      for (const key of Reflect.ownKeys(N)) {
        if (key === 'parse') continue;
        const own = Object.getOwnPropertyDescriptor(D, key);
        if (!own || own.configurable) Object.defineProperty(D, key, Object.getOwnPropertyDescriptor(N, key));
      }
      Object.defineProperty(D, 'prototype', { value: N.prototype, writable: false });
      Object.defineProperty(D, 'parse', { writable: true, enumerable: false, configurable: true, value: ({ parse(text) {
        const t = parse(text);
        return t !== t && typeof text === 'string' ? again(text) : t;
      } }).parse });
      Object.defineProperty(N.prototype, 'constructor', { value: D, writable: true, enumerable: false, configurable: true });
      Object.defineProperty(globalThis, 'Date', { value: D, writable: true, enumerable: false, configurable: true });
    })();

    """#

    /// When a page is left while it still waits for answers, WebKit cuts those requests off at once and tells
    /// the page they failed. Chrome keeps quiet. Some sites take the failure for "signed out" and sign the
    /// user out. So what fails in the moment the page is being left is kept back. The page still hears it when
    /// it turns out to stay (the link was a download, or loading was stopped), or when it is shown again.
    static let requests = #"""
    (function () {
      if (typeof XMLHttpRequest !== 'function') return;
      const now = performance.now.bind(performance), apply = Reflect.apply, listen = EventTarget.prototype.addEventListener;
      const start = setTimeout.bind(window), stop = clearTimeout.bind(window);
      let until = 0, timer = 0;
      const held = [];
      function leaving() { return until > 0 && now() < until; }
      function keep(tell) {
        held.push(tell);
        // The page is still here after a minute and nobody said why: it hears the truth.
        if (!timer) timer = start(stays, 60000);
      }
      function stays() {
        until = 0;
        stop(timer); timer = 0;
        for (const tell of held.splice(0)) { try { tell(); } catch (e) { start(function () { throw e; }); } }
      }
      Object.defineProperty(window, Symbol.for('kea.leave'), { value: function (on) {
        // The cut comes right behind this call. What fails later than that failed by itself.
        if (on) until = now() + 1500; else stays();
      } });
      apply(listen, window, ['pageshow', function (e) { if (e.persisted) stays(); }]);

      const late = new WeakMap(), X = XMLHttpRequest.prototype, send = X.send;
      function watch(e) {
        const x = this, events = late.get(x);
        if (!e.isTrusted || !events) return;
        const first = !events.length;
        if (first && !(leaving() && x.readyState === 4 && x.status === 0)) return;
        e.stopImmediatePropagation();
        events.push(e.type === 'readystatechange' ? new Event(e.type) : new ProgressEvent(e.type, { loaded: e.loaded, total: e.total, lengthComputable: e.lengthComputable }));
        if (first) keep(function () {
          // Not when the page has sent it again meanwhile.
          if (late.get(x) !== events) return;
          late.set(x, []);
          for (const event of events) x.dispatchEvent(event);
        });
      }
      X.send = function (body) {
        if (!late.has(this) && this instanceof XMLHttpRequest)
          for (const type of ['readystatechange', 'error', 'abort', 'timeout', 'loadend']) apply(listen, this, [type, watch, true]);
        if (this instanceof XMLHttpRequest) late.set(this, []);
        return apply(send, this, arguments);
      };

      const ask = window.fetch;
      if (typeof ask !== 'function') return;
      function quiet(answer) {
        return answer.then(null, function (error) {
          if (!(leaving() && error instanceof TypeError)) throw error;
          return new Promise(function (_, no) { keep(function () { no(error); }); });
        });
      }
      window.fetch = function fetch(input) { return quiet(apply(ask, this, arguments)); };
      // Cut off halfway, an answer fails where it is read.
      const R = Response.prototype;
      for (const name of ['json', 'text', 'arrayBuffer', 'blob', 'formData']) {
        const read = R[name];
        if (typeof read === 'function') R[name] = ({ [name]() { return quiet(apply(read, this, arguments)); } })[name];
      }
    })();
    """#
}
