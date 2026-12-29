import Foundation

/// How often someone may ask. Addresses are kept in memory only, for as long as it takes to count, and never on disk.
actor Limits {
    private struct Bucket { var left: Double; var time: Double }
    private var buckets: [String: Bucket] = [:]

    /// Takes one from a bucket that holds `burst` and fills again in `seconds`.
    func take(_ who: String, burst: Double, seconds: Double, now: Double = Date().timeIntervalSince1970) throws { try take(who, 1, burst: burst, seconds: seconds, now: now) }

    /// Takes what a request turned out to weigh. The bucket may go below empty: then the next one has to wait.
    func charge(_ who: String, _ amount: Int, burst: Double, seconds: Double, now: Double = Date().timeIntervalSince1970) {
        guard amount > 0 else { return }
        try? take(who, 0, burst: burst, seconds: seconds, now: now)
        buckets[who]?.left -= Double(amount)
    }

    /// - Parameter amount: 0 only asks whether there is anything left.
    func take(_ who: String, _ amount: Double, burst: Double, seconds: Double, now: Double = Date().timeIntervalSince1970) throws {
        if buckets.count > 20_000 { buckets = buckets.filter { now - $0.value.time < 600 || $0.value.left < 0 } }
        let rate = burst / seconds
        var bucket = buckets[who] ?? Bucket(left: burst, time: now)
        bucket.left = min(burst, bucket.left + (now - bucket.time) * rate)
        bucket.time = now
        guard bucket.left >= 1 else {
            buckets[who] = bucket
            // With a limit of 0 it never fills.
            let wait = rate > 0 ? ((1 - bucket.left) / rate).rounded(.up) : seconds
            throw Refusal.busy(Int(min(max(1, wait), 86_400)))
        }
        bucket.left -= amount
        buckets[who] = bucket
    }

    /// One home network counts as one: for IPv6 that is the first half of the address.
    static func who(_ address: String) -> String {
        guard address.contains(":"), !address.contains(".") else { return address }
        let sides = address.components(separatedBy: "::")
        var groups = sides[0].split(separator: ":").map(String.init)
        if sides.count > 1 {
            let tail = sides[1].split(separator: ":").map(String.init)
            groups += Array(repeating: "0", count: max(0, 8 - groups.count - tail.count)) + tail
        }
        return groups.prefix(4).joined(separator: ":") + "::/64"
    }
}

/// Lets a few heavy requests through at a time, so a small machine does not run out of memory.
actor Gate {
    private var free: Int
    private var queue: [CheckedContinuation<Void, Never>] = []
    init(_ width: Int) { free = width }

    private func enter() async throws {
        if free > 0 { free -= 1; return }
        guard queue.count < 200 else { throw Refusal(status: 503, message: "The server is busy.", retryAfter: 10) }
        await withCheckedContinuation { queue.append($0) }
    }

    private func leave() { if queue.isEmpty { free += 1 } else { queue.removeFirst().resume() } }

    func pass<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        try await enter()
        do { let out = try await work(); leave(); return out } catch { leave(); throw error }
    }
}

/// How many are sending something big at this moment, together and from one address. What they send is in memory
/// until it is whole, and a slow sender must not keep the others out.
actor Senders {
    private var busy: [String: Int] = [:]
    private var all = 0

    private func enter(_ who: String) throws {
        guard all < 16, busy[who, default: 0] < 4 else { throw Refusal(status: 503, message: "The server is busy.", retryAfter: 5) }
        all += 1
        busy[who, default: 0] += 1
    }

    private func leave(_ who: String) {
        all -= 1
        busy[who] = busy[who].flatMap { $0 > 1 ? $0 - 1 : nil }
    }

    func pass<T: Sendable>(_ who: String, _ work: @Sendable () async throws -> T) async throws -> T {
        try enter(who)
        defer { leave(who) }
        return try await work()
    }
}

/// Wakes those who wait for something under a name.
actor Bell {
    private var waiting: [String: [Int: CheckedContinuation<Void, Never>]] = [:]
    private var early: Set<Int> = []
    private var next = 0
    private(set) var count = 0

    func ring(_ name: String) {
        for (_, one) in waiting.removeValue(forKey: name) ?? [:] { one.resume(); count -= 1 }
    }

    /// Until the bell rings, the time is up, or the asker went away.
    func wait(_ name: String, seconds: Double) async throws {
        guard count < 2000, (waiting[name]?.count ?? 0) < 40 else { throw Refusal(status: 503, message: "The server is busy.", retryAfter: 30) }
        let id = next
        next += 1
        let timer = Task { try? await Task.sleep(for: .seconds(seconds)); self.end(name, id) }
        defer { timer.cancel(); early.remove(id) }
        await withTaskCancellationHandler {
            await withCheckedContinuation { one in
                if early.remove(id) != nil || Task.isCancelled { one.resume(); return }
                waiting[name, default: [:]][id] = one
                count += 1
            }
        } onCancel: { Task { await self.end(name, id) } }
    }

    private func end(_ name: String, _ id: Int) {
        guard let one = waiting[name]?.removeValue(forKey: id) else { early.insert(id); return }
        if waiting[name]?.isEmpty == true { waiting[name] = nil }
        count -= 1
        one.resume()
    }
}

/// Where two devices leave each other notes while they pair. In memory only, gone after a few minutes.
actor Rooms {
    private struct Room { var slots: [String: Data] = [:]; var made: Double }
    private var rooms: [String: Room] = [:]
    static let life: Double = 720

    private func tidy(_ now: Double) { if rooms.count > 50 { rooms = rooms.filter { now - $0.value.made < Self.life } } }

    /// A slot is filled once: nobody can write over what is there.
    func leave(_ data: Data, room: String, slot: String, now: Double = Date().timeIntervalSince1970) throws {
        tidy(now)
        var one = rooms[room].flatMap { now - $0.made < Self.life ? $0 : nil } ?? Room(made: now)
        guard one.slots[slot] == nil else { throw Refusal(status: 409, message: "That is taken.") }
        guard one.slots.count < 8, rooms.count < 5000 else { throw Refusal(status: 503, message: "The server is busy.", retryAfter: 60) }
        one.slots[slot] = data
        rooms[room] = one
    }

    func look(room: String, slot: String, now: Double = Date().timeIntervalSince1970) -> Data? {
        guard let one = rooms[room], now - one.made < Self.life else { return nil }
        return one.slots[slot]
    }
}
