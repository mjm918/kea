<p align="center">
  <img src="docs/icon.png" width="128" alt="Kea icon">
</p>

<h1 align="center">Kea</h1>

<p align="center">
  <b>A native Mac browser with an AI that works inside the page, and your mail one click away.</b><br>
  Swift and WebKit. No Electron. Ad blocker, password vault, PDF editor and Mail built in.
</p>

<p align="center">
  <a href="https://github.com/mjm918/kea/releases/latest"><img alt="Version" src="https://img.shields.io/github/v/release/mjm918/kea?label=version&color=2f6fed"></a>
  <img alt="macOS 26" src="https://img.shields.io/badge/macOS-26-000000?logo=apple&logoColor=white">
  <img alt="Swift 6.2" src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white">
  <img alt="MCP server" src="https://img.shields.io/badge/MCP-server-5A45FF">
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center">
  <a href="https://github.com/mjm918/kea/releases/latest"><b>Download for Mac</b></a>
  &nbsp;·&nbsp; <a href="#watch-the-tour">Watch the tour</a>
  &nbsp;·&nbsp; <a href="#what-you-get">What you get</a>
  &nbsp;·&nbsp; <a href="#get-started">Build it yourself</a>
</p>

<p align="center">
  <img src="docs/hero.webp" alt="Kea showing a Wikipedia page. The tabs sit in the sidebar, grouped by site." width="900">
</p>

## Why Kea

Most browsers bolt AI on as a side chat. In Kea the Assistant reads the page you are on and can click, type and
scroll in it for you. It stops and asks before anything risky, and you always type your own passwords and card
numbers.

Everything else you would normally hunt for as an extension, or open another app for, is already there, written
natively for the Mac: blocking ads, keeping passwords, downloading big files fast, editing PDFs and reading your
mail. Each one is a plugin you can switch off, and you can write your own.

## Watch the tour

<p align="center">
  <a href="https://youtu.be/kWU0d4Lj6qM"><img src="docs/tour-poster.webp" alt="Play the tour of Kea, 1 minute 20 seconds" width="900"></a>
</p>

Eighty seconds: tabs, the Assistant, Split View, the PDF editor, plugins and Mail. Click the picture to watch it on
YouTube. The file is also here, as [`docs/tour.mp4`](docs/tour.mp4). Every picture and clip on this page was taken in Kea itself. The mail
and the people in them are made up.

## What you get

### An assistant that does the work

<p align="center">
  <img src="docs/assistant.webp" alt="The Assistant sums up a page in three points, answered on the Mac by Apple's model" width="900">
</p>

- **Ask about the page** with Claude (your own API key), or with Apple's on-device model for quick questions,
  free and private.
- **Hand it a task.** It works in the page with real clicks and keys while you watch, and takes no risky step
  without asking.
- **Circle to Ask** (⇧⌘1): draw a loop around any part of a page and ask about just that.
- **Drop files** into the Assistant: pictures, PDFs and text.
- **Routines**: save a task once and run it again in one click, or from Shortcuts with a `kea://` link.

### Your AI, your choice

<p align="center">
  <img src="docs/settings-ai.webp" alt="Settings › AI: the list of providers, and a model for each job" width="900">
</p>

- **Pick your provider** in Settings › AI: Apple's model on your Mac, Claude, OpenAI, Google Gemini, OpenRouter,
  a model that runs on your Mac, or your own server. Kea asks each one which models it has, so the list is
  always the real one.
- **A model for each job**: sorting mail and summaries, Write for Me, Ask your mail, and the Assistant in pages.
  "Automatic" is the suggested pick and keeps mail on your Mac.
- **The Assistant can run on another provider**, with tools and pictures. This part is early: it needs a model
  that can use tools.
- **Keys stay yours.** They go in your Mac's Keychain. A saved key is sent only to the server it was typed for,
  and Kea follows no redirect with a key.

### Mail, built in

