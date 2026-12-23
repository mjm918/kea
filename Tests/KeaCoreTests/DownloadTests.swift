import Foundation
import Testing
@testable import KeaCore

@Suite struct DownloadTests {
    @Test func splitCoversTheWholeFile() {
        let parts = DownloadPlan.split(size: 10_000_000, connections: 8)
        #expect(parts.count == 8)
        #expect(parts.first?.start == 0)
        #expect(parts.last?.end == 9_999_999)
        for (a, b) in zip(parts, parts.dropFirst()) { #expect(a.end + 1 == b.start) }
        #expect(parts.reduce(0) { $0 + $1.length } == 10_000_000)
        // Small files take one connection.
        #expect(DownloadPlan.split(size: 300_000, connections: 8).count == 1)
    }

    @Test func aFreeConnectionTakesHalfOfTheBiggestPart() {
        var parts = DownloadPlan.split(size: 8_000_000, connections: 2)
        parts[0].done = parts[0].length          // the first finished
        parts[1].done = 1_000_000                // the second has 3 MB left
        let before = parts[1].end
        let new = DownloadPlan.steal(&parts, busy: [1])
        #expect(new == 2)
        #expect(parts[1].end + 1 == parts[2].start)
        #expect(parts[2].end == before)
        #expect(abs(parts[1].remaining - parts[2].remaining) <= 1)
        // Nothing left worth cutting.
        var tiny = [DownloadPart(start: 0, end: 600_000, done: 300_000)]
        #expect(DownloadPlan.steal(&tiny, busy: [0]) == nil)
    }

    @Test func readsSizesAndNames() {
        #expect(DownloadPlan.totalSize(contentRange: "bytes 0-0/12345") == 12345)
        #expect(ContentDisposition.filename("attachment; filename=\"report 2026.pdf\"") == "report 2026.pdf")
        #expect(ContentDisposition.filename("attachment; filename*=UTF-8''caf%C3%A9.zip") == "café.zip")
        #expect(ContentDisposition.filename("attachment; filename=../../etc/passwd") == "-..-etc-passwd")
        #expect(ContentDisposition.filename("inline") == nil)
    }

    @Test func readsHLSLists() {
        let base = URL(string: "https://cdn.example.com/v/master.m3u8")!
        let master = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",DEFAULT=YES,URI="audio/en.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="avc1.4d401e,mp4a.40.2"
            360/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,AUDIO="aud"
            https://other.example.com/1080/index.m3u8
            """
        #expect(HLS.isMaster(master))
        let variants = HLS.variants(master, base: base)
        #expect(variants.map(\.label) == ["1080p", "360p"])
        #expect(variants[0].url.absoluteString == "https://other.example.com/1080/index.m3u8")
        #expect(variants[0].audio?.absoluteString == "https://cdn.example.com/v/audio/en.m3u8")
        #expect(variants[1].url.absoluteString == "https://cdn.example.com/v/360/index.m3u8")

        let media = HLS.media("""
            #EXTM3U
            #EXT-X-TARGETDURATION:6
            #EXT-X-MAP:URI="init.mp4"
            #EXTINF:6.0,
            seg1.m4s
            #EXTINF:4.5,
            seg2.m4s
            #EXT-X-ENDLIST
            """, base: URL(string: "https://cdn.example.com/v/360/index.m3u8")!)
        #expect(media.segments.count == 2)
        #expect(media.map?.absoluteString == "https://cdn.example.com/v/360/init.mp4")
        #expect(media.duration == 10.5)
        #expect(media.isMP4)
        #expect(media.encryption == nil)
        #expect(HLS.media("#EXT-X-KEY:METHOD=AES-128,URI=\"k\"\n#EXTINF:2,\na.ts", base: base).encryption == "AES-128")
        #expect(media.lock == .none)
        #expect(media.keys == [nil, nil])
    }

    @Test func aKeyTheSiteHandsOutIsReadWithItsPieces() {
        let base = URL(string: "https://cdn.example.com/v/720/index.m3u8")!
        let media = HLS.media("""
            #EXTM3U
            #EXT-X-MEDIA-SEQUENCE:7
            #EXT-X-KEY:METHOD=AES-128,URI="../keys/a.key"
            #EXTINF:4,
            a.ts
            #EXTINF:4,
            b.ts
            #EXT-X-KEY:METHOD=AES-128,URI="https://keys.example.com/b",IV=0x000102030405060708090A0B0C0D0E0F
            #EXTINF:4,
            c.ts
            #EXT-X-KEY:METHOD=NONE
            #EXTINF:4,
            d.ts
            """, base: base)
        #expect(media.lock == .key)
        #expect(media.firstNumber == 7)
        #expect(media.keys.map { $0?.uri?.absoluteString } == ["https://cdn.example.com/v/keys/a.key", "https://cdn.example.com/v/keys/a.key", "https://keys.example.com/b", nil])
        // No start block in the list: it is the piece's number. Piece b is number 8.
        #expect(media.startBlock(1) == Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8]))
        #expect(media.startBlock(2) == Data(0...15))
        #expect(HLS.startBlock(number: 258) == Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2]))
    }

    @Test func aListWithAnOddPieceNumberCannotStopKea() {
        let base = URL(string: "https://cdn.example.com/v/index.m3u8")!
        func media(_ number: String) -> HLS.Media {
            HLS.media("#EXT-X-MEDIA-SEQUENCE:\(number)\n#EXT-X-KEY:METHOD=AES-128,URI=\"k\"\n#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts", base: base)
        }
        // The biggest number a list may hold: the second piece's number wraps round to 0.
        let biggest = media("18446744073709551615")
        #expect(biggest.firstNumber == UInt64.max)
        #expect(biggest.startBlock(0) == Data(repeating: 0, count: 8) + Data(repeating: 0xFF, count: 8))
        #expect(biggest.startBlock(1) == Data(repeating: 0, count: 16))
        // The biggest signed number plus one piece, a number too big to hold, a negative one and words: no stop.
        #expect(media("9223372036854775807").startBlock(1) == Data([0, 0, 0, 0, 0, 0, 0, 0, 0x80, 0, 0, 0, 0, 0, 0, 0]))
        for odd in ["99999999999999999999999999", "-5", "many", ""] {
            #expect(media(odd).firstNumber == 0)
            #expect(media(odd).startBlock(1) == HLS.startBlock(number: 1))
        }
        // A piece that is not in the list has no key of its own to read.
        #expect(biggest.startBlock(-3) == biggest.startBlock(0))
        #expect(biggest.startBlock(50).count == 16)
    }

    @Test func aLockedStartPieceTakesTheKeyAboveIt() {
        let media = HLS.media("""
            #EXT-X-KEY:METHOD=AES-128,URI="k",IV=0x00000000000000000000000000000001
            #EXT-X-MAP:URI="init.mp4"
            #EXTINF:4,
            1.m4s
            """, base: URL(string: "https://cdn.example.com/v/index.m3u8")!)
        #expect(media.mapKey?.uri?.absoluteString == "https://cdn.example.com/v/k")
        #expect(media.mapKey?.iv?.last == 1)
        #expect(media.lock == .key)
    }

    @Test func rightsSystemsAreNamedAndNotOpened() {
        let base = URL(string: "https://cdn.example.com/v/index.m3u8")!
        func lock(_ key: String) -> HLS.Lock { HLS.media("\(key)\n#EXTINF:4,\na.ts", base: base).lock }
        #expect(lock("#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://abc\",KEYFORMAT=\"com.apple.streamingkeydelivery\",KEYFORMATVERSIONS=\"1\"") == .rights("FairPlay"))
        #expect(lock("#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://abc\"") == .rights("FairPlay"))
        #expect(lock("#EXT-X-KEY:METHOD=SAMPLE-AES-CTR,URI=\"data:text/plain;base64,AAAA\",KEYFORMAT=\"urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed\"") == .rights("Widevine"))
        #expect(lock("#EXT-X-KEY:METHOD=SAMPLE-AES-CTR,URI=\"data:text/plain;base64,AAAA\",KEYFORMAT=\"com.microsoft.playready\"") == .rights("PlayReady"))
        #expect(lock("#EXT-X-KEY:METHOD=AES-128,URI=\"k\",KEYFORMAT=\"com.example.other\"") == .rights("a rights system"))
        // Sample-level locking with a plain key: no rights system, but Kea has no reader for it.
        #expect(lock("#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"https://cdn.example.com/k\"") == .unknown("SAMPLE-AES"))
        // A list cannot point Kea at a file on this Mac, as a key or as a piece.
        #expect(lock("#EXT-X-KEY:METHOD=AES-128,URI=\"file:///etc/hosts\"") == .unknown("AES-128"))
        #expect(HLS.media("#EXTINF:4,\nfile:///etc/hosts\n#EXTINF:4,\nb.ts", base: base).segments.map(\.lastPathComponent) == ["b.ts"])
        // A plain key offered beside a rights system's: the plain one is used.
        let both = HLS.media("""
            #EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://abc",KEYFORMAT="com.apple.streamingkeydelivery"
            #EXT-X-KEY:METHOD=AES-128,URI="k"
            #EXTINF:4,
            a.ts
            """, base: base)
        #expect(both.lock == .key)
        // One piece under a rights system is enough to stop.
        let mixed = HLS.media("""
            #EXT-X-KEY:METHOD=AES-128,URI="k"
            #EXTINF:4,
            a.ts
            #EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://abc"
            #EXTINF:4,
            b.ts
            """, base: base)
        #expect(mixed.lock == .rights("FairPlay"))
    }

    @Test func opensAPieceWithItsKey() throws {
        // Made with: printf 'Kea opens a locked piece.' | openssl enc -aes-128-cbc -K 000102030405060708090a0b0c0d0e0f -iv 0f0e0d0c0b0a09080706050403020100
        let key = Data(0...15), startBlock = Data((0...15).reversed())
        let locked = Data(base64Encoded: "/8vZ89SxoRL766hiN1djDPUL7EQD256MM2V0ProlkJE=")!
        #expect(String(decoding: try HLS.open(locked, key: key, startBlock: startBlock), as: UTF8.self) == "Kea opens a locked piece.")
        // The wrong key, a cut piece and a short key are refused, not passed on as noise.
        #expect(throws: HLS.LockProblem.self) { try HLS.open(locked, key: Data(repeating: 9, count: 16), startBlock: startBlock) }
        #expect(throws: HLS.LockProblem.self) { try HLS.open(locked.dropLast(3), key: key, startBlock: startBlock) }
        #expect(throws: HLS.LockProblem.self) { try HLS.open(locked, key: Data(0...7), startBlock: startBlock) }
    }
}
