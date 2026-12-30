import WebKit

// Closing a tab ends its page there and then, and its sound with it.

extension WebTab {
    /// How long a page that plays has to answer before it counts as too busy to be told anything.
    private static let patience = Duration.milliseconds(400)

    /// The tab is closed: its page stops playing and ends.
    ///
    /// Left alone, WebKit ends a page when nothing holds its view any more, and a closed tab can be held for a while:
    /// by the card beside its row, by a row that fades out, by work that waits for the page. Its video could be heard
    /// all that time. A page in the middle of long work does not hear that it is closed until the work is done.
    func endPage() {
        webView.stopLoading()
        host.removeFromSuperview()
        guard !TestOff.has("page-end") else { return }
        let view = webView
        // A page on its way in or out of full screen has a window of its own that WebKit still works with: it is
        // only silenced here, and ends as before.
        let ends = view.fullscreenState == .notInFullscreen
        guard playingSound || view.cameraCaptureState != .none || view.microphoneCaptureState != .none else {
            if ends { Self.end(view) }
            return
        }
        var answered = false
        view.setAllMediaPlaybackSuspended(true) {
            guard !answered else { return }
            answered = true
            if ends { Self.end(view) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: Self.patience)
            guard !answered else { return }
            answered = true
            // Another tab can live in the same process (a window this page opened): that one is not taken down with it.
            if !Self.sharesProcess(view) { self.stopProcess() }
            if ends { Self.end(view) }
        }
    }

    /// WebKit has no public way to end a page, so its own call is checked before use.
    private static func end(_ view: WKWebView) {
        let call = NSSelectorFromString("_close")
        if view.responds(to: call) { view.perform(call) }
    }

    private func stopProcess() {
        let call = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard webView.responds(to: call) else { return }
        // Not a crash: nothing is to be said or loaded again.
        endingHungPage = true
        webView.perform(call)
    }

    /// Also true when WebKit does not tell.
    private static func sharesProcess(_ view: WKWebView) -> Bool {
        func process(_ view: WKWebView) -> Int? {
            view.responds(to: NSSelectorFromString("_webProcessIdentifier")) ? view.value(forKey: "_webProcessIdentifier") as? Int : nil
        }
        guard let own = process(view), own > 0 else { return true }
        let app = AppModel.shared
        return (app.desks + [app.ghostDesk].compactMap { $0 }).contains { $0.tabs.contains { $0.webView !== view && process($0.webView) == own } }
    }
}