The Mail button sits in the top bar. Add Gmail, Outlook, iCloud or any other account, with IMAP, POP or JMAP (your own JMAP server works too, by its web address).

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/mail-inbox.webp" alt="The inbox, starting with a short morning card"><br>
      <b>A short brief each morning.</b> What is new, and who waits for your answer.
    </td>
    <td width="50%" valign="top">
      <img src="docs/mail-ask.webp" alt="A question typed in the search field, answered from the mail"><br>
      <b>Ask your mail.</b> Type a question. Kea answers and lists the mails it used.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/mail-invite.webp" alt="A meeting invite shown as a card with Accept, Maybe and Decline"><br>
      <b>Invites.</b> Accept, Maybe or Decline right in the mail, or add the date to Calendar.
    </td>
    <td width="50%" valign="top">
      <img src="docs/mail-select.webp" alt="Four mails picked at once, with a bar of things to do to all of them"><br>
      <b>Pick many.</b> Mark read, archive, snooze or delete them together. One Undo brings all back.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/mail-follow-ups.webp" alt="The Follow-ups list with Write Again, Change Date and Delete"><br>
      <b>Follow-ups.</b> Pick "Remind Me" when you send. No answer? Kea tells you.
    </td>
    <td width="50%" valign="top">
      <img src="docs/mail-rules.webp" alt="Settings › Mail with rules written in plain words, and saved replies"><br>
      <b>Rules in plain words.</b> Kea shows how it read a rule before you save it.
    </td>
  </tr>
</table>

- **One list for all inboxes.** Every row names its account. Group by day or by account, and point at a row to
  archive, delete, snooze or mark it read.
- **Smart lists**: Needs Reply, Waiting on Others, Snoozed, Send Later, and a screener for new senders.
- **A model reads every mail to sort it.** It says what the mail is, if someone waits for your answer, and why
  in one line you can read. Move a mail by hand and it learns your taste. Sign-in codes are never shown to a model.
- **Groups you make by saying what goes in them**, like "put all the mail from YouTrack in here". A model turns
  your words into the rule, and Kea shows it to you first.
- **Rules in plain words**, like "flag anything from Priya about the contract". A model reads your words once and
  Kea shows what the rule will do before you add it. After that the rule runs on new mail with no model.
- **Ask your mail** a question, in Mail's search field or in the Assistant. The model on your Mac reads who,
  when and what you ask about, Kea finds those mails, and the answer lists the mails it used.
- **Search in plain words**, like "that thing Mira wrote me about the keys". Words are found in any form
  ("payslips" finds "Payslip") the moment you type. Then the model on your Mac reads what you asked for, and adds
  mail that says it another way under **Close in Meaning** ("salary" also finds a payslip). It sees your words
  only, never your mail.
- **Saved replies** for answers you send often, and **Write for Me** in your own voice.
- **Quiet new-mail signs.** A count on the Dock icon and one banner for a burst of mail. You pick the sound, and
  the default is none.
- **Old servers work too**: POP only, or no encryption at all. Kea warns you first and marks that account with
  an open lock.
- **Private by default.** Summaries, sorting and short answers are made on your Mac. A model outside your Mac
  reads mail only for the accounts where you turned that on, and sorts new mail only where you turned that on
  too. Saved mail is locked with a key in your Keychain, and remote pictures and trackers are blocked.

### Tabs that stay tidy

<p align="center">
  <img src="docs/split-view.webp" alt="Two pages side by side in Split View" width="900">
</p>

- **Desks**: each desk has its own tabs and its own logins. Swipe sideways on the sidebar to switch.
  What Kea offers while you type an address comes from the desk you are on, never from another one's logins.
- **Split View**: up to three pages side by side. Drag one tab onto another to pair them.
- **Tabs group by site** on their own. Rename any tab with a double-click.
- **Command bar** (⌘K): go to a site, find a tab, run a command, or ask.
- **Mute a tab**: a speaker shows on any tab that makes sound. Click it, or press **⌃M**, and the tab stays quiet.
- **Cast to your TV**: add a Chromecast or a TV with Google Cast once, in Settings › TVs. After that a TV button
  shows on any tab that plays a video. Click it, or press **⌃⌘T**, and the video plays on the TV, with a small
  remote over the page. It works for videos behind a sign-in too, and for video files on your Mac. On YouTube, Kea
  hands the video to the TV's own YouTube app. Videos locked by their site stay on the Mac. For an Apple TV, use
  File › AirPlay Video.
- **Swipe to go back**: two fingers left or right on a page go back and forward. Each tab remembers the pages
  behind it, even after Kea restarts.
