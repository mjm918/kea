import Foundation

/// One line from a page's console, or an error the page threw.
public struct DevEntry: Identifiable, Equatable, Sendable {
    public enum Level: String, Sendable { case error, warning, info, log }
    public var id: String
    public var level: Level
    public var message: String
    /// Where it came from: a file and line, when known.
    public var source: String
    public var time: Date
    /// The same message, this many times in a row.
    public var repeats: Int

    public init(id: String, level: Level, message: String, source: String = "", time: Date = Date(), repeats: Int = 1) {
        self.id = id; self.level = level; self.message = message; self.source = source; self.time = time; self.repeats = repeats
    }

    /// What the message means, in plain words, for the errors developers meet most. Nil when unsure.
    public var plainWords: String? { DevExplain.plainWords(message) }
}

/// One request the page made.
public struct NetRequest: Identifiable, Equatable, Sendable {
    public var id: String
    public var method: String
    public var url: String
    /// The reply's status. Nil while waiting or when unknown; 0 when no reply came.
    public var status: Int?
    /// fetch, xhr, script, img, css, …
    public var kind: String
    public var milliseconds: Int?
    public var bytes: Int?
    public var headers: [[String]]
    public var body: String?
    public var error: String?
    public var time: Date

    public init(id: String, method: String = "GET", url: String, status: Int? = nil, kind: String = "", milliseconds: Int? = nil,
                bytes: Int? = nil, headers: [[String]] = [], body: String? = nil, error: String? = nil, time: Date = Date()) {
        self.id = id; self.method = method; self.url = url; self.status = status; self.kind = kind
        self.milliseconds = milliseconds; self.bytes = bytes; self.headers = headers; self.body = body; self.error = error; self.time = time
    }

    public var failed: Bool { status == 0 || (status ?? 0) >= 400 || error != nil }

