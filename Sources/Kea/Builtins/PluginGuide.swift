/// What an agent needs to know to write a plugin or a look. Returned by the `kea_plugin_guide` tool
/// and added to the Assistant's know-how.
enum PluginGuide {
    static let text = #"""
    # Kea plugins

    Everything in Kea is a plugin. A plugin adds things to named places in the app. When it is switched off,
    all of it goes away again. There are two kinds: "feature" (a script) and "look" (data only).

    ## Feature plugin

    Files: a manifest and a main script. Other .js, .json, .css, .md and .txt files are allowed (12 files, 300 KB each).

    Manifest:
    {
      "id": "maker.plugin-name",          // small letters, numbers, dots, dashes. Not starting with "kea."
      "name": "Word Count",               // at most 40 letters
      "summary": "Counts the words on the page.",
      "kind": "feature",
      "main": "main.js",
      "permissions": ["page.text"],       // only what the script needs
      "hosts": []                         // sites the script may send to; needs the "network" permission
    }

    Permissions (ask for the fewest that work; the user sees them in plain words):
    - "page.info"   read the address and title of the open page, and get page and tab events
    - "page.text"   read the visible text of the open page (never password or card fields)
    - "page.script" run its own script or style inside pages. The user is asked before it runs, and can say no.
                    Password and card fields read as empty to it.
    - "page.secrets" with page.script: also see password and card fields. Ask for it only when the plugin cannot
                    work without it (a password helper, say). The user is told in plain words.
    - "tabs"        list tabs and open new ones
    - "network"     https requests to the sites in "hosts" only, without cookies
    - "storage"     keep small notes (1 MB)
    - "agent.tool"  offer a tool to the Assistant and to outside agents
    A plugin can never run inside pages without the user's yes, read passkeys or the Mac's saved passwords,
    approve risky steps, or give itself more rights.

    The script runs in its own JavaScript sandbox. It has no DOM, no window, no fetch and no require.
    It has `kea`, `console.log`, `setTimeout`, `setInterval`, and normal JavaScript (Promise, JSON, Intl, …).
    It draws nothing itself: it describes native parts and the app draws them.

    kea.toolbar.add({ title, symbol, help, placement: "leading"|"center"|"trailing", onClick }) → { set(patch), remove() }
    kea.commands.add({ title, subtitle, symbol, shortcut: "cmd+shift+y", run })      // shows in ⌘K
    kea.menu.add({ title, run })                                                     // right-click menu of pages
    kea.sidebar.addSection({ title, view })                                          // a section in the Desk sidebar
    kea.panels.add({ title, symbol, edge: "leading"|"trailing", size, view })        // a side panel, opened from ⌘K
    kea.layers.add({ title, view })                                                  // a small card over the page
    kea.bars.add({ title, view })                                                    // a strip under the toolbar
    kea.startPage.set({ title, view })                                               // what a new tab shows
      each returns { set(newView), remove() }
    kea.page.info() → { url, title, host, tab } or null
    kea.page.text() → Promise of the page's visible text
    kea.page.addScript({ sites: ["example.com"], js, css })      // runs in pages, apart from the page's own scripts
    kea.tabs.list() / kea.tabs.open(url)
    kea.storage.get(key) / kea.storage.set(key, value)
    kea.net.fetch(url, { method, headers, body }) → Promise of { status, text }
    kea.assistant.addSkill({ name, prompt })                      // extra know-how for the Assistant
    kea.agents.addTool({ name: "small_letters", description, schema, run(input) })   // run may return a Promise
    kea.on(name, fn)   // "page.loaded" and "tab.changed" give { tab, url, title }; "look.changed" gives { id }
    kea.ui.toast(text)

    Views are made of these parts only. `symbol` values are SF Symbols names.
    kea.ui.vstack(props, children), kea.ui.hstack(props, children), kea.ui.section({ title }, children),
    kea.ui.list(props, children), kea.ui.row({ title, subtitle, symbol, onTap }),
    kea.ui.text(text, { style: "title"|"body"|"caption"|"mono", color: "secondary"|"accent" }),
    kea.ui.label(text, symbol), kea.ui.button(title, onTap, { symbol, style: "plain"|"main" }),
    kea.ui.field({ placeholder, value, onSubmit }), kea.ui.toggle({ title, value, onChange }),
    kea.ui.symbol(name), kea.ui.progress(0…1), kea.ui.divider(), kea.ui.spacer()
    To change what a view shows, call set(newView) on what add returned.

    Example main.js:
      const item = kea.toolbar.add({ title: "0 words", symbol: "textformat.123", help: "Words on this page" });
      async function count() {
        const text = await kea.page.text();
        item.set({ title: (text.match(/\S+/g) || []).length + " words" });
      }
      kea.on("page.loaded", count);
      kea.on("tab.changed", count);
      kea.commands.add({ title: "Count Words on This Page", symbol: "textformat.123", run: count });

    ## Look

    A look is plain data. Every part is optional; what is left out stays as in the Apple look.
    {
      "id": "maker.look-name", "name": "Paper",
      "scheme": "auto" | "light" | "dark",
      "colors": { "ground": "#EFE8DA", "panel": "#F7F2E7", "raised": "#FFFDF8", "ink": "#2A2622", "ink2": "#6B6257",
                  "accent": "#2B4C7E", "line": "#D9CFBC", "toolbar": "site" },   // toolbar: "site" follows the open site, or a hex colour
      "type": { "body": "system" | "serif" | "mono" | "rounded" | "<font name>", "title": "…", "size": 13 },   // size 11…17
      "corners": { "panel": 16, "control": 8 },
      "glass": { "enabled": true },        // an empty "panel" colour with glass on gives system glass
      "motion": { "response": 0.36, "damping": 0.86 },
      "layout": { "tabs": "sidebar" | "top", "sidebar": "left" | "right", "assistant": "left" | "right" }
    }
    Kea checks contrast before a look is shown: body text needs 4.5 to 1 on its ground, small text and the accent 3 to 1.
    If a look is refused, read the reasons, fix the colours and send it again.
    """#
}
