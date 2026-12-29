import AppKit
import SwiftUI
import WebKit

// Pages that stop answering: one cause Kea keeps away, and a way out of all others.

extension PageScripts {
    /// WebKit hangs a page for good (macOS 27.2) when all of this is true:
    /// - something on the Mac reads the screen through accessibility: VoiceOver, a translator, a window manager;
    /// - a list item has its bullet outside, and no text of its own before the first block in it;
    /// - the first line in that block is CSS text laid out as a block: `h3::before { content: "…"; display: block }`.
    /// Google's own Gmail page has such a list. Laid out as a grid, the text looks the same and nothing hangs.
    static let listText = #"""
    (() => {
      const mark = 'data-kea-list-text';
      const flow = s => s.display !== 'none' && s.position !== 'absolute' && s.position !== 'fixed' && s.float === 'none';
      const inline = s => /^(inline|ruby|contents|-webkit-inline)/.test(s.display);
      // What holds the first line: false when it is real text (or something harmless), an element and which of its
      // two CSS texts, or nothing at all when there is no line in here.
      function css(el, which, own) {
        const s = getComputedStyle(el, '::' + which);
        if (!s.content || s.content === 'none' || s.content === 'normal' || s.content === '""' || !flow(s)) return;
        return own || inline(s) || /^(grid|flex|table)$/.test(s.display) ? false : [el, which, /^url\(/.test(s.content)];
      }
      function first(el, own, depth) {
        let found = css(el, 'before', own);
        if (found !== undefined || depth > 12) return found;
        for (const node of el.childNodes) {
          if (node.nodeType === 3) { if (/\S/.test(node.data)) return false; continue; }
          if (node.nodeType !== 1) continue;
          const s = getComputedStyle(node);
          if (!flow(s)) continue;
          if (inline(s)) return false;
          found = first(node, false, depth + 1);
          if (found !== undefined) return found;
        }
        return css(el, 'after', own);
      }
      const seen = new WeakSet();
      let styled = false;
      function check() {
        for (const li of document.getElementsByTagName('li')) {
          if (seen.has(li)) continue;
          seen.add(li);
          const s = getComputedStyle(li);
          if (s.display !== 'list-item' || s.listStylePosition !== 'outside' || (s.listStyleType === 'none' && s.listStyleImage === 'none')) continue;
          const found = first(li, true, 0);
          if (!found) continue;
          if (!styled) {
            styled = true;
            const sheet = new CSSStyleSheet();
            sheet.replaceSync(['before', 'after'].map(w => `[${mark}~=${w}]::${w}{display:grid!important}[${mark}~=${w}-picture]::${w}{display:flex!important;align-items:flex-start!important}`).join(''));
            document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
          }
          found[0].setAttribute(mark, found[1] + (found[2] ? '-picture' : ''));
        }
      }
      let due = false;
      const soon = () => { if (!due) { due = true; requestAnimationFrame(() => { due = false; check(); }); } };
      const again = () => { for (const li of document.getElementsByTagName('li')) seen.delete(li); check(); };
      new MutationObserver(soon).observe(document, { childList: true, subtree: true });
      document.addEventListener('DOMContentLoaded', again);
      addEventListener('load', e => { if (e.target === document || e.target.tagName === 'LINK' || e.target.tagName === 'STYLE') again(); }, true);
    })();
    """#
}

extension WebTab {
    /// WebKit tells when a click or a key press got no answer from the page for three seconds.
    @objc(_webViewWebProcessDidBecomeUnresponsive:)
    func pageStoppedAnswering(_ webView: WKWebView) {
        // A page that waits at a breakpoint in the Web Inspector is not stuck.
        guard webView === self.webView, !inspecting, !isStartPage else { return }
        hangs = true
    }

    @objc(_webViewWebProcessDidBecomeResponsive:)
    func pageAnswersAgain(_ webView: WKWebView) { hangs = false }

    /// Ends the page's process, which no longer listens, and opens the page again.
    func reloadHungPage() {
        guard let was = url ?? webView.backForwardList.currentItem?.url else { return }
        hangs = false
        let end = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard webView.responds(to: end) else { webView.reload(); return }
        endingHungPage = true
        webView.perform(end)
        endingHungPage = false
        if webView.backForwardList.currentItem != nil { webView.reload() } else { load(was) }
    }
}

/// Shown over a page that does not answer clicks any more.
struct HungPageBar: View {
    let tab: WebTab
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "hourglass").foregroundStyle(theme.ink2)
            VStack(alignment: .leading, spacing: 1) {
                Text("This page stopped answering").font(theme.font()).foregroundStyle(theme.ink)
                Text("Reloading loses what you typed on it.")
                    .font(theme.font(-2)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Wait") { tab.hangs = false }.buttonStyle(BarButtonStyle())
            Button("Reload") { tab.reloadHungPage() }.buttonStyle(BarButtonStyle(main: true))
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
        .frame(maxWidth: 520)
        .panelSurface(radius: 14)
    }
}
