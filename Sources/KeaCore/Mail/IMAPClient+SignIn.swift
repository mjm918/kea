import Foundation

extension IMAPClient {
    /// Signs in with a name and a password (LOGIN). Refuses when the server has turned that off.
    public func login(user: String, password: String) async throws {
        try await serial {
            guard !has("LOGINDISABLED") else {
                throw IMAPError(.notOffered, "This mail server does not take a password on this line (LOGINDISABLED).")
            }
            let stamp = capabilityStamp
            _ = try await run([.raw("LOGIN"), .string(user), .string(password)],
                              refusedKind: .signIn, refusedLead: "The mail server refused the sign-in")
            if capabilityStamp == stamp { try await askCapabilities() }
        }
    }

    /// Signs in the SASL way: with a password (PLAIN) or an OAuth token (XOAUTH2, OAUTHBEARER).
    /// When the server refuses a token, the reason it gave is in the error's `detail`.
    public func authenticate(_ how: IMAPAuth) async throws {
        try await serial {
            if let broken { throw broken }
            let mechanism = how.mechanism
            guard capabilities.isEmpty || has("AUTH=\(mechanism)") else {
                throw IMAPError(.notOffered, "This mail server does not offer the \(mechanism) sign-in.")
            }
            let first: String
            // What to answer when the server sends a second question: for the OAuth ways that question is
            // the reason for a refusal, and the answer below lets the server finish with its NO.
            let secondAnswer: String
            switch how {
            case .plain(let user, let password):
                first = MailSASL.plain(user: user, password: password)
                secondAnswer = "*"
            case .xoauth2(let user, let token):
                first = MailSASL.xoauth2(user: user, token: token)
                secondAnswer = ""
            case .oauthBearer(let user, let host, let port, let token):
                first = MailSASL.oauthBearer(user: user, host: host, port: port, token: token)
                secondAnswer = "AQ=="
            }

            let stamp = capabilityStamp
            let tag = nextTag()
            // With SASL-IR the secret rides on the command line and saves one round.
            var sent = has("SASL-IR")
            try await write(line: sent ? "\(tag) AUTHENTICATE \(mechanism) \(first)" : "\(tag) AUTHENTICATE \(mechanism)")

            var outcome = IMAPOutcome()
            var serverSaid: String?
            var questions = 0
            var done: IMAPStatusLine?
            while done == nil {
                let response = try await next()
                if case .goAhead(let text) = response {
                    questions += 1
                    guard questions <= 4 else {
                        throw lost(IMAPError(.unreadable, "The mail server kept asking during the sign-in."))
                    }
                    if !sent {
                        sent = true
                        try await write(line: first)
                    } else {
                        let trimmed = text.trimmingCharacters(in: .whitespaces)
                        if let data = Data(base64Encoded: trimmed), !data.isEmpty {
                            serverSaid = IMAPText.short(data, limit: 600)
                        } else if !trimmed.isEmpty {
                            serverSaid = trimmed
                        }
                        try await write(line: secondAnswer)
                    }
                    continue
                }
                if case .status(let line) = response, line.tag == tag {
                    done = line
                    break
                }
                try take(response, wants: [], into: &outcome)
            }
            guard let done else { throw lost(IMAPError(.unreadable, "The mail server never ended the sign-in.")) }
            _ = try finish(done, outcome: outcome, refusedKind: .signIn,
                           refusedLead: "The mail server refused the sign-in", detail: serverSaid)
            if capabilityStamp == stamp { try await askCapabilities() }
        }
    }

    /// Tells the server who this client is, and gets back who the server is. Some providers want this
    /// before anything else works. Gives back nothing, and sends nothing, when the server has no ID.
    @discardableResult
    public func id(_ fields: [String: String]) async throws -> [String: String] {
        try await serial {
            guard has("ID") else { return [:] }
            let pairs = fields.keys.sorted().compactMap { key -> String? in
                guard let value = fields[key], !key.isEmpty,
                      let quotedKey = IMAPText.quoted(String(key.prefix(30))),
                      let quotedValue = IMAPText.quoted(String(value.prefix(1024))) else { return nil }
                return quotedKey + " " + quotedValue
            }
            let list = pairs.isEmpty ? "NIL" : "(" + pairs.joined(separator: " ") + ")"
            let outcome = try await run([.raw("ID"), .raw(list)], wants: ["ID"])
            var out: [String: String] = [:]
            for data in outcome.data {
                guard let items = (try? data.values())?.first?.items else { continue }
                var index = 0
                while index + 1 < items.count {
                    if let key = items[index].text, let value = items[index + 1].text { out[key.lowercased()] = value }
                    index += 2
                }
            }
            return out
        }
    }
}
