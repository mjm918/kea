import Foundation

/// Turns open block lists (the Adblock Plus text format that EasyList uses) into the
/// JSON rules WebKit's own content blocker understands. Blocking then happens inside
/// WebKit, so Kea never sees the pages you load.
public enum FilterConverter {
    /// Rules that go to WebKit together with the exceptions that lift them. WebKit weighs each compiled list on
    /// its own: an exception in one list does nothing to a rule in another. So rules may be split over lists, but
    /// the exceptions must come along, last, in every one.
    public struct Group: Sendable {
        public var rules: [JSONValue]
        public var exceptions: [JSONValue]
    }

    public struct Result: Sendable {
        /// What to block, what to hide on every site, and what to hide on named sites.
        public var groups: [Group]
        public var rules: [JSONValue] { groups.flatMap { $0.rules + $0.exceptions } }
        /// Site names that at least one block rule names. Used to count what was blocked.
        public var blockedHosts: Set<String>
        /// Sites the list says to stop as a whole when a page opens them in a new window: `||site^$popup`
        /// and `||site^$document`. Far fewer than `blockedHosts`, and safe to stop a window on.
        public var popupHosts: Set<String> = []
        public var skipped: Int

        /// The groups cut into lists of at most `size` rules, each with all the exceptions of its group.
        public func parts(of size: Int) -> [Group] {
            groups.flatMap { group in
                stride(from: 0, to: group.rules.count, by: size).map {
                    Group(rules: Array(group.rules[$0..<min($0 + size, group.rules.count)]), exceptions: group.exceptions)
                }
            }
        }
    }

    /// The site a rule stops as a pop-up, or nil. Only a rule for the whole site counts, on every site:
    /// `||site^$popup`, `||site^$popup,third-party`, `||site^$document`, `||site^$all`.
    static func popupHost(_ line: String) -> String? {
        guard line.hasPrefix("||"), let dollar = line.lastIndex(of: "$") else { return nil }
        let name = line[line.index(line.startIndex, offsetBy: 2)..<dollar]
        guard name.hasSuffix("^") else { return nil }
        let host = name.dropLast().lowercased()
        guard host.contains("."), isPlainHost(host) else { return nil }
        let options = line[line.index(after: dollar)...].split(separator: ",").map(String.init)
        let stops: Set<String> = ["popup", "document", "doc", "all"]
        let fine: Set<String> = ["third-party", "3p"]
        guard options.contains(where: stops.contains), options.allSatisfy({ stops.contains($0) || fine.contains($0) }) else { return nil }
        return host
    }

