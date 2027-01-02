import AppKit
import KeaCore
import WebKit

// A tab nobody looked at for an hour rests: its page ends and gives its memory back. The tab stays where it is, with
// its name, its icon and its way back, and the page opens again when you come back to it.

@MainActor
enum TabRest {
    static let after = Duration.seconds(3600)
    private static var timer: Timer?
    private static var looking = false

    static func start() {
        guard timer == nil else { return }
        timer = .scheduledTimer(withTimeInterval: 300, repeats: true) { _ in Task { @MainActor in await look() } }
        timer?.tolerance = 60
    }

    /// Lets every tab rest that has been quiet for long enough and has nothing to lose.
    static func look() async {
        let app = AppModel.shared
        guard app.settings.restTabs, !looking else { return }
        looking = true
        defer { looking = false }
        for desk in app.desks + [app.ghostDesk].compactMap({ $0 }) {
            for tab in desk.tabs where tab.isQuiet && tab.awakeFor == nil {
                // The page has something to lose. It is asked again after another quiet hour.
                guard await tab.agreesToRest() else { tab.quietSince = .now; continue }
                // You may have come back to it, or closed it, meanwhile.
                guard tab.isQuiet, tab.awakeFor == nil, desk.tabs.contains(where: { $0 === tab }) else { continue }
                tab.rest()
            }
        }
    }
}

extension WebTab {
    var isQuiet: Bool { quietSince.duration(to: .now) >= TabRest.after }

    /// Why this tab stays awake, as far as Kea can tell without asking its page. Nil: it may rest.
    var awakeFor: String? {
        if resting || pendingURL != nil || reloadWhenShown { return "not loaded" }
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), !isStartPage, nest == nil, pluginPage == nil, fileShown == nil,
              loadError == nil, !stopped else { return "no web page" }
        if shownBy != nil || webView.fullscreenState != .notInFullscreen { return "on screen" }
        if isLoading { return "loading" }
        if playingSound || flag("_isPictureInPictureActive") { return "playing" }
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none || flag("_displayCaptureState") { return "in a call" }
        if Casting.shared.session?.tab === self || Casting.shared.waitingTab === self { return "on a TV" }
        let agents = AppModel.shared.agents
        if agents.session != nil, agents.workingTabID == id { return "an agent works in it" }
        // A chat or a calendar can only tell you something while its page runs.
        if SitePermissions.saved(.notifications, site: SiteOrigin.key(url)) == true { return "sends notifications" }
        if inspecting || devRecording { return "being inspected" }
        if pdf != nil || pdfOpening { return "a PDF is being edited" }
        if waitingAppLink != nil { return "has a question" }
        // It can only be shown again by sending its form again.
        if postedURLs.contains(url) { return "the answer to a form" }
        // Another page would end with it.
        if Self.sharesProcess(webView) { return "shares its process" }
        return nil
    }

    private func flag(_ name: String) -> Bool {
        webView.responds(to: NSSelectorFromString(name)) && (webView.value(forKey: name) as? Int ?? 0) != 0
    }

    // MARK: Asking the page

    private enum Said { case yes, no, gone }

    /// The page and every frame in it: nothing you typed is in there, and none of them asks you to stay.
    func agreesToRest() async -> Bool {
        askedToRest = true
        defer { askedToRest = false }
        // The page first: one that hangs does not answer, and is not asked for its frames.
        guard await ask("return !globalThis.__keaTyped?.()") == .yes else { return false }
        let frames = await PageFind.frames(of: webView)
        for frame in frames.dropFirst() where await ask("return !globalThis.__keaTyped?.()", in: frame) == .no { return false }
        for frame in frames where await ask(Self.leaving, in: frame) == .no { return false }
        return true
    }

    /// What a page is asked before you leave it: editors with unsaved work say no here.
    private static let leaving = """
        const e = document.createEvent('BeforeUnloadEvent');
        e.initEvent('beforeunload', false, true);
        return window.dispatchEvent(e) && !e.returnValue;
        """

    private func ask(_ body: String, in frame: WKFrameInfo? = nil) async -> Said {
        let view = webView
        return await withCheckedContinuation { continuation in
            var answered = false
            func answer(_ said: Said) {
                guard !answered else { return }
                answered = true
                continuation.resume(returning: said)
            }
            view.callAsyncJavaScript(body, arguments: [:], in: frame, in: PageWorld.kea) { result in
                switch result {
                case .success(let value): answer(value as? Bool == true ? .yes : .no)
                // A frame can go while it is asked.
                case .failure: answer(.gone)
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                answer(.no)
            }
        }
    }

    // MARK: Resting

    /// Ends the page's process, and with it what it holds in memory.
    func rest() {
        let end = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard !resting, webView.responds(to: end) else { return }
        if !desk.isGhost, let trail = trail() {
            AppModel.shared.trails.write(trailKey, trail)
            trailChanged = false
        }
        resting = true
        // Not a crash: nothing is to be said or loaded again.
        endingHungPage = true
        webView.perform(end)
        hasVideo = false
        castable = false
        pageFocused = false
        pageTyping = false
        browser?.tabChanged(self)
    }
}

extension PageScripts {
    /// Remembers where you typed, so a page with your words in it is not put to rest. What was typed is not kept.
    static let typedWatch = #"""
    (() => {
      let boxes = [];
      addEventListener('input', e => {
        const el = e.composedPath()[0];
        if (!e.isTrusted || !(el instanceof Element) || boxes.some(box => box.deref() === el)) return;
        boxes = [...boxes.filter(box => box.deref()?.isConnected), new WeakRef(el)];
      }, {capture: true, passive: true});
      // What you looked for is no work of yours to lose.
      const search = el => el.type === 'search' || /search|query|^q$/i.test((el.name || '') + ' ' + (el.id || '')) || el.getAttribute('role') === 'searchbox' || !!el.closest('search, [role=search]');
      const changed = el => {
        if (el instanceof HTMLSelectElement) return !!el.form && [...el.options].some(o => o.selected !== o.defaultSelected);
        if (el instanceof HTMLInputElement) {
          if (el.type === 'file') return el.files.length > 0;
          if (el.type === 'checkbox' || el.type === 'radio') return !!el.form && el.checked !== el.defaultChecked;
        }
        if (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) return el.value.trim() !== '';
        // A box a page made itself, or one it hides from everybody: better safe.
        return !el.isContentEditable || el.innerText.trim() !== '';
      };
      globalThis.__keaTyped = () => boxes.some(box => { const el = box.deref(); return !!el && el.isConnected && !search(el) && changed(el); });
    })();
    """#
}
