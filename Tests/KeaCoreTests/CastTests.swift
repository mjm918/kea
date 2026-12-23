import XCTest
@testable import KeaCore

final class CastTests: XCTestCase {
    // MARK: YouTube to the TV's own app

    func testYouTubeVideoID() {
        let id = "dQw4w9WgXcQ"
        for address in ["https://www.youtube.com/watch?v=\(id)", "https://www.youtube.com/watch?list=PLx&v=\(id)&t=42s", "https://youtu.be/\(id)?si=abc",
                        "https://m.youtube.com/watch?v=\(id)", "https://www.youtube.com/shorts/\(id)", "https://www.youtube.com/embed/\(id)?autoplay=1",
                        "https://www.youtube.com/live/\(id)", "https://music.youtube.com/watch?v=\(id)"] {
            XCTAssertEqual(YouTubeCast.videoID(of: URL(string: address)), id, address)
        }
        for address in ["https://www.youtube.com/", "https://www.youtube.com/results?search_query=kea", "https://www.youtube.com/watch?v=short",
                        "https://www.youtube.com/watch?v=dQw4w9WgXc%3F", "http://www.youtube.com/watch?v=\(id)", "https://youtube.fernhill.example/watch?v=\(id)",
                        "https://fernhill.example/watch?v=\(id)", "https://www.youtube.com/@fernhill"] {
            XCTAssertNil(YouTubeCast.videoID(of: URL(string: address)), address)
        }
        XCTAssertNil(YouTubeCast.videoID(of: nil))
        XCTAssertTrue(YouTubeCast.isYouTube(URL(string: "https://www.youtube.com/")))
        XCTAssertFalse(YouTubeCast.isYouTube(URL(string: "https://fernhill.example/")))
    }