- **Old tabs rest**: a tab you have not looked at for an hour gives its memory back, and opens its page again when
  you click it. Tabs that play, are in a call or hold words you typed stay awake.
- **⌘Z** brings back the tab you just closed (or the whole batch). **⇧Tab** flips between your recent tabs.
- **Right-click a tab** to close the others, or every tab above or below it.
- **Ghost Mode** (⇧⌘N): Kea’s incognito. Browse without keeping history, cookies or logins.

<p align="center">
  <img src="docs/command-bar.webp" alt="The command bar finding a site and an open tab" width="900">
</p>

### The same Kea on every Mac

- **Sync without an account**: press **Turn On Sync** in Settings › Sync on your first Mac, and **Add This Mac** on the
  next. Type the short code it shows, check that both show the same six digits, and it is done. It does not matter
  which Apple Account each Mac uses.
- **What syncs**: desks, pins, bookmarks, boards, settings, looks, plugins and routines. Passwords, mail accounts,
  history and the list of open tabs each have a switch.
- **Locked before it leaves your Mac.** The server keeps sealed records it cannot read. Website sign-ins, Ghost Mode
  and downloads never leave a Mac. Turning sync on, adding or removing a Mac and showing the recovery words ask for
  Touch ID or your Mac's password.
- **A Mac got lost?** Remove it. Kea shows the Macs that stay, and only those get a new key.
- **Nothing goes missing quietly**: changes made on two Macs are put together, an older password is kept in the item's
  history, and Kea asks before it deletes many things everywhere. **Go Back** undoes a join.
- **24 recovery words** bring everything back if you lose every Mac.
- **Your own server, if you like**: it is a small Swift program in [`server/`](server/README.md).

### Built in, no extensions needed

<p align="center">
  <img src="docs/pdf-editor.webp" alt="The PDF editor: a mark and a typed note going onto a page" width="900">
</p>

- **Ad blocker**: EasyList and EasyPrivacy, with a per-site switch in the toolbar. Pop-up ads are stopped by what you
  pressed (a video player, a see-through sheet over the page, a poster), so it works for ad sites no list knows yet.
- **Password vault**: AES-256-GCM, unlocked with your master password or Touch ID. It fills sign-ins, makes strong
  passwords, keeps 2FA codes, cards, addresses and notes, and flags weak or reused passwords. Each desk can keep its
  own cards and addresses.
- **Passkeys**: sites can make passkeys in Kea. They live in the vault, and you sign in with Touch ID. For a passkey
  kept on your phone, Kea shows a QR code: scan it and approve on the phone. The passkey never leaves the phone.
- **Download manager**: fetches each file over up to 16 connections at once, with pause and resume that survive a
  restart. Saves videos and HLS streams from pages, also streams locked with a key the site hands to any player
  (never ones under a rights system such as FairPlay or Widevine).
- **PDF editor**: open a PDF from your Mac (⌘O), or click **Edit PDF** on one in a tab. Highlight, underline, draw,
  type, add notes, shapes and pictures, and sign. Reorder, rotate, add and delete pages, or bring in pages from
  another file. Fill forms, search, print, and save. Export a flattened, a smaller or a password-locked copy.
  Redact removes what is under the mark from the file for good. A signature you choose to keep goes into the vault,
  sealed with your passwords.
- **Nest** (⌥⌘N): write in Markdown, and lay out pictures, tabs, live pages, sheets, drawings and stickers around your
  words. Share it with a link: anyone can look at it in any browser, and people with Kea can edit after you say yes.
- **Boards**: clip text and pictures from pages, add notes, and float any picture above every app. A desk can have
  several boards. They sit in the sidebar as a stack of cards: swipe sideways to go through them. With more than one
  board, Kea asks which one a new clip goes on.
- **Bookmarks**: the bookmark button in the address bar (or ⌘D) keeps the page, in folders, for each desk. They show
  at the bottom of the sidebar; point at one to see the page. Bookmarks you bring in from another browser land here too.
  The button beside it copies the page's address.

<details>
<summary><b>More that is built in</b></summary>

- **Drop any file on Kea**: on the window, the sidebar or the Dock icon. A PDF opens in the editor. Pictures, video,
  text and web pages open as a page. A Word file, a zip or a folder shows with Quick Look, with **Show in Finder** and
  **Open in** its own app beside it. A page with its own upload area still gets the file. Kea shows files, it never runs them.
