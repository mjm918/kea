import KeaCore
import SwiftUI
import WebKit

/// Find on Page: marks every match in yellow and the one you are at in orange, counts them, and knows how far
/// down the page each one is. WebKit's own search can count and colour, but it paints over any mark for the
/// match you are at, so the page's text is searched here. The marks are CSS highlights: the page itself is not changed.
@MainActor @Observable final class PageFind {
    /// What is looked for. It stays after the bar closes, for the next time.
    var text = ""
    /// How many matches there are. Nil before the first answer.
    private(set) var count: Int?
    /// The place of the match you are at, from 0.
    private(set) var current: Int?
    /// There are more matches than are counted.
    private(set) var more = false
    /// WebKit finds the words where this search cannot look (a part the page keeps to itself): no count then.
    private(set) var elsewhere = false
    /// How far down the page the matches are, 0 to 1, for the marks along the edge.
    private(set) var marks: [Double] = []
    private(set) var currentMark: Double?
    /// Goes up when ⌘F is pressed while the bar is open: the field takes the typing again.
    var focusAsked = 0

    @ObservationIgnored private weak var tab: WebTab?
    /// The frames with their share of the matches, in reading order. The page itself has no frame info.
    @ObservationIgnored private var parts: [(frame: WKFrameInfo?, count: Int)] = []
    /// Every frame a search went into, so each can be cleaned again.
    @ObservationIgnored private var touched: [WKFrameInfo?] = []
    @ObservationIgnored private var asked = 0
    /// The user asked for this search and has not been taken to a match yet. The page changing meanwhile must not make it a quiet one.
    @ObservationIgnored private var owed = false
    @ObservationIgnored private var waiting: Task<Void, Never>?

    /// The bar opened, or the page under it is another one now.
    func start(on tab: WebTab) {
        if self.tab !== tab { clear() }
        self.tab = tab
        look(after: 0)
    }

    /// Looks for `text` a moment after typing stops.
    func look(after milliseconds: Int = 90, quiet: Bool = false) {
        waiting?.cancel()
        if !quiet { owed = true }
        waiting = Task { [weak self] in
            if milliseconds > 0 { try? await Task.sleep(for: .milliseconds(milliseconds)) }
            guard !Task.isCancelled else { return }
            await self?.search(quiet: quiet)
        }
    }

    /// Goes to the match after (or before) this one, round from the last to the first.
    func step(_ by: Int) async {
        waiting?.cancel()
        guard let count, count > 0, let at = current else { return await search(elsewhere: by) }
        await go(to: ((at + by) % count + count) % count, retry: by)
    }

    /// Takes the marks off the page. The match you were at stays selected, so ↩ and copy work on it.
    func clear() {
        waiting?.cancel()
        asked += 1
        wipe()
        tab = nil
    }

    private func wipe() {
        if let view = tab?.webView {
            for frame in touched { view.callAsyncJavaScript("if (globalThis.__keaFind) __keaFind.clear(); return 0", arguments: [:], in: frame, in: PageWorld.kea, completionHandler: nil) }
        }
        (count, current, more, elsewhere, marks, currentMark, parts, touched, owed) = (nil, nil, false, false, [], nil, [], [], false)
    }

    /// The words on the page changed, or it is another page now, while the bar was open. Counts again; the page stays where it is.
    func pageChanged(_ changed: WebTab, new: Bool = false) {
        guard changed === tab, !text.isEmpty else { return }
        if new { elsewhere = false }
        look(after: 0, quiet: true)
    }

    // MARK: Asking the page

