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
      "symbol": "textformat.123",         // an SF Symbols name: the plugin's icon on the rail at the right edge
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
    - "notifications" show notifications on the Mac (kea.notify)
    - "ai"          ask the model the Assistant uses, with the provider, model and key set in Kea (kea.ai). The
                    script never sees the key. Use this whenever a plugin needs an agent, a summary or any answer
                    from a model. NEVER ask the user for an API key and never call a model's site with kea.net.
    - "plugins"     see the other plugins the user added, read and change what they keep, run their commands and tools
    A plugin can never run inside pages without the user's yes, read passkeys or the Mac's saved passwords,
    approve risky steps, or give itself more rights.

    The script runs in its own JavaScript sandbox. It has no DOM, no window, no fetch and no require.
    It has `kea`, `console.log`, `setTimeout`, `setInterval`, and normal JavaScript (Promise, JSON, Intl, …).
    It draws nothing itself: it describes native parts and the app draws them.

    ## Where a plugin shows up

    Pick the place by how much room the thing needs:
    - A tool with real content (a board, a tracker, a table, a dashboard, notes): a PAGE. It opens in a tab and has
      the whole window. This is the right place for anything like Trello, a to-do app or a CRM.
    - Something to keep an eye on while browsing (a short list, a timer): a side panel.
    - One number or one button: a toolbar item. One action: a command.
    Every plugin the user added gets an icon on the rail at the right edge of the window. A click opens its page
    (or its side panel, or its commands). So always give the manifest a "symbol". Kea also adds "Open <page title>"
    to ⌘K by itself: never add a command only to open a page or a panel.

    kea.pages.add({ id, title, symbol, view })                                       // a page of its own, in a tab → also has open()
    kea.panels.add({ title, symbol, edge: "leading"|"trailing", size, view })        // a side panel
    kea.sheets.open({ title, symbol, size, view, onClose }) → { set, refresh, close } // a sheet over the window: a form, details
    kea.ui.confirm({ title, message, confirm, cancel, destructive }) → Promise<bool> // ask before deleting
    kea.toolbar.add({ title, symbol, help, placement: "leading"|"center"|"trailing", onClick }) → { set(patch), remove() }
    kea.commands.add({ title, subtitle, symbol, shortcut: "cmd+shift+y", run })      // shows in ⌘K
    kea.menu.add({ title, run })                                                     // right-click menu of pages
    kea.sidebar.addSection({ title, view })                                          // a section in the Desk sidebar
    kea.layers.add({ title, view })                                                  // a small card over the page
    kea.bars.add({ title, view })                                                    // a strip under the toolbar
    kea.startPage.set({ title, view })                                               // what a new tab shows
      pages, panels, sheets, sections, layers and bars return { set(newView), refresh(), remove() }

    ## State: what the plugin keeps

    const state = kea.state(initialValue, { save: true })      // save needs the "storage" permission
      state.get()                    the value (plain JSON)
      state.update(draft => { … })   change a copy; every view redraws once
      state.set(newValue)
    Give `view` as a FUNCTION that reads the state: view: () => kea.ui.vstack(…state.get()…). Kea calls it again
    after every change, so you never call set() by hand. Keep ALL of what the screen shows in the state.
    The Assistant and outside agents can read the state (plugin_state_get) and change it with a JSON Patch
    (plugin_state_patch), and the screen follows. So shape it plainly: { columns: [{ id, title, cards: [...] }] }.
    Pass { shared: false } for a state agents must not see. A second state needs { name: "other" }.

    ## Other things a script can do

    kea.page.info() → { url, title, host, tab } or null
    kea.page.text() → Promise of the page's visible text
    kea.page.addScript({ sites: ["example.com"], js, css })      // runs in pages, apart from the page's own scripts
    kea.tabs.list() / kea.tabs.open(url)
    kea.storage.get(key) / kea.storage.set(key, value)
    kea.net.fetch(url, { method, headers, body }) → Promise of { status, text }
    kea.assistant.addSkill({ name, prompt })                      // extra know-how for the Assistant
    kea.agents.addTool({ name: "small_letters", description, schema, run(input) })   // run may return a Promise
    kea.on(name, fn)   // "page.loaded" and "tab.changed" give { tab, url, title }; "look.changed" gives { id }
    kea.ui.toast(text)                                            // a short line inside Kea
    kea.notify("words")  or  kea.notify({ title, body, tag, onClick })   // a Mac notification, shown under the plugin's
      name, also when Kea is behind other apps. A new one with the same tag replaces the old one. A click brings
      Kea forward on the plugin's page, or calls onClick. 5 a minute at most. Use it for things that happen
      later (a timer ran out, a watched thing changed), not as an answer to a click.

    ## The model: an agent inside the plugin (needs "ai")

    kea.ai.info() → { provider: "claude" | "mac" | "none", model, tools: true | false, why }
    kea.ai.ask("question")  or  kea.ai.ask({ system, prompt, maxTokens, effort: "low"|"medium"|"high", onText })
      → Promise of the answer text. One question, no memory.
    const agent = kea.ai.agent({ system, tools, plugins, onText, onTool, maxSteps, maxTokens })
      tools: [{ name: "small_letters", description, input: <JSON schema>, run(input) }]   run may return a Promise; throw to report a problem
      plugins: true   also gives the agent every tool of the other plugins the user added (needs "plugins" too)
      agent.send(text) → Promise of the answer. The agent keeps the talk, calls its tools as often as it needs, then answers.
      agent.busy     true while it answers (views redraw when it changes)        agent.reset()   forget the talk
      onText(textSoFar) runs while the answer grows; onTool({ name, input }) runs when it uses a tool.
    The answers come from what the user set in Settings › Assistant: Claude with their key, or Apple's model on the
    Mac. With Apple's model (provider "mac") the agent only talks: it has no tools. With "none", send fails with
    words to show the user. Draw the talk with the chat part:
      kea.ui.chat({ messages: [{ role: "user"|"assistant"|"note"|"error", text }], typing, busy, placeholder, starters: ["…"], emptyTitle, onSend(text) })
        `typing` is the answer so far (from onText), `busy` shows that one is coming, a "note" is a small line for
        what the agent did and an "error" one for what went wrong. It fills the room it gets: put it last in a
        page's or panel's vstack.

    ## Other plugins (needs "plugins")

    kea.plugins.list() → [{ id, name, summary, on, pages, states, commands, tools: [{ name, description, input }] }]
    kea.plugins.get(id, stateName) → Promise of what it keeps        kea.plugins.set(id, value, stateName)
    kea.plugins.patch(id, [{ op: "add", path: "/items/-", value }], stateName) → Promise of the new value   // JSON Patch
    kea.plugins.run(id, "Command Title")                              kea.plugins.open(id)   // opens its page
    kea.plugins.call(id, "tool_name", input) → Promise of the tool's answer (text)
    kea.plugins.tools() → every tool the other plugins offer, each with a run(input). For an agent, write
      kea.ai.agent({ plugins: true }) instead: that reads them again at every send. Plugins start one after another,
      so never read other plugins once at the top of the script: read them when they are needed.
    stateName is "state" when left out. Only plugins the user added can be reached, never Kea's own parts
    (pages, tabs, mail, passwords): for those a plugin asks for its own permissions.

    ## Parts

    Views are made of these parts only. Kea draws them as native Mac controls in the user's look: do not try to
    style them. `symbol` values are SF Symbols names. Colours are names: "secondary", "accent", "red", "orange",
    "yellow", "green", "mint", "teal", "blue", "indigo", "purple", "pink", "brown", "gray".
    Children are a list; null and false are skipped, so `cond && part` works. A plain string is a text part.
    Give parts in a list that changes an `id`, so they animate to their new place.
    Every part also takes: width, height, minWidth, maxWidth, grow (fill the width), padding, opacity, help (hint on
    hover), contextMenu ([{ title, symbol, onTap, destructive }, { divider: true }]), drag (any JSON) and onDrop(data).

    Layout
      kea.ui.vstack({ spacing, align: "leading"|"center"|"trailing" }, children)
      kea.ui.hstack({ spacing, align: "top"|"center"|"bottom" }, children)      kea.ui.spacer()   kea.ui.divider()
      kea.ui.scroll({ axis: "vertical"|"horizontal" }, children)                // a page that is taller than the window
      kea.ui.grid({ columns: 3 } or { minWidth: 180 }, children)                // tiles
      kea.ui.card({ title, subtitle, symbol, onTap }, children)                 // a soft raised box
      kea.ui.section({ title }, children)      kea.ui.list({}, rows)
      kea.ui.header({ title, subtitle, symbol }, buttonsAtTheRight)             // the top of a page
      kea.ui.disclosure({ title, startOpen }, children)                         // folds
    Showing
      kea.ui.text(text, { style: "large"|"title"|"headline"|"body"|"caption"|"mono", color, weight, lines, markdown: true, strike })
      kea.ui.label(text, symbol)   kea.ui.symbol(name, { size, color })   kea.ui.tag(text, { color })
      kea.ui.stat({ title, value, caption, symbol })                            // one number that matters
      kea.ui.progress(0…1, { title })
      kea.ui.empty({ symbol, title, subtitle, action, onTap })                  // nothing here yet
      kea.ui.image({ src, width, height, radius, fit: "cover"|"contain" })      // data: address, or https on a site in "hosts"
      kea.ui.chart({ kind: "bar"|"line"|"area"|"pie", title, data: [{ label, value, series }], chartHeight })
      kea.ui.table({ columns: [{ id, title, width, align }], rows: [{ id, <column id>: value }], selected, onRowTap(id), height })
    Pressing and changing (each onChange gets the new value; put it in the state)
      kea.ui.button(title, onTap, { symbol, style: "plain"|"main"|"destructive", disabled })   // "" title + symbol = icon button
      kea.ui.row({ title, subtitle, symbol, trailing, selected, onTap })
      kea.ui.menu({ title, symbol, items: [{ title, symbol, onTap, destructive, ticked, items }] })
      kea.ui.field({ title, placeholder, value, symbol, onSubmit, onChange, clearOnSubmit, focus })
      kea.ui.textarea({ title, placeholder, value, onChange, minHeight })
      kea.ui.toggle({ title, value, onChange })      kea.ui.checkbox({ title, value, onChange, strike, color })
      kea.ui.picker({ title, value, options: ["A", "B"] or [{ id, title, symbol }], onChange })
      kea.ui.segmented({ title, value, options, onChange })
      kea.ui.slider({ title, value, min, max, step, onChange })     kea.ui.stepper({ title, value, min, max, step, onChange })
      kea.ui.date({ title, value: "2026-12-24", time: false, onChange })
    Drag and drop
      kea.ui.board({ columns, onMove, onCardTap, onAdd, onColumnMove, onAddColumn, columnWidth })
        A Trello-style board. Cards are dragged within and between columns and the others make room; columns are
        dragged by their title when onColumnMove is given. It fills the room it gets: put it last in a page's vstack.
        columns: [{ id, title, symbol, limit, menu, cards: [{ id, title, text, labels: ["red", "blue"], tags: ["bug"],
                    due: "2026-12-24", progress: 0…1, symbol, menu: [{ title, onTap }] }] }]
        onMove({ card, from, to, index })   the card now sits at `index` in column `to` (counted without the card)
        onCardTap(cardId, columnId)   onAdd(columnId, title)   onColumnMove(columnId, index)   onAddColumn()
        Without onMove nothing can be dragged. A card may have `view: <part>` to draw its own face.
      kea.ui.sortable({ onMove(id, index) }, rows)       // any rows, each with an `id`, dragged into a new order
    Talking
      kea.ui.chat({ messages, typing, busy, placeholder, starters, emptyTitle, onSend })   // see "The model" above

    ## Example: a board on its own page (main.js). Permissions: ["storage", "agent.tool"]

      const board = kea.state({ columns: [
        { id: "todo", title: "To Do", cards: [] }, { id: "doing", title: "Doing", cards: [] }, { id: "done", title: "Done", cards: [] }
      ] }, { save: true });
      const find = (s, id) => { for (const col of s.columns) { const i = col.cards.findIndex(c => c.id === id); if (i >= 0) return { col, i }; } };
      const newId = () => "c" + Date.now().toString(36) + Math.floor(Math.random() * 1e4);

      function edit(cardId) {
        const at = find(board.get(), cardId); if (!at) return;
        const draft = Object.assign({}, at.col.cards[at.i]);
        const sheet = kea.sheets.open({ title: "Card", view: () => kea.ui.vstack({ spacing: 12 }, [
          kea.ui.field({ title: "Title", value: draft.title, onChange: v => { draft.title = v; } }),
          kea.ui.textarea({ title: "Notes", value: draft.text || "", onChange: v => { draft.text = v; } }),
          kea.ui.hstack({}, [
            kea.ui.button("Delete", () => { board.update(s => { const a = find(s, cardId); a.col.cards.splice(a.i, 1); }); sheet.close(); }, { style: "destructive" }),
            kea.ui.spacer(),
            kea.ui.button("Cancel", () => sheet.close()),
            kea.ui.button("Save", () => { board.update(s => { const a = find(s, cardId); a.col.cards[a.i] = draft; }); sheet.close(); }, { style: "main" })
          ])
        ]) });
      }

      kea.pages.add({ id: "board", title: "Board", symbol: "rectangle.split.3x1", view: () => kea.ui.vstack({ spacing: 14 }, [
        kea.ui.header({ title: "Board", subtitle: board.get().columns.reduce((n, c) => n + c.cards.length, 0) + " cards" }),
        kea.ui.board({
          columns: board.get().columns,
          onMove: m => board.update(s => {
            const a = find(s, m.card); const [card] = a.col.cards.splice(a.i, 1);
            s.columns.find(c => c.id === m.to).cards.splice(m.index, 0, card);
          }),
          onAdd: (col, title) => board.update(s => { s.columns.find(c => c.id === col).cards.push({ id: newId(), title }); }),
          onCardTap: edit
        })
      ]) });
      kea.agents.addTool({ name: "board_add_card", description: "Add a card to the board.",
        schema: { type: "object", properties: { title: { type: "string" }, column: { type: "string" } }, required: ["title"] },
        run: i => { board.update(s => { (s.columns.find(c => c.id === i.column) || s.columns[0]).cards.push({ id: newId(), title: i.title }); }); return "Added."; } });

    ## Example: an agent of its own, with tools and a reminder. Permissions: ["ai", "storage", "notifications"]

      const notes = kea.state({ items: [] }, { name: "notes", save: true });
      const chat = kea.state({ messages: [], typing: "" });
      const agent = kea.ai.agent({
        system: "You keep the user's notes. Use the tools. Answer in one or two short sentences.",
        tools: [
          { name: "add_note", description: "Save a note.",
            input: { type: "object", properties: { text: { type: "string" } }, required: ["text"] },
            run: i => { notes.update(s => { s.items.push(i.text); }); return "Saved."; } },
          { name: "list_notes", description: "All saved notes.", run: () => notes.get().items },
          { name: "remind", description: "Remind the user after some minutes.",
            input: { type: "object", properties: { text: { type: "string" }, minutes: { type: "number" } }, required: ["text", "minutes"] },
            run: i => { setTimeout(() => kea.notify({ title: "Reminder", body: i.text }), i.minutes * 60000); return "Set."; } }
        ],
        onText: t => chat.update(s => { s.typing = t; }),
        onTool: t => chat.update(s => { s.typing = ""; s.messages.push({ role: "note", text: "Used " + t.name }); })
      });
      function send(text) {
        chat.update(s => { s.messages.push({ role: "user", text }); });
        agent.send(text).then(
          answer => chat.update(s => { s.typing = ""; s.messages.push({ role: "assistant", text: answer }); }),
          e => chat.update(s => { s.typing = ""; s.messages.push({ role: "error", text: e.message }); }));
      }
      kea.pages.add({ id: "main", title: "Notes Agent", symbol: "sparkles", view: () => kea.ui.vstack({ spacing: 12 }, [
        kea.ui.header({ title: "Notes Agent", subtitle: notes.get().items.length + " notes" }),
        kea.ui.chat({ messages: chat.get().messages, typing: chat.get().typing, busy: agent.busy,
                      placeholder: "Tell me a note, or ask", starters: ["What did I note?", "Remind me in 10 minutes to stretch"], onSend: send })
      ]) });

    Rules of thumb: one page per plugin; a header, then the content; forms and details in a sheet; ask with
    kea.ui.confirm before deleting; show kea.ui.empty when there is nothing yet; never build a board out of
    lists and arrow buttons, use kea.ui.board.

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
