import XCTest
@testable import KeaCore

final class CastTests: XCTestCase {
    func testMessageBytes() {
        let message = CastMessage(namespace: "ns", payload: "{}")
        // Length, then: version 0, "sender-0", "receiver-0", "ns", text payload, "{}".
        let body: [UInt8] = [0x08, 0x00, 0x12, 8] + Array("sender-0".utf8) + [0x1A, 10] + Array("receiver-0".utf8)
            + [0x22, 2] + Array("ns".utf8) + [0x28, 0x00, 0x32, 2] + Array("{}".utf8)
        XCTAssertEqual([UInt8](message.framed), [0, 0, 0, UInt8(body.count)] + body)
        XCTAssertEqual(CastMessage(body: Data(body)), message)
    }

    func testLongPayloadAndPieces() {
        let long = String(repeating: "é", count: 300)
        let first = CastMessage(source: "a", destination: "b", namespace: "n1", payload: long)
        let second = CastTalk.ping
        let stream = first.framed + second.framed
        var frames = CastFrames()
        var got: [CastMessage] = []
        // Bytes come in odd pieces.
        var at = 0
        for size in [1, 3, 2, 200, 5, 1000] {
            let end = min(at + size, stream.count)
            got += frames.take(stream.subdata(in: at..<end))
            at = end
        }
        XCTAssertEqual(got, [first, second])
        XCTAssertFalse(frames.broken)
    }

    func testNonsenseStops() {
        var frames = CastFrames()
        XCTAssertEqual(frames.take(Data([0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3])), [])
        XCTAssertTrue(frames.broken)
        XCTAssertNil(CastMessage(body: Data([0x12, 0x50, 0x41])))
    }

