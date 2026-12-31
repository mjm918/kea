import Foundation

/// Changes to one Nest from two sides become one: line by line and piece by piece. Undo uses it as well, so taking
/// back a step of yours keeps what somebody else did since.
public enum NestMerge {
    private static let same = SyncRule.fields([:])
    public static let rule = SyncRule.fields([
        "blocks": .list(id: "id", same: nil, each: same),
        "pieces": .list(id: "id", same: nil, each: same),
        "arrows": .list(id: "id", same: nil, each: same),
    ])

    /// `base` is what both started from.
    public static func merge(base: Nest, mine: Nest, theirs: Nest, mineNewer: Bool = true) -> Nest {
        if mine == base { return theirs }
        if theirs == base || mine == theirs { return mine }
        guard let b = SyncJSON.value(base), let m = SyncJSON.value(mine), let t = SyncJSON.value(theirs),
              let made = SyncMerge.merge(rule, base: b, mine: m, theirs: t, mineNewer: mineNewer),
              var out = SyncJSON.decode(Nest.self, made) else { return mineNewer ? mine : theirs }
        // Two people in one line: what each of them wrote stays.
        let was = Dictionary(base.blocks.map { ($0.id, $0.runs) }, uniquingKeysWith: { a, _ in a })
        let here = Dictionary(mine.blocks.map { ($0.id, $0.runs) }, uniquingKeysWith: { a, _ in a })
        let there = Dictionary(theirs.blocks.map { ($0.id, $0.runs) }, uniquingKeysWith: { a, _ in a })
        for i in out.blocks.indices {
            let id = out.blocks[i].id
            guard let b = was[id], let m = here[id], let t = there[id], m != b, t != b, m != t else { continue }
            if let both = words(base: b, mine: m, theirs: t) { out.blocks[i].runs = both }
        }
        return out
    }

    /// One line with the changes of both. Nil when both changed the same words: then one of them has to win.
    static func words(base: [NestRun], mine: [NestRun], theirs: [NestRun]) -> [NestRun]? {
        struct Letter: Equatable { var c: Character, style: NestStyle, link: String? }
        func letters(_ runs: [NestRun]) -> [Letter] { runs.flatMap { run in run.text.map { Letter(c: $0, style: run.style, link: run.link) } } }
        let b = letters(base)
        guard b.count < 20_000 else { return nil }
        /// What a side did: these letters of the base became those.
        func change(_ now: [Letter]) -> (at: Range<Int>, to: ArraySlice<Letter>) {
            var start = 0, end = 0
            while start < b.count, start < now.count, b[start] == now[start] { start += 1 }
            while end < b.count - start, end < now.count - start, b[b.count - 1 - end] == now[now.count - 1 - end] { end += 1 }
            return (start..<(b.count - end), now[start..<(now.count - end)])
        }
        let m = letters(mine), t = letters(theirs)
        var first = change(m), second = change(t)
        // Which of two that begin at the same place comes first must be the same on both sides.
        if first.at.lowerBound > second.at.lowerBound || first.at.lowerBound == second.at.lowerBound && (first.at.upperBound, String(first.to.map(\.c))) > (second.at.upperBound, String(second.to.map(\.c))) { swap(&first, &second) }
        guard first.at.upperBound <= second.at.lowerBound else { return nil }
        let all = Array(b[..<first.at.lowerBound]) + first.to + b[first.at.upperBound..<second.at.lowerBound] + second.to + b[second.at.upperBound...]
        return NestRun.joined(all.map { NestRun(String($0.c), $0.style, link: $0.link) })
    }

    /// `now` without the change that led from `before` to `after`.
    public static func undone(_ now: Nest, before: Nest, after: Nest) -> Nest {
        if now == after { return before }
        return merge(base: after, mine: before, theirs: now)
    }
}
