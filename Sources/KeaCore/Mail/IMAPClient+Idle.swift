import Foundation

/// One call of `idle`, so a stop meant for it reaches it even when it came too early.
/// Only ever touched on the client's own actor.
final class IMAPIdleTicket: @unchecked Sendable {
    var stopAsked = false
}

extension IMAPClient {
    /// Waits for the server to tell something about the open mailbox: new mail, removed mail, changed flags.
    /// Comes back as soon as something happens, or when the time is up, and always leaves IDLE cleanly.
    /// Cancelling the task ends the wait early, the same clean way.
    ///
    /// The link's own read time-out must be longer than this wait.
    public func idle(timeout: TimeInterval = 9 * 60) async throws -> IMAPIdleResult {
        let ticket = IMAPIdleTicket()
        // The wait runs in a task of its own: cancelling the caller must end IDLE with a DONE,
        // not cut a read in half and leave the line out of step with the server.
        let work = Task { try await self.serial { try await self.runIdle(ticket, timeout: timeout) } }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            Task { await self.stop(ticket) }
        }
    }

    /// Ends a running `idle` early, from any other task. Does nothing when no IDLE is running.
    public func stopIdle() async {
        idleTicket?.stopAsked = true
        try? await sendDone()
    }

    private func stop(_ ticket: IMAPIdleTicket) async {
        ticket.stopAsked = true
        if idleTicket === ticket { try? await sendDone() }
    }

    /// Sends DONE once, when IDLE is waiting.
    func sendDone() async throws {
        guard idleOpen else { return }
        idleOpen = false
        try await write(line: "DONE")
    }

    private func timeUp(_ ticket: IMAPIdleTicket) async {
        guard idleTicket === ticket else { return }
        try? await sendDone()
    }

    private func runIdle(_ ticket: IMAPIdleTicket, timeout: TimeInterval) async throws -> IMAPIdleResult {
        if let broken { throw broken }
        guard has("IDLE") else {
            throw IMAPError(.notOffered, "This mail server cannot wait for new mail (no IDLE).")
        }
        // Stopped before it began: nothing to wait for.
        if ticket.stopAsked { return IMAPIdleResult() }

        let tag = nextTag()
        try await write(line: "\(tag) IDLE")

        var outcome = IMAPOutcome()
        var done: IMAPStatusLine?
        idleTicket = ticket
        idleEvents = []
        var kept = false
        defer {
            // When the wait ended badly, what was heard so far is still worth reading later.
            let heard = idleEvents ?? []
            idleEvents = nil
            idleOpen = false
            idleTicket = nil
            if !kept { heard.forEach { add($0) } }
        }

        // First the server must say it is waiting.
        while true {
            let response = try await next()
            if case .goAhead = response { break }
            if case .status(let line) = response, line.tag == tag {
                done = line
                break
            }
            try take(response, wants: [], into: &outcome)
        }

        if done == nil {
            idleOpen = true
            // IMAP servers drop a silent line after 30 minutes: never wait longer than 29.
            let seconds = min(max(timeout, 0), 29 * 60)
            let timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.timeUp(ticket)
            }
            defer { timer.cancel() }
            if ticket.stopAsked { try await sendDone() }

            while done == nil {
                let response = try await next()
                if case .status(let line) = response, line.tag == tag {
                    done = line
                    break
                }
                try take(response, wants: [], into: &outcome)
                // Something happened: stop waiting, and keep reading what else comes before the server's OK.
                if !(idleEvents ?? []).isEmpty { try await sendDone() }
            }
        }

        guard let done else { throw lost(IMAPError(.unreadable, "The mail server never ended the wait.")) }
        _ = try finish(done, outcome: outcome)
        kept = true
        return IMAPIdleResult(events: idleEvents ?? [])
    }
}