    public static func convert(_ text: String) -> Result {
        var blocks: [JSONValue] = [], exceptions: [JSONValue] = []
        var hides: [(domains: String, selector: String)] = []
        // Where a hiding rule must leave the page alone: `site#@#selector`, and pages with `$generichide` or `$elemhide`.
        var keeps: [String: [String]] = [:]
        var noGeneric: [JSONValue] = [], noHiding: [JSONValue] = []
        var hosts = Set<String>()
        var popups = Set<String>()
        var skipped = 0
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { continue }
            guard line.unicodeScalars.allSatisfy(\.isASCII) else { skipped += 1; continue }
            let hide = line.range(of: "##")
            // Looked for first: `site#@##ad` holds "##" too.
            if let keep = line.range(of: "#@#"), hide.map({ keep.lowerBound < $0.lowerBound }) ?? true {
                let sites = line[..<keep.lowerBound].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                let selector = line[keep.upperBound...].trimmingCharacters(in: .whitespaces)
                if !selector.isEmpty, sites.allSatisfy(isPlainHost) {
                    // No site named: the selector is hidden nowhere.
                    keeps[selector, default: []] += sites.isEmpty ? [everywhere] : sites
                } else { skipped += 1 }
                continue
            }
            if let hide {
                hides.append((String(line[..<hide.lowerBound]), String(line[hide.upperBound...])))
                continue
            }
            if line.contains("#?#") || line.contains("#$#") || line.contains("#%#") { skipped += 1; continue }
            if let page = pageException(line) {
                if page.genericOnly { noGeneric += page.rules } else { noHiding += page.rules }
                continue
            }
            if let host = popupHost(line) { popups.insert(host) }
            if let (rule, isException, host) = networkRule(line) {
                if isException {
                    exceptions.append(rule)
                    if line.hasSuffix("$document") || line.contains("$document,") || line.contains(",document") { noHiding.append(rule) }
                } else { blocks.append(rule); if let host { hosts.insert(host) } }
            } else { skipped += 1 }
        }
        var generic: [JSONValue] = [], named: [JSONValue] = []
        for (domains, selector) in hides {
            guard let rule = hideRule(domains: domains, selector: selector,
                                      keep: keeps[selector.trimmingCharacters(in: .whitespaces)] ?? []) else { skipped += 1; continue }
            if rule["trigger"]?["if-domain"] == nil { generic.append(rule) } else { named.append(rule) }
        }
        return Result(groups: [Group(rules: blocks, exceptions: exceptions),
                               Group(rules: generic, exceptions: noGeneric + noHiding),
                               Group(rules: named, exceptions: noHiding)],
                      blockedHosts: hosts, popupHosts: popups, skipped: skipped)
    }

    // MARK: Hiding rules

    /// Stands for "on every site" where a selector is to be left alone.
    private static let everywhere = "*"

    /// Pages where the list says to hide nothing (`@@page$elemhide`), or nothing that is meant for every site
    /// (`@@page$generichide`). Nil when the line is something else.
    static func pageException(_ line: String) -> (rules: [JSONValue], genericOnly: Bool)? {
        guard line.hasPrefix("@@"), let dollar = line.lastIndex(of: "$") else { return nil }
        var kinds = Set<String>(), sites: [String] = []
        for option in line[line.index(after: dollar)...].split(separator: ",") {
            if option.hasPrefix("domain=") {
                sites = option.dropFirst("domain=".count).split(separator: "|").map { $0.lowercased() }
            } else { kinds.insert(String(option)) }
        }
        let all = !kinds.isDisjoint(with: ["elemhide", "ehide"])
        guard all || !kinds.isDisjoint(with: ["generichide", "ghide"]) else { return nil }
        guard kinds.isSubset(of: ["elemhide", "ehide", "generichide", "ghide"]) else { return nil }
        let pattern = String(line[line.index(line.startIndex, offsetBy: 2)..<dollar])
        // Either a page address or a list of sites. Both together cannot be said in one WebKit rule.
        let pages = pattern.isEmpty ? sites.filter(isPlainHost).map { "||" + $0 + "^" } : sites.isEmpty ? [pattern] : []
        let action: JSONValue = ["type": "ignore-previous-rules"]
        let rules = pages.compactMap { urlFilter($0)?.0 }.flatMap { page -> [JSONValue] in
            // WebKit puts a list's hiding style on a page when it loads, and again with each thing the page loads. The first
            // rule covers both for a page in a tab. In a frame of another site, like a player put in a blog, they are two.
            [["trigger": ["url-filter": ".*", "if-top-url": [.string(page)]], "action": action],
             ["trigger": ["url-filter": .string(page), "resource-type": ["document"]], "action": action],
             ["trigger": ["url-filter": ".*", "if-frame-url": [.string(page)]], "action": action]]
        }
        return (rules, !all)
    }

    /// `keep` names the sites where the list says to leave this selector alone.
    static func hideRule(domains: String, selector: String, keep: [String] = []) -> JSONValue? {
        let sel = selector.trimmingCharacters(in: .whitespaces)
        // Extended selectors are not CSS. WebKit would refuse the rule.
        for bad in [":-abp-", ":contains(", ":has-text(", ":matches-css", ":xpath(", ":upward(", ":remove(", ":style(", "{", "+js("] where sel.contains(bad) {
            return nil
        }
        if sel.isEmpty || keep.contains(everywhere) { return nil }
        var trigger: [String: JSONValue] = ["url-filter": ".*"]
        let parts = domains.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        var only = parts.filter { !$0.hasPrefix("~") }
        var except = parts.filter { $0.hasPrefix("~") }.map { String($0.dropFirst()) }
        // WebKit takes "only on" or "not on", never both.
        if !only.isEmpty && !except.isEmpty { return nil }
        guard (only + except).allSatisfy(isPlainHost) else { return nil }
        if only.isEmpty {
            except += keep.filter { !except.contains($0) }
        } else {
            only.removeAll { site in keep.contains { site == $0 || site.hasSuffix("." + $0) } }
            if only.isEmpty { return nil }
        }
        if !only.isEmpty { trigger["if-domain"] = .array(only.map { .string("*" + $0) }) }
        if !except.isEmpty { trigger["unless-domain"] = .array(except.map { .string("*" + $0) }) }
        return ["trigger": .object(trigger), "action": ["type": "css-display-none", "selector": .string(sel)]]
    }

    // MARK: Network rules

    static let resourceTypes: [String: String] = [
        "script": "script", "image": "image", "stylesheet": "style-sheet", "font": "font", "media": "media",
        "xmlhttprequest": "fetch", "websocket": "websocket", "ping": "ping", "popup": "popup", "other": "other",
    ]

    static func networkRule(_ line: String) -> (JSONValue, Bool, String?)? {
        var text = line
        let isException = text.hasPrefix("@@")
        if isException { text.removeFirst(2) }

        var options: [String] = []
        if let dollar = text.lastIndex(of: "$"), text[text.index(after: dollar)...].range(of: #"^[a-zA-Z~_=|.,\-0-9]+$"#, options: .regularExpression) != nil {
            options = text[text.index(after: dollar)...].split(separator: ",").map(String.init)
            text = String(text[..<dollar])
        }
        if text.isEmpty || (text.hasPrefix("/") && text.hasSuffix("/") && text.count > 1) { return nil }  // raw regex rules
        if text.count < 4 && !text.hasPrefix("||") { return nil }  // too short to be safe

        var trigger: [String: JSONValue] = [:]
        var types: [String] = [], thirdParty: Bool?
        var ifDomains: [String] = [], unlessDomains: [String] = []
        var childFrameOnly = false
        var caseSensitive = false
        var wholeDocumentException = false
        for option in options {
            let negated = option.hasPrefix("~")
            let name = negated ? String(option.dropFirst()) : option
            if name == "third-party" || name == "3p" { thirdParty = !negated; continue }
            if name == "first-party" || name == "1p" { thirdParty = negated; continue }
            if name == "match-case" { caseSensitive = true; continue }
            if name.hasPrefix("domain=") {
                for d in name.dropFirst("domain=".count).split(separator: "|") {
                    let host = d.hasPrefix("~") ? String(d.dropFirst()) : String(d)
                    guard isPlainHost(host.lowercased()) else { return nil }
                    if d.hasPrefix("~") { unlessDomains.append(host.lowercased()) } else { ifDomains.append(host.lowercased()) }
                }
                continue
            }
            if name == "subdocument", !negated { types.append("document"); childFrameOnly = true; continue }
            if name == "document", isException, !negated { wholeDocumentException = true; continue }
            if let mapped = resourceTypes[name], !negated { types.append(mapped); continue }
            // Anything else (csp, redirect, removeparam, negated types, …) cannot be said in WebKit rules.
            return nil
        }
        if !ifDomains.isEmpty && !unlessDomains.isEmpty { return nil }

        guard let (filter, host) = urlFilter(text) else { return nil }
        trigger["url-filter"] = .string(filter)
        if caseSensitive { trigger["url-filter-is-case-sensitive"] = true }
        if !types.isEmpty { trigger["resource-type"] = .array(Array(Set(types)).sorted().map { .string($0) }) }
        if childFrameOnly { trigger["load-context"] = ["child-frame"] }
        if let thirdParty { trigger["load-type"] = [.string(thirdParty ? "third-party" : "first-party")] }
        if !ifDomains.isEmpty { trigger["if-domain"] = .array(ifDomains.map { .string("*" + $0) }) }
        if !unlessDomains.isEmpty { trigger["unless-domain"] = .array(unlessDomains.map { .string("*" + $0) }) }

        // A block rule with no type must never hit the page itself, only what the page loads.
        if !isException && types.isEmpty {
            trigger["resource-type"] = ["image", "style-sheet", "script", "font", "media", "fetch", "websocket", "ping", "other", "popup", "raw", "svg-document"]
        }
        _ = wholeDocumentException
        let action: JSONValue = ["type": .string(isException ? "ignore-previous-rules" : "block")]
        return (["trigger": .object(trigger), "action": action], isException, isException ? nil : host)
    }

    /// Builds the small regular-expression form WebKit accepts. Returns the host too when the rule names one.
    static func urlFilter(_ pattern: String) -> (String, String?)? {
        var text = pattern
        var prefix = ""
        var host: String?
        if text.hasPrefix("||") {
            text.removeFirst(2)
            prefix = #"^[^:]+:(//)?([^/]+\.)?"#
            let name = text.prefix { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
            if name.contains("."), isPlainHost(name.lowercased()) { host = name.lowercased() }
        } else if text.hasPrefix("|") {
            text.removeFirst()
            prefix = "^"
        }
        var suffix = ""
        if text.hasSuffix("|") { text.removeLast(); suffix = "$" }
        if text.isEmpty { return nil }

        var out = ""
        for ch in text {
            switch ch {
            case "*": out += ".*"
            case "^": out += "[^a-zA-Z0-9_.%-]"
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|": out += "\\" + String(ch)
            default: out.append(ch)
            }
        }
        // WebKit always writes a host with something after it ("https://a.com/"), so a separator
        // right after a host name never needs to match the end of the address.
        while out.hasPrefix(".*") { out.removeFirst(2) }
        while out.hasSuffix(".*") && suffix.isEmpty { out.removeLast(2) }
        if out.isEmpty { return nil }
        return (prefix + out + suffix, host)
    }

    static func isPlainHost(_ host: String) -> Bool {
        !host.isEmpty && host.range(of: #"^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$"#, options: .regularExpression) != nil
    }

    /// A small list that ships with the app, so blocking works before the first list download.
    public static let starterList = """
    ! Kea starter list. Well-known ad and tracking hosts.
    ||doubleclick.net^
    ||googlesyndication.com^
    ||googleadservices.com^
    ||google-analytics.com^
    ||googletagmanager.com^
    ||googletagservices.com^
    ||adservice.google.com^
    ||amazon-adsystem.com^
    ||adnxs.com^
    ||adsrvr.org^
    ||criteo.com^
    ||criteo.net^
    ||taboola.com^
    ||outbrain.com^
    ||scorecardresearch.com^
    ||quantserve.com^
    ||rubiconproject.com^
    ||pubmatic.com^
    ||openx.net^
    ||moatads.com^
    ||adform.net^
    ||casalemedia.com^
    ||smartadserver.com^
    ||zedo.com^
    ||advertising.com^
    ||media.net^
    ||hotjar.com^
    ||mixpanel.com^
    ||segment.io^
    ||facebook.net^$third-party
    ||connect.facebook.net^$third-party
    ||ads-twitter.com^
    ||analytics.twitter.com^
    ||bat.bing.com^
    ||clarity.ms^
    ||ads.linkedin.com^
    ||px.ads.linkedin.com^
    ||analytics.tiktok.com^
    ||ads.yahoo.com^
    ##.adsbygoogle
    ##ins.adsbygoogle
    ##[id^="google_ads_iframe"]
    ##[id^="div-gpt-ad"]
    """
}