    private func search(elsewhere direction: Int? = nil, quiet: Bool = false) async {
        guard let view = tab?.webView else { return }
        asked += 1
        let mine = asked
        let words = text
        let quiet = quiet && !owed
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return wipe()
        }
        var found: [(frame: WKFrameInfo?, count: Int)] = []
        var first: Int?, kept: Int?, total = 0, capped = false, places: [Double] = []
        let frames = await Self.frames(of: view)
        for frame in frames {
            // The bar may have closed meanwhile: nothing goes on the page then.
            guard mine == asked else { return }
            touched.append(frame)
            let answer = await Self.call(Self.script + "\nreturn __keaFind.run(words)", ["words": words], in: frame, of: view)
            guard mine == asked else { return }
            guard let answer = answer as? [String: Any], let n = answer["count"] as? Int else { continue }
            if frame == nil { places = answer["marks"] as? [Double] ?? [] }
            let place = total + (answer["first"] as? Int ?? 0)
            if n > 0, first == nil { first = place }
            // The frame you were in keeps your place, wherever it comes in the order.
            if n > 0, answer["kept"] as? Bool == true { kept = place }
            capped = capped || answer["more"] as? Bool ?? false
            total += n
            found.append((frame, n))
        }
        parts = found
        touched = frames
        owed = false
        (count, more, marks) = (total, capped, places)
        if total > 0 || !quiet { elsewhere = false }
        if let first = kept ?? first {
            await go(to: first, retry: nil, quiet: quiet)
        } else {
            (current, currentMark) = (nil, nil)
            guard !quiet else { return }
            // Not in any text that can be read here. WebKit may still know a place.
            let config = WKFindConfiguration()
            config.backwards = (direction ?? 1) < 0
            view.find(words, configuration: config) { [weak self] result in
                MainActor.assumeIsolated { if let self, mine == self.asked { self.elsewhere = result.matchFound } }
            }
        }
    }

    private func go(to index: Int, retry: Int?, quiet: Bool = false) async {
        guard let view = tab?.webView else { return }
        asked += 1
        let mine = asked
        var left = index
        // At once, so a second press while this one is on its way goes one further.
        current = index
        for (i, part) in parts.enumerated() {
            defer { left -= part.count }
            guard left >= 0, left < part.count else { continue }
            let answer = await Self.call("return globalThis.__keaFind ? __keaFind.go(at, quiet) : null", ["at": left, "quiet": quiet], in: part.frame, of: view) as? [String: Any]
            guard mine == asked else { return }
            // The page changed since: look again, then take the step from where you were.
            if answer == nil || answer?["stale"] as? Bool == true {
                guard let retry else { return }
                await search()
                if let at = current, let count, count > 1 { await go(to: ((at + retry) % count + count) % count, retry: nil) }
                return
            }
            currentMark = part.frame == nil ? answer?["mark"] as? Double : nil
            // A big page that changed is only counted again when you ask for something.
            if answer?["again"] as? Bool == true { look(after: 500, quiet: true) }
            for (j, other) in parts.enumerated() where j != i && other.count > 0 {
                _ = await Self.call("if (globalThis.__keaFind) __keaFind.leave(); return 0", in: other.frame, of: view)
            }
            return
        }
    }

    static func call(_ body: String, _ arguments: [String: Any] = [:], in frame: WKFrameInfo?, of view: WKWebView) async -> Any? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Any?, Never>) in
            view.callAsyncJavaScript(body, arguments: arguments, in: frame, in: PageWorld.kea) { result in
                continuation.resume(returning: try? result.get())
            }
        }
    }

    /// The page (nil), then every frame in it, the ones inside frames too. WebKit has a list but does not publish it;
    /// without it, only the page itself is searched.
    static func frames(of view: WKWebView) async -> [WKFrameInfo?] {
        let list = NSSelectorFromString("_frames:")
        guard view.responds(to: list) else { return [nil] }
        return await withCheckedContinuation { (continuation: CheckedContinuation<[WKFrameInfo?], Never>) in
            let answer: @convention(block) (NSObject?) -> Void = { root in
                var all: [WKFrameInfo?] = [nil]
                func add(_ node: NSObject) {
                    guard node.responds(to: NSSelectorFromString("childFrames")), let children = node.value(forKey: "childFrames") as? [NSObject] else { return }
                    for child in children where all.count < 60 {
                        if child.responds(to: NSSelectorFromString("info")), let info = child.value(forKey: "info") as? WKFrameInfo { all.append(info) }
                        add(child)
                    }
                }
                if let root { add(root) }
                continuation.resume(returning: all)
            }
            view.perform(list, with: answer)
        }
    }

    // MARK: In the page

    /// Runs in Kea's own script world, in every frame.
    static let script = #"""
    globalThis.__keaFind ??= (() => {
      const MOST = 50000, PAINTED = 1500;
      const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'SELECT', 'TITLE', 'HEAD', 'IFRAME', 'OBJECT', 'VIDEO', 'AUDIO', 'CANVAS']);
      const INLINE = new Set(['A', 'ABBR', 'B', 'BDI', 'BDO', 'CITE', 'CODE', 'DATA', 'DEL', 'DFN', 'EM', 'FONT', 'I', 'INS', 'KBD', 'LABEL', 'MARK', 'Q', 'S', 'SAMP', 'SMALL', 'SPAN', 'STRIKE', 'STRONG', 'SUB', 'SUP', 'TIME', 'TT', 'U', 'VAR', 'WBR']);
      const sheet = new CSSStyleSheet();
      sheet.replaceSync('::highlight(kea-find){background-color:rgb(255,255,84);color:#000;text-shadow:none}::highlight(kea-find-here){background-color:rgb(245,154,66);color:#000;text-shadow:none}');
      // WebKit does not mark text that cannot be selected: buttons, menus, tabs. While such text has a match, it can be.
      const selectable = new CSSStyleSheet();
      selectable.replaceSync('*{-webkit-user-select:text !important;user-select:text !important}');
      const wear = (root, one, on) => {
        const has = root.adoptedStyleSheets.includes(one);
        if (on && !has) root.adoptedStyleSheets = [...root.adoptedStyleSheets, one];
        if (!on && has) root.adoptedStyleSheets = root.adoptedStyleSheets.filter(s => s !== one);
        if (on) dressed.add(root);
      };
      // é is found by e, as in other browsers.
      const accents = {};
      for (let c = 0xC0; c < 0x250; c++) {
        const letter = String.fromCharCode(c), plain = letter.normalize('NFD')[0].toLowerCase();
        if (/[a-z]/.test(plain)) accents[plain] = (accents[plain] || '') + letter;
      }

      const FIELD = /^(text|search|email|url|tel|number)$/;
      const field = n => n.nodeType === 1;
      // A box with many lines. Only the words themselves are marked in it: a site can keep a whole file in one.
      const long = n => n.nodeName === 'TEXTAREA';
      const unseen = colour => /^transparent$|^rgba\(.*, 0\)$|\/ 0\)$/.test(colour);

      // `nodes` are the texts of the page, and the boxes with words typed in them.
      let nodes = [], starts = [], text = '', from = [], to = [], at = -1, roots = [], words = '';
      // The match you are at, by its text, to find it again after the page changed; every place that got a style sheet.
      let spot = null, dressed = new Set();
      // Matches in a text box that the page draws itself, over or under the box: where the drawn words are in the line.
      let drawnBy = new Map(), veiled = false;
      let tints = [], fieldTints = [], stale = false, cost = 0, watcher = null, timer = 0, scrolling = 0, bodySize = '', left = null;

      const pattern = w => new RegExp([...w.trim().replace(/\s+/g, ' ')].map(ch => {
        if (ch === ' ') return '\\s+';
        if ("'‘’".includes(ch)) return "['‘’]";
        if ('"“”'.includes(ch)) return '["“”]';
        if ('-‐‑'.includes(ch)) return '[-‐‑]';
        const plain = ch.toLowerCase();
        if (accents[plain]) return '[' + plain + accents[plain] + ']';
        return ch.replace(/[\\^$.*+?()[\]{}|\/]/g, '\\$&');
      }).join(''), 'giu');

      // All the words of the page in one line of text. \0 stands between two blocks, so a match never runs from
      // one paragraph or cell into the next; <b>half</b> a word is still one word.
      const read = () => {
        nodes = []; starts = []; roots = [document]; looseBoxes = new Map();
        const parts = [];
        let length = 0, gap = false;
        const visit = node => {
          for (let n = node.firstChild; n; n = n.nextSibling) {
            if (n.nodeType === 3) {
              const data = n.data;
              if (!data) continue;
              if (gap) { parts.push('\0'); length++; gap = false; }
              nodes.push(n); starts.push(length); parts.push(data); length += data.length;
            } else if (n.nodeType === 1 && !SKIP.has(n.nodeName)) {
              if (n.nodeName === 'BR') { parts.push('\n'); length++; continue; }
              if (n.nodeName === 'TEXTAREA' || n.nodeName === 'INPUT') {
                if ((n.nodeName === 'TEXTAREA' || FIELD.test(n.type)) && n.value) {
                  parts.push('\0'); nodes.push(n); starts.push(length + 1); parts.push(n.value);
                  length += n.value.length + 1; gap = true;
                }
                continue;
              }
              const block = !INLINE.has(n.nodeName);
              if (block) gap = true;
              if (n.shadowRoot) { roots.push(n.shadowRoot); visit(n.shadowRoot); gap = true; }
              visit(n);
              if (block) gap = true;
            }
          }
        };
        // A frame nobody can see has nothing to find.
        if (document.body && innerWidth > 1 && innerHeight > 1) visit(document.body);
        text = parts.join('');
      };

      // Which text a place in that line is in.
      const nodeAt = place => {
        let low = 0, high = starts.length - 1;
        while (low < high) { const mid = (low + high + 1) >> 1; if (starts[mid] <= place) low = mid; else high = mid - 1; }
        return low;
      };
      const said = n => field(n) ? n.value : n.data;
      const owner = n => field(n) ? n : n.parentElement || n.getRootNode().host;
      const ends = (f, t) => {
        const a = nodeAt(f), b = nodeAt(t - 1);
        return {startContainer: nodes[a], startOffset: Math.min(f - starts[a], said(nodes[a]).length), endContainer: nodes[b], endOffset: Math.min(t - starts[b], said(nodes[b]).length)};
      };
      // These words are still on the page as they were read, whatever changed elsewhere.
      const stands = (f, t) => {
        for (let n = nodeAt(f), last = nodeAt(t - 1); n <= last; n++) {
          const now = said(nodes[n]);
          if (!nodes[n].isConnected || !text.startsWith(now, starts[n]) || (n === last && t - starts[n] > now.length)) return false;
        }
        return true;
      };
      const range = (f, t) => {
        const e = ends(f, t), r = e.startContainer.ownerDocument.createRange();
        r.setStart(e.startContainer, e.startOffset); r.setEnd(e.endContainer, e.endOffset);
        return r;
      };
      const box = i => {
        const n = nodes[nodeAt(from[i])];
        if (field(n)) return (long(n) && inField(n, from[i], to[i])[0]) || n.getBoundingClientRect();
        const r = range(from[i], to[i]);
        return r.getClientRects()[0] || r.getBoundingClientRect();
      };

      // A page is not told where the words in a text box are. A copy of the box tells: the same letters on lines as
      // wide, out of sight and gone again before anything is drawn.
      const LETTERS = ['fontFamily', 'fontSize', 'fontWeight', 'fontStyle', 'fontStretch', 'fontKerning', 'fontFeatureSettings', 'fontVariationSettings', 'fontVariantLigatures', 'fontVariantCaps', 'fontVariantNumeric',
        'fontVariantEastAsian', 'letterSpacing', 'wordSpacing', 'lineHeight', 'textTransform', 'textIndent', 'textAlign', 'textRendering', 'tabSize', 'direction', 'whiteSpace', 'overflowWrap', 'wordBreak', 'lineBreak',
        'hyphens', 'webkitTextSizeAdjust', 'paddingTop', 'paddingRight', 'paddingBottom', 'paddingLeft'];
      const bench = document.createElement('div'), copies = new Map();
      const room = bench.attachShadow({mode: 'open'});
      let places = new Map();
      const copyOf = el => {
        if (copies.has(el)) return copies.get(el);
        if (!bench.isConnected) {
          bench.style.cssText = 'all:initial;position:fixed;left:0;top:0;width:1px;height:1px;overflow:hidden;visibility:hidden;pointer-events:none';
          document.documentElement.append(bench);
          queueMicrotask(() => { bench.remove(); room.replaceChildren(); copies.clear(); });
        }
        const copy = document.createElement('div'), style = getComputedStyle(el);
        for (const name of LETTERS) copy.style[name] = style[name];
        copy.style.position = 'absolute'; copy.style.left = '0'; copy.style.top = '0'; copy.style.boxSizing = 'border-box';
        const sides = parseFloat(style.borderLeftWidth) + parseFloat(style.borderRightWidth), whole = el.getBoundingClientRect().width;
        // As exact as it can be told: half a point less room can put a word on the next line.
        copy.style.width = (Math.abs(whole - el.offsetWidth) < 1 ? whole - sides - Math.max(0, Math.round(el.offsetWidth - el.clientWidth - sides)) : el.clientWidth) + 'px';
        copy.textContent = el.value;
        room.append(copy);
        copies.set(el, copy);
        return copy;
      };
      const inField = (el, f, t) => {
        let spots = places.get(f);
        if (!spots) {
          const copy = copyOf(el), zero = copy.getBoundingClientRect(), r = document.createRange(), words = copy.firstChild, start = starts[nodeAt(f)];
          if (!words) return [];
          r.setStart(words, Math.min(f - start, words.length)); r.setEnd(words, Math.min(t - start, words.length));
          spots = [...r.getClientRects()].map(q => [q.left - zero.left, q.top - zero.top, q.width, q.height]);
          places.set(f, spots);
        }
        const area = el.getBoundingClientRect(), x = area.left + el.clientLeft - el.scrollLeft, y = area.top + el.clientTop - el.scrollTop;
        return spots.map(q => new DOMRect(x + q[0], y + q[1], q[2], q[3]));
      };
      // The box shows no words of its own: the page draws them itself, in colour, right over or under it.
      const seeThrough = el => { const style = getComputedStyle(el); return unseen(style.webkitTextFillColor || style.color) || style.opacity === '0'; };
      // The same word in the box and drawn by the page is one match. The box knows them all, also the lines a page only
      // draws when you come near, so its matches stay, and know which drawn words are theirs.
      const pair = () => {
        drawnBy = new Map(); veiled = false;
        const boxes = new Map();
        for (let i = 0; i < from.length; i++) {
          const n = nodes[nodeAt(from[i])];
          if (!long(n)) continue;
          if (!boxes.has(n)) boxes.set(n, seeThrough(n) ? [] : null);
          boxes.get(n)?.push(i);
        }
        const veils = [...boxes].filter(([, list]) => list).map(([el, list]) => ({list, area: el.getBoundingClientRect()}));
        if (!veils.length) return;
        veiled = true;
        const gone = new Set();
        for (let i = 0, looked = 0; i < from.length && looked < 4000; i++) {
          if (field(nodes[nodeAt(from[i])])) continue;
          looked++;
          const r = box(i), y = r.top + r.height / 2;
          for (const {list, area} of veils) {
            if (r.right < area.left || r.left > area.right || y < area.top || y > area.bottom) continue;
            let low = 0, high = list.length;
            while (low < high) { const mid = (low + high) >> 1; if (box(list[mid]).bottom < y) low = mid + 1; else high = mid; }
            for (; low < list.length; low++) {
              const q = box(list[low]);
              if (q.top > y) break;
              if (!drawnBy.has(from[list[low]]) && Math.min(q.right, r.right) - Math.max(q.left, r.left) > r.width * 0.4) { drawnBy.set(from[list[low]], [from[i], to[i]]); gone.add(i); break; }
            }
            if (gone.has(i)) break;
          }
        }
        if (gone.size) { from = from.filter((_, i) => !gone.has(i)); to = to.filter((_, i) => !gone.has(i)); }
      };
      // The words to mark for a match: the drawn ones, where the page draws them.
      const drawn = i => { const own = drawnBy.get(from[i]); return own && stands(own[0], own[1]) ? own : [from[i], to[i]]; };
      // Text in a folded or hidden part is not counted: you could not see it.
      const seen = () => {
        const known = new Map();
        const check = el => {
          if (!el) return true;
          if (known.has(el)) return known.get(el);
          let yes = el.checkVisibility({visibilityProperty: true, contentVisibilityAuto: false});
          if (!yes && getComputedStyle(el).display === 'contents') yes = check(el.parentElement || el.getRootNode().host);
          known.set(el, yes);
          return yes;
        };
        const drawn = new Map();
        return (start, end) => {
          const i = nodeAt(start), n = nodes[i];
          if (drawn.has(i)) return drawn.get(i);
          let yes = check(owner(n));
          // A speck that only takes the typing, as code editors have, shows nobody its words.
          if (yes && long(n)) { const style = getComputedStyle(n); yes = n.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight) > 8; }
          if (yes && !field(n)) {
            // Text the page does not draw at all, such as loose words in a folded <details>.
            const r = n.ownerDocument.createRange();
            r.setStart(n, start - starts[i]); r.setEnd(n, Math.min(end - starts[i], n.length));
            yes = r.getClientRects().length > 0;
          }
          drawn.set(i, yes);
          return yes;
        };
      };

      // WebKit gives no mark to words that stand loose in a box: straight in a flex or grid box, or beside a block.
      // Those get their colour as part of the box's own background, right behind the words.
      let looseBoxes = new Map();
      const boxOf = el => { while (el && el !== document.body && getComputedStyle(el).display === 'contents') el = el.parentElement || el.getRootNode().host; return el; };
      const holdsBlock = el => {
        for (const child of el.children) {
          const style = getComputedStyle(child), d = style.display;
          if (d === 'contents' ? holdsBlock(child) : !/^(none|inline|ruby)/.test(d) && style.float === 'none' && !/absolute|fixed/.test(style.position)) return true;
        }
        return false;
      };
      const loose = el => {
        if (!looseBoxes.has(el)) {
          const d = getComputedStyle(el).display;
          looseBoxes.set(el, /flex|grid|^(inline-)?table$|table-row/.test(d) || (d !== 'inline' && holdsBlock(el)));
        }
        return looseBoxes.get(el);
      };
      const light = el => {
        const c = getComputedStyle(el).color.match(/^rgba?\((\d+), (\d+), (\d+)/);
        return !!c && 0.299 * c[1] + 0.587 * c[2] + 0.114 * c[3] > 150;
      };
      const layers = list => { const out = ['']; let deep = 0; for (const ch of list) { if (ch === '(') deep++; if (ch === ')') deep--; if (ch === ',' && !deep) out.push(''); else out[out.length - 1] += ch; } return out.map(x => x.trim()); };
      const backing = (el, spots, veil) => {
        const now = getComputedStyle(el), root = document.documentElement, page = getComputedStyle(root);
        // The background of the body is the background of the whole page, when the page has none.
        const whole = el === document.body && page.backgroundImage === 'none' && unseen(page.backgroundColor);
        const area = (whole ? root : el).getBoundingClientRect(), pale = light(el);
        const across = area.left + (whole ? root : el).clientLeft - (whole ? 0 : el.scrollLeft), top = area.top + (whole ? root : el).clientTop - (whole ? 0 : el.scrollTop);
        const image = [], position = [], size = [];
        spots.sort((a, b) => b.here - a.here);
        for (const spot of spots) for (const r of spot.rects) {
          // The page's own words can be over this box or under it: they are read through the colour.
          const colour = veil ? (spot.here ? 'rgba(245,140,40,0.6)' : 'rgba(255,225,0,0.45)') : spot.here ? (pale ? 'rgb(190,84,0)' : 'rgb(245,154,66)') : (pale ? 'rgb(122,100,0)' : 'rgb(255,255,84)');
          image.push('linear-gradient(' + colour + ',' + colour + ')');
          position.push((r.left - across) + 'px ' + (r.top - top) + 'px'); size.push(r.width + 'px ' + r.height + 'px');
        }
        const n = image.length, had = now.backgroundImage === 'none' ? [] : layers(now.backgroundImage);
        const keep = list => { const all = layers(list); return had.map((_, i) => all[i % all.length]); };
        const all = (mine, list) => [...mine, ...keep(list)].join(', ');
        const each = value => Array(n).fill(value);
        const frame = {
          backgroundImage: [...image, ...had].join(', '), backgroundPosition: all(position, now.backgroundPosition), backgroundSize: all(size, now.backgroundSize),
          backgroundRepeat: all(each('no-repeat'), now.backgroundRepeat), backgroundOrigin: all(each('padding-box'), now.backgroundOrigin),
          backgroundClip: all(each('border-box'), now.backgroundClip), backgroundAttachment: all(each(whole ? 'scroll' : 'local'), now.backgroundAttachment),
        };
        return () => el.animate([frame, frame], {duration: 1, fill: 'both'});
      };

      // WebKit draws too thin a strip again when a mark changes on a tall line (one with raised numbers), and the
      // old colour stays in the rest. A change of text colour nobody can see makes it draw the whole block.
      let shown = new Map();
      const redraw = next => {
        const near = innerHeight * 3;
        for (const el of new Set([...shown.keys(), ...next.keys()])) {
          const a = shown.get(el), b = next.get(el);
          if (a && b && a.marks === b.marks) continue;
          const r = el.getBoundingClientRect();
          if (!(a && a.here) && !(b && b.here) && (r.bottom < -near || r.top > near)) continue;
          const colour = 'color-mix(in srgb, ' + getComputedStyle(el).webkitTextStrokeColor + ' 99%, black)';
          el.animate({webkitTextStrokeColor: [colour, colour]}, {duration: 1});
        }
        shown = next;
      };
      const blockOf = el => { while (el !== document.body && /^(inline|contents|ruby)$/.test(getComputedStyle(el).display) && (el.parentElement || el.getRootNode().host)) el = el.parentElement || el.getRootNode().host; return el; };

      const paint = middle => {
        // A page with thousands of matches gets the ones around you marked; scrolling marks the next ones.
        const a = Math.max(0, middle - PAINTED / 2), marks = new Highlight(), here = new Highlight();
        for (const t of tints) t.cancel();
        tints = [];
        const boxes = new Map(), spots = new Map(), blocks = new Map(), next = new Map();
        for (let i = a, n = Math.min(from.length, a + PAINTED); i < n; i++) {
          const [f, t] = drawn(i), node = nodes[nodeAt(f)], el = owner(node);
          // The words in a text box have their own turn.
          if (long(node)) continue;
          // A mark needs a text with a style of its own. The words of a plain button and of a one-line field have none:
          // the whole button or field is coloured, by an animation that stands still, so its style stays as it was.
          if (field(node) || el.nodeName === 'BUTTON') { if (i === at || !boxes.has(el)) boxes.set(el, i === at); }
          else {
            const around = boxOf(el);
            if (around && loose(around)) {
              if (!spots.has(around)) spots.set(around, []);
              spots.get(around).push({here: i === at, rects: [...range(f, t).getClientRects()]});
            } else {
              (i === at ? here : marks).add(new StaticRange(ends(f, t)));
              if (!blocks.has(el)) blocks.set(el, blockOf(el));
              const block = blocks.get(el), had = next.get(block) || {marks: '', here: false};
              next.set(block, {marks: had.marks + f + '-' + t + (i === at ? '!' : ' '), here: had.here || i === at});
            }
          }
        }
        redraw(next);
        const ready = [...spots].map(([el, list]) => backing(el, list));
        for (const put of ready) tints.push(put());
        for (const [el, now] of boxes) {
          const colour = now ? 'rgb(245,154,66)' : 'rgb(255,255,84)';
          tints.push(el.animate({backgroundColor: [colour, colour], color: ['#000', '#000'], outline: ['2px solid ' + colour, '2px solid ' + colour]}, {duration: 1, fill: 'both'}));
        }
        here.priority = 1;
        // Taken off first: WebKit does not draw the old places again when a mark is only replaced.
        CSS.highlights.delete('kea-find'); CSS.highlights.delete('kea-find-here');
        CSS.highlights.set('kea-find', marks);
        CSS.highlights.set('kea-find-here', here);
        paintFields();
      };
      // The words in text boxes, as part of the box's own background. Only near what you see: the box can be a whole file tall.
      let boxed = false;
      const paintFields = () => {
        for (const t of fieldTints) t.cancel();
        fieldTints = [];
        const spots = new Map(), near = innerHeight * 1.5;
        boxed = false;
        for (let k = 0; k < nodes.length; k++) {
          const el = nodes[k];
          if (!long(el) || !el.isConnected || el.value !== text.slice(starts[k], starts[k] + el.value.length)) continue;
          const last = starts[k] + el.value.length;
          let low = 0, high = from.length;
          while (low < high) { const mid = (low + high) >> 1; if (from[mid] < starts[k]) low = mid + 1; else high = mid; }
          if (low >= from.length || from[low] >= last) continue;
          boxed = true;
          resized.observe(el);
          const area = el.getBoundingClientRect(), top = Math.max(-near, area.top - near), bottom = Math.min(innerHeight + near, area.bottom + near);
          let end = from.length;
          for (let a = low, b = from.length; a < b; ) { const mid = (a + b) >> 1; if (from[mid] >= last || box(mid).top > bottom) b = end = mid; else a = mid + 1; }
          for (let a = low, b = end; a < b; ) { const mid = (a + b) >> 1; if (box(mid).bottom < top) a = low = mid + 1; else b = mid; }
          const list = [];
          for (let i = low; i < end && list.length < 400; i++) if (drawn(i)[0] === from[i]) list.push({here: i === at, rects: inField(el, from[i], to[i])});
          if (list.length) spots.set(el, list);
        }
        const ready = [...spots].map(([el, list]) => backing(el, list, seeThrough(el)));
        for (const put of ready) fieldTints.push(put());
      };
      // The first match that is not above what you see. They go down the page, near enough.
      const firstSeen = () => {
        let low = 0, high = from.length;
        while (low < high) { const mid = (low + high) >> 1; if (box(mid).bottom < 0) low = mid + 1; else high = mid; }
        return low < from.length ? low : 0;
      };
      const onScroll = () => {
        if ((from.length <= PAINTED && !boxed) || scrolling) return;
        scrolling = setTimeout(() => { scrolling = 0; if (!from.length) return; if (from.length > PAINTED) paint(firstSeen()); else paintFields(); }, 120);
      };
      const widths = new WeakMap();
      const resized = new ResizeObserver(seen => {
        const size = document.body.offsetWidth + ' ' + document.body.offsetHeight;
        let other = false;
        for (const {target} of seen) if (long(target)) { other ||= widths.has(target) && widths.get(target) !== target.clientWidth; widths.set(target, target.clientWidth); }
        if (size === bodySize && !other) return;
        bodySize = size;
        places = new Map();
        if (from.length) paint(at < 0 ? firstSeen() : at);
      });
      const onChange = seen => {
        // Kea's own copy of a text box, there and gone again, is no change.
        if (Array.isArray(seen) && seen.every(m => m.type === 'childList' && [...m.addedNodes, ...m.removedNodes].every(n => n === bench))) return;
        stale = true;
        // Slow pages are looked through again when you ask for the next match, not by themselves.
        if (cost > 120 || timer) return;
        timer = setTimeout(() => { timer = 0; window.webkit.messageHandlers.kea.postMessage({type: 'find'}); }, Math.max(veiled ? 250 : 700, cost * 20));
      };
      // Typing moves the words from under their marks.
      const onTyped = e => {
        if (!boxed || !long(e.target)) return;
        for (const t of fieldTints) t.cancel();
        fieldTints = [];
        onChange();
      };

      // How far down the page: of what scrolls, the page itself or the one big part an app scrolls.
      const place = r => {
        const page = document.scrollingElement;
        return page && page.scrollHeight > innerHeight * 1.05 ? (r.top + page.scrollTop) / page.scrollHeight : null;
      };

      // A frame cannot tell by itself which part of it is in sight on the page around it.
      const inSight = el => new Promise(done => {
        const eye = new IntersectionObserver(seen => {
          const last = seen[seen.length - 1];
          eye.disconnect(); done(last.intersectionRatio > 0.98 || last.intersectionRect.height > innerHeight / 2);
        });
        eye.observe(el);
        setTimeout(() => { eye.disconnect(); done(false); }, 150);
      });
      const reveal = async i => {
        const el = owner(ends(from[i], to[i]).startContainer);
        if (window !== window.top && !(await inSight(el))) el.scrollIntoView({block: 'center', inline: 'nearest'});
        for (let p = el; p && p !== document.body && p !== document.documentElement; p = p.parentElement || p.getRootNode().host) {
          const down = p.scrollHeight > p.clientHeight + 1, across = p.scrollWidth > p.clientWidth + 1;
          if (!down && !across) continue;
          const style = getComputedStyle(p), r = box(i), b = p.getBoundingClientRect();
          if (down && /auto|scroll|overlay/.test(style.overflowY) && (r.top < b.top + 4 || r.bottom > b.bottom - 4))
            p.scrollTo({top: p.scrollTop + r.top - b.top - p.clientHeight / 2, behavior: 'instant'});
          if (across && /auto|scroll|overlay/.test(style.overflowX) && (r.left < b.left || r.right > b.right))
            p.scrollTo({left: p.scrollLeft + r.left - b.left - p.clientWidth / 3, behavior: 'instant'});
        }
        // In sight, and not at the very edge, where a page's own bar may lie over it.
        const r = box(i);
        const down = r.top < innerHeight * 0.12 || r.bottom > innerHeight * 0.92, across = r.left < 0 || r.right > innerWidth;
        if (down || across) scrollTo({top: down ? scrollY + r.top - innerHeight * 0.4 : scrollY, left: across ? scrollX + r.left - innerWidth / 3 : scrollX, behavior: 'instant'});
      };

      const api = {
        run(wanted) {
          const begun = performance.now();
          // The match left selected by the last search would lie grey over its mark.
          const picked = getSelection();
          if (left && picked.anchorNode === left[0] && picked.anchorOffset === left[1]) picked.removeAllRanges();
          left = null;
          // Stay at the match you are at while more letters come, if it still fits.
          if (wanted !== words || stale || !nodes.length) read();
          words = wanted; stale = false;
          clearTimeout(timer); timer = 0;
          from = []; to = []; at = -1; drawnBy = new Map(); places = new Map();
          const visible = seen(), find = pattern(wanted);
          let more = false;
          for (let m; (m = find.exec(text)); ) {
            if (!m[0]) { find.lastIndex++; continue; }
            if (!visible(m.index, m.index + m[0].length)) continue;
            if (from.length === MOST) { more = true; break; }
            from.push(m.index); to.push(m.index + m[0].length);
          }
          pair();
          for (const root of roots) wear(root, sheet, true);
          const asked = new Set();
          let locked = false;
          for (let i = 0; i < from.length && asked.size < 400 && !locked; i++) {
            const node = nodes[nodeAt(drawn(i)[0])], el = owner(node);
            if (!field(node) && el.nodeName !== 'BUTTON' && !asked.has(el)) { asked.add(el); locked = getComputedStyle(el).webkitUserSelect === 'none'; }
          }
          if (locked) for (const root of roots) wear(root, selectable, true);
          if (!watcher) {
            watcher = new MutationObserver(onChange);
            watcher.observe(document.documentElement, {childList: true, characterData: true, subtree: true});
            bodySize = document.body ? document.body.offsetWidth + ' ' + document.body.offsetHeight : '';
            if (document.body) resized.observe(document.body);
            addEventListener('scroll', onScroll, {capture: true, passive: true});
            addEventListener('input', onTyped, {capture: true, passive: true});
          }
          let first = 0, kept = false;
          if (from.length) {
            const n = spot ? nodes.indexOf(spot.node) : -1;
            if (n >= 0) {
              kept = true;
              const was = starts[n] + spot.offset;
              let low = 0, high = from.length;
              while (low < high) { const mid = (low + high) >> 1; if (from[mid] < was) low = mid + 1; else high = mid; }
              first = low % from.length;
            } else first = firstSeen();
          }
          paint(first);
          const marks = new Set(), jump = Math.max(1, Math.ceil(from.length / 1200));
          for (let i = 0; i < from.length; i += jump) { const p = place(box(i)); if (p !== null) marks.add(Math.round(p * 500) / 500); }
          cost = performance.now() - begun;
          return {count: from.length, first, kept, more, marks: [...marks], cost};
        },
        async go(i, quiet) {
          if (i >= from.length || !stands(from[i], to[i])) return {stale: true};
          at = i;
          const e = ends(from[i], to[i]);
          spot = {node: e.startContainer, offset: e.startOffset};
          paint(i);
          if (!quiet) await reveal(i);
          if (at !== i) return {mark: null};
          // Far down a tall text box nothing was marked yet.
          if (boxed) paintFields();
          return {mark: place(box(i)), again: stale && cost > 120};
        },
        leave() { spot = null; if (at < 0) return; const was = at; at = -1; if (from.length) paint(was); },
        clear() {
          if (at >= 0 && at < from.length && stands(...drawn(at))) {
            const e = ends(...drawn(at));
            if (!field(e.startContainer) && !field(e.endContainer)) {
              getSelection().setBaseAndExtent(e.startContainer, e.startOffset, e.endContainer, e.endOffset);
              left = [e.startContainer, e.startOffset];
            }
          }
          for (const t of [...tints, ...fieldTints]) t.cancel();
          tints = []; fieldTints = []; boxed = false; drawnBy = new Map(); veiled = false; places = new Map();
          CSS.highlights.delete('kea-find'); CSS.highlights.delete('kea-find-here');
          redraw(new Map());
          for (const root of dressed) { wear(root, sheet, false); wear(root, selectable, false); }
          dressed = new Set(); spot = null;
          if (watcher) { watcher.disconnect(); watcher = null; resized.disconnect(); removeEventListener('scroll', onScroll, {capture: true}); removeEventListener('input', onTyped, {capture: true}); }
          clearTimeout(timer); timer = 0;
          nodes = []; starts = []; looseBoxes = new Map(); text = ''; from = []; to = []; at = -1; roots = []; words = ''; stale = false;
        },
      };
      // A page left with the bar open must not come back marked from the back button.
      addEventListener('pagehide', () => api.clear());
      return api;
    })();
    """#
}
