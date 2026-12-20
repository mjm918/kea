import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    // A copy made by Open as App runs as that one site's app.
    if WebAppInfo.isWebApp {
        let delegate = WebAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    } else {
        let delegate = AppDelegate()
        app.delegate = delegate
        // The delegate must outlive this block: the app only keeps a weak hold on it.
        withExtendedLifetime(delegate) { app.run() }
    }
}
