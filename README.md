<p align="center">
  <img src="docs/icon.png" width="128" alt="Kea icon">
</p>

<h1 align="center">Kea</h1>

<p align="center">
  <b>A native Mac browser with an AI that works inside the page, not in a chat box beside it.</b><br>
  Swift and WebKit. No Electron. Ad blocker, password vault and a fast download manager built in.
</p>

<p align="center">
  <img alt="macOS 26" src="https://img.shields.io/badge/macOS-26-000000?logo=apple&logoColor=white">
  <img alt="Swift 6.2" src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white">
  <img alt="MCP server" src="https://img.shields.io/badge/MCP-server-5A45FF">
  <img alt="Version" src="https://img.shields.io/badge/version-0.1.0-blue">
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center">
  <img src="docs/screenshot.png" alt="Kea showing a Wikipedia page with the desk sidebar" width="900">
</p>

## Why Kea

Most browsers bolt AI on as a side chat. In Kea the Assistant reads the page you are on and can click, type and
scroll in it for you. It stops and asks before anything risky, and you always type your own passwords and card
numbers.

Everything else you would normally hunt for as an extension is already there, written natively for the Mac:
blocking ads, keeping passwords, downloading big files fast and saving videos. Each one is a plugin you can switch
off, and you can write your own.

## What you get

### An assistant that does the work
- **Ask about the page** with Claude (your own API key), or with Apple's on-device model for quick questions,
  free and private.
- **Hand it a task.** It works in the page with real clicks and keys while you watch, and takes no risky step
  without asking.
- **Circle to Ask** (⇧⌘1): draw a loop around any part of a page and ask about just that.
- **Drop files** into the Assistant: pictures, PDFs and text.
- **Routines**: save a task once and run it again in one click, or from Shortcuts with a `kea://` link.

### Tabs that stay tidy
- **Desks**: each desk has its own tabs and its own logins. Swipe sideways on the sidebar to switch.
- **Split View**: up to three pages side by side. Drag one tab onto another to pair them.
- **Tabs group by site** on their own. Rename any tab with a double-click.
- **⌘Z** brings back the tab you just closed (or the whole batch). **⇧Tab** flips between your recent tabs.
- **Right-click a tab** to close the others, or every tab above or below it.
- **Ghost Mode** (⇧⌘N): browse without keeping anything.

### Built in, no extensions needed
- **Ad blocker**: EasyList and EasyPrivacy, with a per-site switch in the toolbar.
- **Password vault**: AES-256-GCM, unlocked with your master password or Touch ID. It fills sign-ins, makes strong
  passwords, keeps 2FA codes, cards and notes, and flags weak or reused passwords.
- **Download manager**: fetches each file over up to 16 connections at once, with pause and resume that survive a
  restart. Saves videos and HLS streams from pages (never DRM-protected ones).
- **Board**: clip text and pictures from pages, add notes, and float any picture above every app.
- **Watchers**: right-click a price or a status and Kea tells you when it changes.
- **Video Notes**: the transcript beside a video. Click a line to jump there.
- **History you can search** by what the page said, not just its title. It is also in Spotlight.

### For people who build things
- **Inspect** (⇧⌘C): sizes, gaps, fonts and colours of anything on a page, and whether a font is free.
- **All Sizes** (⌥⌘R): the page as a phone, a tablet and a desktop at once.
- **Pull Colours**: a palette from any page, exported as CSS, ASE or Procreate swatches.
- **Dev View** (⌥⌘I): console errors in plain words, network requests, and Copy as cURL.
- **Local Servers**: everything running on this Mac, one click away.

### For your agents
Kea is an **MCP server**. Claude Code and other agents on your Mac can open tabs, read pages and click through
Kea, in a desk of their own if you like. Connect Claude Code in one line:

```sh
build/Kea.app/Contents/Helpers/kea connect claude-code
```

Kea asks the first time an agent connects. Choose **Always Allow** and it won't ask again. Risky steps still ask
every time.

### Make it yours
- **Plugins and Looks** in JavaScript, drawn with native parts. The Assistant can write one for you.
  Every new plugin runs on trial first, and you choose **Keep** or **Undo**.
- **Move in fast**: bring history, bookmarks, passwords and sign-ins over from Chrome, Arc, Dia, Safari, Brave,
  Edge, Vivaldi or Chromium.
- **Post Once**: write one post, shaped for X, Bluesky, Threads, LinkedIn and Mastodon. You press Post.
- **Open as App**: turn any site into its own Mac app with a Dock icon.

<p align="center">
  <img src="docs/assistant.png" alt="The Assistant answering a question about the page with Apple's on-device model" width="900">
</p>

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

To use Claude, add your API key in **Settings › Assistant**. Without a key, Apple's on-device model answers what it
can, right on your Mac.

## Shortcuts worth learning

| Keys | What it does |
| --- | --- |
| ⌘K | Command bar: go to a site, run a command, or ask |
| ⌘J | Show or hide the Assistant |
| ⇧⌘1 | Circle to Ask |
| ⇧⌘2 | Screenshot the page, then mark it up |
| ⌃⌘C / ⌃⌘B | Clip the selection / open the Board |
| ⌥⌘L | Downloads |
| ⌘Z or ⇧⌘T | Reopen the last closed tab |
| ⇧Tab | Switch to your last tab (hold Shift to keep going) |
| ⌥⌘← / ⌥⌘→ | Previous or next desk |
| ⇧⌘N | Ghost Mode |

## Rules Kea keeps

- A plugin runs inside pages only after you say yes. It sees password and card fields only if it asked for that
  and you agreed.
- A plugin can never read passkeys or the Mac's saved passwords, approve a risky step, or give itself more rights.
- Kea does not solve "are you human" checks for anyone. It stops and hands the page to you.
- The MCP server listens on a file only your Mac account can open, never on the network.
- Hold Shift while Kea starts to run it with the built-in plugins only.

## Inside the code

| Folder | What is in it |
| --- | --- |
| `Sources/KeaCore` | Plugins, looks, safety rules, the ad filter converter, MCP server, Claude client, vault crypto, download planning. No UI. |
| `Sources/Kea` | The app: window, tabs, panels, settings and every built-in feature. |
| `Sources/kea-cli` | The `kea` command that agents use. |
| `Tests` | `swift test` |

## Status

Kea is young (0.1.0) and Mac only for now. iPad and iPhone come later. iCloud sync of desks and system passkeys
are waiting on a paid Apple developer account. See [TODO.md](TODO.md) for what is built and what is next.

Ideas and bug reports are welcome in [Issues](https://github.com/mjm918/kea/issues).

## License

MIT. See [LICENSE](LICENSE). The built-in copy of the [Public Suffix List](https://publicsuffix.org)
(`Sources/KeaCore/Safety/PublicSuffixData.swift`) is under the Mozilla Public License 2.0.
