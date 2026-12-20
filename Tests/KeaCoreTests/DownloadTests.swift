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
    }
}
