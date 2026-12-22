import Foundation
import FoundationModels
import KeaCore
import Observation

/// Apple's language model, on this Mac: free, private and offline. It answers questions about the
/// open page; jobs that need steps on pages go to Claude.
@MainActor @Observable final class OnDeviceModel {
    enum Status: Equatable {
        case ready
        case off(String)
    }

    private(set) var status: Status = .off("")
    var ready: Bool { status == .ready }

    @ObservationIgnored private var session: LanguageModelSession?
    @ObservationIgnored private var sessionPage: String?

    init() { refresh() }

    func refresh() {
        switch SystemLanguageModel.default.availability {
        case .available:
            status = .ready
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: status = .off("This Mac can't run Apple's model.")
            case .appleIntelligenceNotEnabled: status = .off("Turn on Apple Intelligence in System Settings to use it.")
            case .modelNotReady: status = .off("Apple's model is still getting ready. Try again soon.")
            @unknown default: status = .off("Apple's model is not available on this Mac.")
            }
        }
    }

    /// The setting, the key and the kind of message decide who answers. In Automatic, a question
    /// about the page stays on this Mac; a job to do on pages, or a picture, goes to Claude.
    func shouldAnswer(_ text: String, images: Bool, hasKey: Bool) -> Bool {
        guard ready else { return false }
        switch AppModel.shared.settings.answerWith {
        case "mac": return true
        case "claude": return !hasKey
        default: return !hasKey || (!images && Self.isQuestion(text))
        }
    }

    static func isQuestion(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count < 240 else { return false }
        let jobs = ["open ", "go to", "click", "fill", "book ", "buy ", "order ", "sign ", "log in", "search for", "find me", "add ", "send ",
                    "post ", "reply", "download", "compare", "check out", "subscribe", "apply"]
        if jobs.contains(where: { t.hasPrefix($0) || t.contains(" and " + $0) }) { return false }
        let asks = ["what", "who", "when", "where", "why", "how", "is ", "are ", "does ", "do ", "can ", "which", "sum up", "summarize",
                    "summarise", "explain", "translate", "tl;dr", "tldr", "define", "meaning"]
        return t.hasSuffix("?") || asks.contains { t.hasPrefix($0) }
    }

    func forget() {
        session = nil
        sessionPage = nil
    }

    /// Answers about the open page, calling `update` with the reply so far.
    func answer(_ question: String, hidden: String?, tab: WebTab?, update: @escaping @MainActor (String) -> Void) async throws {
        let page = tab?.url?.absoluteString ?? ""
        if session == nil || sessionPage != page {
            session = LanguageModelSession(instructions: await instructions(for: tab))
            sessionPage = page
        }
        var prompt = question
        if let hidden { prompt += "\n\n" + String(hidden.prefix(4000)) }
        do {
            try await stream(prompt, update: update)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            // Too long a talk for the small model: start again with just the page.
            session = LanguageModelSession(instructions: await instructions(for: tab))
            try await stream(prompt, update: update)
        }
    }

    /// One answer from a fresh talk, for small jobs such as reshaping a post.
    func rewrite(_ prompt: String, instructions: String) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        return PostOnce.cleaned(try await session.respond(to: prompt).content)
    }

    /// Like `rewrite`, but shows the answer while it grows.
    func write(_ prompt: String, instructions: String, update: @escaping @MainActor (String) -> Void) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        var last = ""
        for try await snapshot in session.streamResponse(to: prompt) {
            last = snapshot.content
            update(last)
        }
        return PostOnce.cleaned(last)
    }

    /// One answer from a fresh talk, as the model wrote it. For plugins that ask the model themselves.
    func reply(_ prompt: String, instructions: String, update: @escaping @MainActor (String) -> Void) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        var last = ""
        for try await snapshot in session.streamResponse(to: prompt) {
            last = snapshot.content
            update(last)
        }
        return last
    }

    private func stream(_ prompt: String, update: @escaping @MainActor (String) -> Void) async throws {
        guard let session else { return }
        for try await snapshot in session.streamResponse(to: prompt) {
            update(snapshot.content)
        }
    }

    private func instructions(for tab: WebTab?) async -> String {
        var text = """
        You are Kea's helper, running on the user's Mac. Answer questions about the web page below.
        Use plain, simple English. Keep answers short: a few sentences or a short list.
        If the page does not say, say so. You cannot click, type or open pages.
        """
        guard let tab, let url = tab.url, !tab.isStartPage else { return text + "\nNo page is open." }
        let words = await tab.webView.run("return (document.body && document.body.innerText || '').replace(/\\n{3,}/g, '\\n\\n').slice(0, 7000)").stringValue ?? ""
        text += "\n\nThe page: \(tab.title)\nAddress: \(url.absoluteString)\n\nWhat the page says:\n\(words)"
        return text
    }
}