- **Print and Save as PDF**: ⌘P prints any page. File › Export as PDF saves it.
- **Site permissions**: Kea asks before a site uses the camera, microphone, your location, screen sharing or
  notifications. It can remember the answer for that site, and Settings › Sites lists and changes every answer.
- **Sign-in boxes**: sites that ask for a name and password with the browser's own box get one, with the vault's fill.
- **A page that stops is brought back**: Kea reloads it once, and says so if it keeps stopping. When a page no longer
  answers your clicks, Kea says so and offers Reload.
- **A sidebar that stays still**: Bookmarks, Routines, Local Servers and the Board share one drawer at the bottom of
  the sidebar. Its name is a small menu: pick which one shows, or hide the drawer. One opens at a time, with a smooth
  change, so rows no longer jump around as you open and shut them.
- **Pinned sites wait for you**: a pinned site loads when you click its pin, never on its own. Close the last tab, or
  come to a desk with no tab open, and you get the start page. Right-click a pin and choose **Close Tab** to close its
  page and keep the pin.
- **Watchers**: right-click a price or a status and Kea tells you when it changes.
- **Video Notes**: the transcript beside a video. Click a line to jump there.
- **History you can search** by what the page said, not just its title. It is also in Spotlight.
  Each desk has its own.

</details>

### For people who build things

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/all-sizes.webp" alt="One page shown as a phone, a tablet and a desktop at once"><br>
      <b>All Sizes</b> (⌥⌘R): the page as a phone, a tablet and a desktop at once.
    </td>
    <td width="50%" valign="top">
      <img src="docs/pull-colours.webp" alt="A palette of colours pulled from a page"><br>
      <b>Pull Colours</b>: a palette from any page, exported as CSS, ASE or Procreate swatches.
    </td>
  </tr>
</table>

- **Inspect** (⇧⌘C): sizes, gaps, fonts and colours of anything on a page, and whether a font is free.
- **Dev View** (⌥⌘I): console errors in plain words, network requests, and Copy as cURL.
- **Local Servers**: everything running on this Mac, one click away.

### Make it yours

<p align="center">
  <img src="docs/plugin-board.webp" alt="A board plugin with lists and cards, open in a tab" width="900">
</p>

- **Plugins and Looks** in JavaScript, drawn with native parts. The Assistant can write one for you, like the
  board above. Every new plugin runs on trial first, and you choose **Keep** or **Undo**.
- **A kit for real screens**: lists, forms, and boards with drag and drop. A plugin page opens in a tab, and a
  rail on the right edge shows your plugins.
- **Plugins that do more**: send Mac notifications, run an agent of their own on the model you set in Kea, and
  work with other plugins. You see what a plugin can reach before it goes in.
- **Move in fast**: bring history, bookmarks, passwords and sign-ins over from Chrome, Arc, Dia, Safari, Brave,
  Edge, Vivaldi or Chromium.
- **Post Once**: write one post, shaped for X, Bluesky, Threads, LinkedIn and Mastodon. You press Post.
- **Open as App**: turn any site into its own Mac app with a Dock icon.

### For your agents

Kea works with the agents on your Mac: Claude Code, Claude, Codex, Cursor, VS Code, Gemini CLI, Zed, opencode, Crush,
Kiro, Warp and more. Open **Settings › Agents** and press **Set Up**: Kea finds them, adds itself to the ones you
tick and gives each a short guide on how to use it. They can then open tabs, read pages and click through Kea, in a
desk of their own if you like.

From a terminal: `/Applications/Kea.app/Contents/Helpers/kea connect --all`. Any other agent: add an MCP server that
runs `/Applications/Kea.app/Contents/Helpers/kea mcp`.

Kea asks the first time an agent connects. Choose **Always Allow** and it won't ask again. Risky steps still ask
every time.

## Get started

You need **macOS 26** on a Mac with Apple silicon.