    func testYouTubeScreenAndPass() throws {
        let said = try JSONValue.parse(#"{"type":"mdxSessionStatus","data":{"screenId":"scr-1","deviceId":"d"}}"#)
        XCTAssertEqual(YouTubeCast.screenID(in: said), "scr-1")
        XCTAssertNil(YouTubeCast.screenID(in: try JSONValue.parse(#"{"type":"mdxSessionStatus","data":{}}"#)))
        XCTAssertNil(YouTubeCast.screenID(in: try JSONValue.parse(#"{"type":"other","data":{"screenId":"scr-1"}}"#)))
        XCTAssertEqual(YouTubeCast.tokenBody(screen: "scr 1&x"), "screen_ids=scr%201%26x")
        XCTAssertEqual(YouTubeCast.token(in: Data(#"{"screens":[{"screenId":"scr-1","loungeToken":"tok-9","expiration":1}]}"#.utf8)), "tok-9")
        XCTAssertNil(YouTubeCast.token(in: Data(#"{"screens":[]}"#.utf8)))
        XCTAssertNil(YouTubeCast.token(in: Data("not json".utf8)))
    }

    func testYouTubeTalk() {
        // The answer to opening a talk, as YouTube sends it: a count line, then a list of small lists.
        let answer = """
            281
            [[0,["c","SID-abc_123","",8]]
            ,[1,["S","gs-xyz_456"]]
            ,[2,["loungeStatus",{"devices":"[]"}]]
            ]
            """
        XCTAssertEqual(YouTubeCast.session(in: answer), YouTubeCast.Session(sid: "SID-abc_123", gsession: "gs-xyz_456"))
        XCTAssertNil(YouTubeCast.session(in: "[[0,[\"c\",\"SID\",\"\",8]]]"), "both ids are needed")
        XCTAssertNil(YouTubeCast.session(in: ""))

        XCTAssertEqual(YouTubeCast.bindAddress(nil, request: 0).absoluteString, "https://www.youtube.com/api/lounge/bc/bind?RID=0&VER=8&CVER=1")
        XCTAssertEqual(YouTubeCast.bindAddress(.init(sid: "S 1", gsession: "g"), request: 3).absoluteString,
                       "https://www.youtube.com/api/lounge/bc/bind?SID=S%201&gsessionid=g&RID=3&VER=8&CVER=1")
        XCTAssertEqual(YouTubeCast.openBody(id: "kea-1"),
                       "device=REMOTE_CONTROL&id=kea-1&name=Kea&mdx-version=3&pairing_type=cast&app=android-phone-13.14.55")
        XCTAssertEqual(YouTubeCast.playBody(video: "dQw4w9WgXcQ", at: 83.7),
                       "count=1&ofs=0&req0__sc=setPlaylist&req0_videoId=dQw4w9WgXcQ&req0_currentTime=83&req0_currentIndex=-1&req0_audioOnly=false&req0_listId=")
        XCTAssertTrue(YouTubeCast.playBody(video: "x", at: -5).contains("req0_currentTime=0&"))
        XCTAssertEqual(YouTubeCast.sayBody("pause", said: 2), "count=1&ofs=2&req0__sc=pause")

        let playing = #"[[3,["nowPlaying",{"videoId":"dQw4w9WgXcQ","currentTime":"4.2","state":"1"}]]]"#
        XCTAssertEqual(YouTubeCast.nowPlaying(in: playing), "dQw4w9WgXcQ")
        XCTAssertNil(YouTubeCast.nowPlaying(in: #"[[3,["nowPlaying",{}]]]"#))
        XCTAssertNil(YouTubeCast.nowPlaying(in: answer))
    }

    // MARK: A TV's own door for opening apps

    func testDialAnswers() {
        let found = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nLocation: http://192.0.2.7:7678/nservice/\r\nST: urn:dial-multiscreen-org:service:dial:1\r\n\r\n"
        XCTAssertEqual(DialTV.location(in: found, host: "192.0.2.7")?.absoluteString, "http://192.0.2.7:7678/nservice/")
        XCTAssertNil(DialTV.location(in: found, host: "192.0.2.8"), "an answer that points at another machine is not followed")
        XCTAssertNil(DialTV.location(in: "HTTP/1.1 200 OK\r\nLOCATION: https://192.0.2.7/x\r\n\r\n", host: "192.0.2.7"))
        XCTAssertNil(DialTV.location(in: "HTTP/1.1 200 OK\r\n\r\n", host: "192.0.2.7"))

        XCTAssertEqual(DialTV.apps(from: "http://192.0.2.7:8080/ws/apps", host: "192.0.2.7")?.absoluteString, "http://192.0.2.7:8080/ws/apps/")
        XCTAssertEqual(DialTV.apps(from: " http://192.0.2.7:8080/ws/apps/ ", host: "192.0.2.7")?.absoluteString, "http://192.0.2.7:8080/ws/apps/")
        XCTAssertNil(DialTV.apps(from: "http://fernhill.example/apps/", host: "192.0.2.7"))
        XCTAssertNil(DialTV.apps(from: nil, host: "192.0.2.7"))

        let stopped = #"<?xml version="1.0"?><service xmlns="urn:dial-multiscreen-org:schemas:dial" dialVer="2.2"><name>YouTube</name><options allowStop="true"/><state>stopped</state><link rel="run" href="run"/><additionalData><brand>Fernhill</brand></additionalData></service>"#
        XCTAssertEqual(DialTV.app(in: stopped), DialTV.App(running: false, canStop: true, screen: nil, run: "run"))
        let running = #"<service><name>YouTube</name><options allowStop="false"/><state>running</state><link rel="run" href="run1"/><additionalData><screenId>scr-77</screenId><theme>cl</theme></additionalData></service>"#
        XCTAssertEqual(DialTV.app(in: running), DialTV.App(running: true, canStop: false, screen: "scr-77", run: "run1"))
        XCTAssertNil(DialTV.app(in: "<html>Not Found</html>"))
        XCTAssertEqual(DialTV.app(in: #"<service><state>running</state><link rel="run" href="../../x"/></service>"#)?.run, "run", "an odd address is not used")

        XCTAssertEqual(DialTV.youTubeBody(code: "c-1", video: "dQw4w9WgXcQ", at: 12.9), "pairingCode=c-1&v=dQw4w9WgXcQ&t=12")
    }

    func testOnlyHomeAddressesGetAKnock() {
        for home in ["192.168.1.20", "10.0.0.7", "172.16.4.1", "172.31.255.254", "169.254.10.3", "127.0.0.1", "100.64.0.9"] {
            XCTAssertTrue(DialTV.isHome(home), home)
        }
        for other in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.1.1", "100.128.0.1", "192.168.1", "192.168.1.20.5", "192.168.1.256",
                      "192.168.1.x", "fernhill.example", "192.168.1.20:80", "", "١٩٢.168.1.20", "192.168..20", "0192.168.1.20"] {
            XCTAssertFalse(DialTV.isHome(other), other)
        }
    }

    func testWakingASleepingTV() {
        let answer = "HTTP/1.1 200 OK\r\nLOCATION: http://192.0.2.7:7678/nservice/\r\nWAKEUP: MAC=02:1a:2b:3c:4d:5e;Timeout=10\r\n\r\n"
        XCTAssertEqual(DialTV.wake(in: answer), DialTV.Wake(card: [0x02, 0x1a, 0x2b, 0x3c, 0x4d, 0x5e], seconds: 10))
        XCTAssertEqual(DialTV.wake(in: "wakeup: Timeout=900; MAC=02-1A-2B-3C-4D-5E")?.seconds, 60, "a long wait is cut")
        XCTAssertEqual(DialTV.wake(in: "WAKEUP: MAC=02:1a:2b:3c:4d:5e")?.seconds, 10)
        XCTAssertNil(DialTV.wake(in: "HTTP/1.1 200 OK\r\nST: x\r\n\r\n"), "a TV that does not sleep this way")
        XCTAssertNil(DialTV.wake(in: "WAKEUP: MAC=ff:ff:ff:ff:ff:ff;Timeout=10"), "everybody is not one TV")
        XCTAssertNil(DialTV.wake(in: "WAKEUP: MAC=00:00:00:00:00:00;Timeout=10"))
        XCTAssertNil(DialTV.wake(in: "WAKEUP: MAC=01:00:5e:00:00:fb;Timeout=10"), "a group address is not one TV")
        XCTAssertNil(DialTV.wake(in: "WAKEUP: MAC=02:1a:2b:3c:4d;Timeout=10"))
        XCTAssertNil(DialTV.wake(in: "WAKEUP: MAC=02:1a:2b:3c:4d:zz;Timeout=10"))

        let packet = DialTV.wakePacket(for: [0x02, 0x1a, 0x2b, 0x3c, 0x4d, 0x5e])
        XCTAssertEqual(packet.count, 102)
        XCTAssertEqual(Array(packet.prefix(6)), [UInt8](repeating: 0xFF, count: 6))
        XCTAssertEqual(Array(packet[6..<12]), [0x02, 0x1a, 0x2b, 0x3c, 0x4d, 0x5e])
        XCTAssertEqual(Array(packet[96..<102]), [0x02, 0x1a, 0x2b, 0x3c, 0x4d, 0x5e])
        XCTAssertEqual(DialTV.wakePacket(for: [1, 2, 3]), [])
    }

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