    /// The address without the site, for lists: "/api/cart?x=1".
    public var path: String {
        guard let parts = URLComponents(string: url) else { return url }
        let query = parts.percentEncodedQuery.map { "?" + $0 } ?? ""
        return (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + query
    }

    public var plainWords: String? { DevExplain.plainWords(status: status, error: error) }

    // MARK: Copy as

    /// The request as a cURL command. Cookies are left out: they are the user's logins.
    public var curl: String {
        var parts = ["curl " + Self.shellQuote(url)]
        let upper = method.uppercased()
        if upper != "GET" && !(upper == "POST" && body != nil) { parts.append("-X " + upper) }
        for header in headers where header.count == 2 && header[0].lowercased() != "cookie" {
            parts.append("-H " + Self.shellQuote("\(header[0]): \(header[1])"))
        }
        if let body, !body.hasPrefix("[") || !body.hasSuffix("]") { parts.append("--data-raw " + Self.shellQuote(body)) }
        return parts.joined(separator: " \\\n  ")
    }

    /// The request as Swift, with URLSession.
    public var swift: String {
        var lines = ["var request = URLRequest(url: URL(string: \(Self.swiftString(url)))!)"]
        if method.uppercased() != "GET" { lines.append("request.httpMethod = \(Self.swiftString(method.uppercased()))") }
        for header in headers where header.count == 2 && header[0].lowercased() != "cookie" {
            lines.append("request.setValue(\(Self.swiftString(header[1])), forHTTPHeaderField: \(Self.swiftString(header[0])))")
        }
        if let body, !body.hasPrefix("[") || !body.hasSuffix("]") { lines.append("request.httpBody = Data(\(Self.swiftString(body)).utf8)") }
        lines.append("let (data, response) = try await URLSession.shared.data(for: request)")
        return lines.joined(separator: "\n")
    }

    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func swiftString(_ text: String) -> String {
        var out = "\""
        for ch in text.unicodeScalars {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }
}

/// What a page's console and requests looked like at one moment.
public struct DevSnapshot: Equatable, Sendable {
    public var url: String
    public var entries: [DevEntry]
    public var requests: [NetRequest]
    /// Console messages and request details are being kept (always on local sites). Errors always are.
    public var recording: Bool

    public init(url: String = "", entries: [DevEntry] = [], requests: [NetRequest] = [], recording: Bool = false) {
        self.url = url; self.entries = entries; self.requests = requests; self.recording = recording
    }

    public var errors: [DevEntry] { entries.filter { $0.level == .error } }
    public var failedRequests: [NetRequest] { requests.filter(\.failed) }

    /// A short report to paste into a coding agent: the errors and failed requests, explained.
    public func report(limit: Int = 20) -> String {
        var lines = ["Errors on \(url) (from Kea's Dev View):"]
        let errors = self.errors.suffix(limit)
        if errors.isEmpty { lines.append("No errors.") }
        for entry in errors {
            var line = "- \(entry.message)"
            if !entry.source.isEmpty { line += " (\(entry.source))" }
            if let plain = entry.plainWords { line += "\n  In plain words: \(plain)" }
            lines.append(line)
        }
        let failed = failedRequests.suffix(limit)
        if !failed.isEmpty {
            lines.append("")
            lines.append("Failed requests:")
            for request in failed {
                var line = "- \(request.method) \(request.url) → \(request.status.map { $0 == 0 ? "no reply" : String($0) } ?? "?")"
                if let ms = request.milliseconds { line += " (\(ms) ms)" }
                if let error = request.error { line += ": \(error)" }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Common errors in plain words. Rules, not a model: they run on this Mac, at once, for free.
public enum DevExplain {
    public static func plainWords(_ raw: String) -> String? {
        let message = raw.replacingOccurrences(of: "Unhandled promise: ", with: "")
        let lower = message.lowercased()
        let unhandled = raw.hasPrefix("Unhandled promise: ") ? " Nothing caught this error." : ""
        func name(after marker: String, in text: String) -> String? {
            guard let range = text.range(of: marker) else { return nil }
            let rest = text[range.upperBound...]
            let word = rest.prefix { !"'\"‘’) ".contains($0) }
            return word.isEmpty ? nil : String(word)
        }

        if lower.contains("cors") || lower.contains("access-control-allow-origin") || lower.contains("due to access control checks") {
            return "The server did not let this site read its reply (CORS). The server must send an Access-Control-Allow-Origin header for this site." + unhandled
        }
        if lower.contains("content security policy") || lower.hasPrefix("refused to") {
            return "The site's own security rules (Content-Security-Policy) blocked this. Add the source to the policy, or load it from a place the policy allows." + unhandled
        }
        if lower.contains("mixed content") || lower.contains("requested an insecure") {
            return "A secure (https) page asked for something over plain http, so it was blocked. Load it over https." + unhandled
        }
        if lower.contains("chunkloaderror") || lower.contains("loading chunk") || lower.contains("dynamically imported module") || lower.contains("importing a module script failed") {
            return "A piece of the app's code could not be loaded. This often happens after a new deploy while the page is open: reload the page." + unhandled
        }
        if lower.contains("hydration") || (lower.contains("did not match") && lower.contains("server")) {
            return "The page the server sent and the page the browser drew are different, so React redrew it. Look for values that differ between server and browser, like dates or random numbers." + unhandled
        }
        if lower.contains("json") && (lower.contains("unexpected") || lower.contains("parse error") || lower.contains("not valid")) {
            return "The code expected JSON but got something else, often an HTML error page. Check what the server really sent." + unhandled
        }
        if lower.contains("maximum call stack") {
            return "A function keeps calling itself and never stops." + unhandled
        }
        if lower.contains("quotaexceeded") || lower.contains("exceeded the quota") {
            return "The site's storage on this Mac is full. Clear some of what it keeps." + unhandled
        }
        if lower.contains("failed to fetch") || lower == "load failed" || lower.contains("typeerror: load failed") || lower.contains("networkerror")
            || lower.contains("could not connect to the server") || lower.contains("hostname could not be found") || lower.contains("network connection was lost") {
            return "The request never got a reply. The server may be down, the address wrong, or the request blocked." + unhandled
        }
        if let status = Int(message.components(separatedBy: "status of ").dropFirst().first?.prefix(3) ?? ""),
           let plain = plainWords(status: status, error: nil) {
            return plain + unhandled
        }
        if lower.contains("is not a function") {
            let thing = message.components(separatedBy: " is not a function").first?.components(separatedBy: CharacterSet(charactersIn: " :'\"(")).last ?? ""
            return "The code calls \(thing.isEmpty ? "something" : "“\(thing)”") as a function, but it is not one. The name may be wrong, or the library that has it did not load." + unhandled
        }
        if lower.contains("is not defined") || lower.contains("can't find variable") {
            let thing = name(after: "Can't find variable: ", in: message)
                ?? message.components(separatedBy: " is not defined").first?.components(separatedBy: " ").last
            return "The code uses \(thing.map { "“\($0)”" } ?? "a name") but nothing by that name exists here. A script may not have loaded, or the name is misspelled." + unhandled
        }
        if lower.contains("undefined is not an object") || lower.contains("null is not an object") || lower.contains("cannot read properties of")
            || lower.contains("cannot read property") || lower.contains("cannot set properties of") || lower.hasSuffix(" is undefined") || lower.hasSuffix(" is null") {
            let empty = lower.contains("null") ? "null" : "undefined"
            let later = " Often the data has not loaded yet: wait for it, or check it is there first."
            // Safari names the whole path ("cart.items.map"): all but the last part is what was empty.
            if let path = name(after: "evaluating '", in: message), let dot = path.lastIndex(of: ".") {
                return "“\(path[..<dot])” is empty (\(empty)), so the code can't read “\(path[path.index(after: dot)...])” from it." + later + unhandled
            }
            if let path = message.components(separatedBy: " is \(empty)").first?.components(separatedBy: " ").last, path.contains("."), lower.hasSuffix(" is \(empty)") {
                return "“\(path)” is empty (\(empty)), so the code can't use it." + later + unhandled
            }
            let thing = name(after: "(reading '", in: message) ?? name(after: "evaluating '", in: message)
            return "The code reads \(thing.map { "“\($0)”" } ?? "a value") from something that is empty (\(empty))." + later + unhandled
        }
        if lower.contains("syntaxerror") || lower.contains("unexpected token") || lower.contains("unexpected identifier") {
            return "The browser could not read a piece of code: there is a typo, or a file is not the kind of file the page expected." + unhandled
        }
        if lower.contains("notallowederror") || lower.contains("not allowed by the user agent") {
            return "The browser blocked this until the person does something, like a click, or they said no to a permission." + unhandled
        }
        if lower.contains("aborterror") || lower.contains("the operation was aborted") {
            return "The request was cancelled before it finished. That is often on purpose, like leaving a page." + unhandled
        }
        return unhandled.isEmpty ? nil : "A promise failed and nothing caught it. Add a catch, or await it inside a try."
    }

    public static func plainWords(status: Int?, error: String?) -> String? {
        if let error, !error.isEmpty, status == nil || status == 0 { return plainWords(error) ?? "The request never got a reply." }
        switch status ?? -1 {
        case 0: return "The request never got a reply. The server may be down, the address wrong, or the request blocked."
        case 400: return "The server said the request was wrong (400). Check what was sent."
        case 401: return "Not signed in (401). The request needs a login or a token."
        case 403: return "Not allowed (403). The login or token has no right to this."
        case 404: return "Not found (404). Check the address or path."
        case 405: return "The server does not take this method here (405), like a POST where it wants a GET."
        case 408: return "The server waited too long for the request (408)."
        case 409: return "The change clashes with what the server already has (409)."
        case 413: return "What was sent is too big for the server (413)."
        case 415: return "The server does not take this kind of data (415). Check the Content-Type."
        case 422: return "The server understood the request but did not accept the data (422)."
        case 429: return "Too many requests (429). Slow down and try again later."
        case 500: return "The server hit an error (500). Look in the server's own log."
        case 501: return "The server cannot do this yet (501)."
        case 502: return "A server in front got a bad reply from the one behind it (502). The one behind may be down."
        case 503: return "The server is down or too busy (503)."
        case 504: return "A server in front waited too long for the one behind it (504)."
        case 400..<500: return "The server did not accept the request (\(status!))."
        case 500..<600: return "The server failed (\(status!)). Look in the server's own log."
        default: return nil
        }
    }
}