**Install:** download `Kea-<version>.dmg` from [Releases](https://github.com/mjm918/kea/releases/latest), open it,
and drag Kea to Applications. Kea is signed with a Developer ID and checked by Apple, so it opens with no warning.

**Updates:** Kea checks for new versions by itself. With **Install updates by themselves** on (the default), a new
version downloads in the background and goes in place when you quit. **Kea › Check for Updates…** checks now.
Kea only installs an update signed by the same developer, so your Keychain keeps trusting it and never asks again.

**Build it yourself** (needs Xcode 27):

```sh
git clone https://github.com/mjm918/kea.git
cd kea
scripts/build-app.sh release
open build/Kea.app
```

`scripts/run.sh` builds a debug copy and opens it. `swift test` runs the tests. A copy you build updates only when
you build it again. `scripts/make-dmg.sh build/Kea.app Kea.dmg` makes the installer; releases come from
`.github/workflows/release.yml` when a `v1.2.3` tag is pushed.

**Default browser:** Kea asks once you have used it for a day, and stops asking after three times "Not Now". You can
also do it in **Settings › General**.

To use Claude or another provider, add your key in **Settings › AI**. Without a key, Apple's on-device model
answers what it can, right on your Mac.

## Shortcuts worth learning

| Keys | What it does |
| --- | --- |
| ⌘K | Command bar: go to a site, run a command, or ask |
| ⌘J | Show or hide the Assistant |
| ⇧⌘1 | Circle to Ask |
| ⇧⌘2 | Screenshot the page, then mark it up |
| ⌃⌘C / ⌃⌘B | Clip the selection / open the Board |
| ⌃⌘→ / ⌃⌘← | Next board / previous board (← and → while the Board is open) |
| ⌃⇧⌘B | New board |
| ⌘D / ⇧⌘C | Bookmark the page / copy its address |
| ⌥⌘L | Downloads |
| ⌘P | Print the page or the PDF |
| ⌘O / ⇧⌘E | Open a file from your Mac / edit the PDF in this tab |
| ⌥⌘O / ⇧⌘O | Show the open file in Finder / open it in its own app |
| ⌃⌘T | Cast the tab's video to your TV / stop casting |
| ⌘Z or ⇧⌘T | Reopen the last closed tab |
| ⇧Tab | Switch to your last tab (hold Shift to keep going) |
| ⌥⌘← / ⌥⌘→ | Previous or next desk |
| ⇧⌘N | Ghost Mode (incognito) |
| ⌘N / ⌘F in Mail | New message / search or ask your mail |
| ⌘-click, ⇧-click, ⌘A in Mail | Pick one more mail, a run of them, or all |

## Rules Kea keeps

- A plugin runs inside pages only after you say yes. It sees password and card fields only if it asked for that
  and you agreed.
- A plugin can never read passkeys or the Mac's saved passwords, approve a risky step, or give itself more rights.
- Kea does not solve "are you human" checks for anyone. It stops and hands the page to you.
- The MCP server listens on a file only your Mac account can open, never on the network.
- Kea never sends mail to a model outside your Mac by itself. That happens only when you ask, and only for the
  accounts where you allowed it. A model reads a rule's words once, when you add it.
  After that, rules run with no AI model at all, and so does the morning card.
- A saved AI key goes only to the server it was typed for.
- A sign-in code from a mail is filled only on the site the code came from.
- Hold Shift while Kea starts to run it with the built-in plugins only.

## Inside the code

| Folder | What is in it |
| --- | --- |
| `Sources/KeaCore` | Plugins, looks, safety rules, the ad filter converter, MCP server, the Claude client and the other AI providers, mail (IMAP, POP, JMAP, SMTP, sorting, rules), vault crypto, download planning. No UI. |
| `Sources/Kea` | The app: window, tabs, panels, Mail, the PDF editor, settings and every built-in feature. |
| `Sources/kea-cli` | The `kea` command that agents use. |
| `server` | The sync server, a Swift package of its own. |
| `Tests` | `swift test` |

## Status

Kea is young (0.3.0) and Mac only for now. iPad and iPhone come later. Running the Assistant on providers other
than Claude is early. iCloud sync of desks and system passkeys are waiting on a paid Apple developer account. See
[TODO.md](TODO.md) for what is built and what is next, and [Releases](https://github.com/mjm918/kea/releases) for
what changed in each version.

Ideas and bug reports are welcome in [Issues](https://github.com/mjm918/kea/issues).

## License

MIT. See [LICENSE](LICENSE). The built-in copy of the [Public Suffix List](https://publicsuffix.org)
(`Sources/KeaCore/Safety/PublicSuffixData.swift`) is under the Mozilla Public License 2.0.