    func testStatusReading() throws {
        let receiver = try JSONValue.parse(#"{"type":"RECEIVER_STATUS","requestId":2,"status":{"applications":[{"appId":"CC1AD845","displayName":"Default Media Receiver","sessionId":"s1","transportId":"t1","isIdleScreen":false}],"volume":{"level":0.25,"muted":false}}}"#)
        let status = try XCTUnwrap(CastReceiverStatus(receiver))
        XCTAssertEqual(status.volume, 0.25)
        XCTAssertEqual(status.apps.first?.transport, "t1")
        XCTAssertNil(CastMediaStatus(receiver))

        let media = try JSONValue.parse(#"{"type":"MEDIA_STATUS","status":[{"mediaSessionId":7,"playerState":"PAUSED","currentTime":61.5,"media":{"duration":300}}]}"#)
        let playing = try XCTUnwrap(CastMediaStatus(media))
        XCTAssertEqual(playing.session, 7)
        XCTAssertEqual(playing.state, .paused)
        XCTAssertEqual(playing.position, 61.5)
        XCTAssertEqual(playing.duration, 300)
    }

    func testLoadText() {
        let media = CastTalk.Media(address: "http://a/b.m3u8", kind: CastTalk.kind(of: URL(string: "http://a/b.m3u8")!), title: "Clip", mp4Pieces: true)
        let sent = JSONValue.object(CastTalk.load(media, at: 12.34))
        XCTAssertEqual(sent["type"]?.stringValue, "LOAD")
        XCTAssertEqual(sent["currentTime"]?.doubleValue, 12.3)
        XCTAssertEqual(sent["media"]?["contentType"]?.stringValue, "application/x-mpegURL")
        XCTAssertEqual(sent["media"]?["hlsSegmentFormat"]?.stringValue, "fmp4")
        XCTAssertEqual(CastTalk.kind(of: URL(string: "https://a/v?id=3")!), "video/mp4")
        XCTAssertEqual(CastTalk.kind(of: URL(string: "https://a/play?format=m3u8")!), "application/x-mpegURL")
    }

    func testRelayTable() {
        let table = RelayTable(limit: 16)
        let url = URL(string: "https://cdn.example/video/seg 1.ts?token=abc")!
        let path = table.path(for: url)
        XCTAssertTrue(path.hasPrefix("/\(table.token)/"))
        XCTAssertTrue(path.hasSuffix("/seg1.ts"))
        XCTAssertEqual(table.path(for: url), path)
        XCTAssertEqual(table.url(forPath: path), url)
        XCTAssertEqual(table.url(forPath: path + "?x=1"), url)
        // A wrong secret, an id never handed out, or a made-up path gets nothing.
        XCTAssertNil(table.url(forPath: path.replacingOccurrences(of: table.token, with: String(repeating: "0", count: 32))))
        XCTAssertNil(table.url(forPath: "/\(table.token)/zzz/x"))
        XCTAssertNil(table.url(forPath: "/"))
        XCTAssertNil(table.url(forPath: "/../../etc/passwd"))
        // Old entries make room.
        for index in 0..<40 { _ = table.path(for: URL(string: "https://cdn.example/\(index).ts")!) }
        XCTAssertNil(table.url(forPath: path))
        XCTAssertEqual(RelayTable.name(of: URL(string: "https://a/..%2F..%2Fx")!), "media")
    }

    func testStreamListRewrite() {
        let list = """
        #EXTM3U
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x1
        #EXT-X-MAP:URI="/init.mp4"
        #EXTINF:4.0,
        seg1.m4s?x=1
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://abc"
        https://other.example/seg2.m4s
        """
        let base = URL(string: "https://cdn.example/a/b/list.m3u8")!
        let out = StreamList.rewrite(list, base: base) { "R(" + $0.absoluteString + ")" }
        XCTAssertTrue(out.contains(#"URI="R(https://cdn.example/a/b/key.bin)",IV=0x1"#))
        XCTAssertTrue(out.contains(#"#EXT-X-MAP:URI="R(https://cdn.example/init.mp4)""#))
        XCTAssertTrue(out.contains("\nR(https://cdn.example/a/b/seg1.m4s?x=1)\n"))
        XCTAssertTrue(out.contains("R(https://other.example/seg2.m4s)"))
        XCTAssertTrue(out.contains(#"URI="skd://abc""#))
        XCTAssertTrue(StreamList.isProtected(list))
        XCTAssertFalse(StreamList.isProtected("#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"k\"\n"))
        XCTAssertTrue(StreamList.hasMP4Pieces(list))
        XCTAssertFalse(StreamList.hasMP4Pieces("#EXTM3U\n#EXTINF:4,\na.ts\n"))
        XCTAssertTrue(StreamList.isList(Data("\u{FEFF}#EXTM3U\n".utf8)))
        XCTAssertFalse(StreamList.isList(Data("<html>".utf8)))
    }

    func testRelayHTTP() throws {
        let request = try XCTUnwrap(RelayRequest(head: "GET /tok/1/a.mp4 HTTP/1.1\r\nHost: x\r\nrange: bytes=10-19\r\n\r\n"))
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/tok/1/a.mp4")
        XCTAssertEqual(request.range, "bytes=10-19")
        XCTAssertNil(RelayRequest(head: "hello"))
        XCTAssertNil(RelayRequest(head: "GET http://evil/ HTTP/1.1\r\n\r\n"))

        func part(_ range: String?) -> String {
            switch RelayRequest.part(range, size: 100) {
            case .none: return "all"
            case .some(.none): return "bad"
            case .some(.some(let p)): return "\(p.first)-\(p.last)"
            }
        }
        XCTAssertEqual(part(nil), "all")
        XCTAssertEqual(part("bytes=10-19"), "10-19")
        XCTAssertEqual(part("bytes=90-"), "90-99")
        XCTAssertEqual(part("bytes=-10"), "90-99")
        XCTAssertEqual(part("bytes=50-500"), "50-99")
        XCTAssertEqual(part("bytes=100-"), "bad")
        XCTAssertEqual(part("bytes=5-2"), "bad")

        let head = String(decoding: RelayRequest.head(206, [("Content-Type", "video/mp4\r\nX-Bad: 1")]), as: UTF8.self)
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 206 Partial Content\r\n"))
        XCTAssertTrue(head.contains("Content-Type: video/mp4X-Bad: 1\r\n"))
        XCTAssertTrue(head.hasSuffix("Connection: close\r\n\r\n"))
    }
}
