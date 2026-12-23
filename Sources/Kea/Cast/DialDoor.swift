import Darwin
import Foundation
import KeaCore

/// A TV's own door for opening apps ("DIAL"), on the home network. Kea knocks only on a TV the user saved, at the
/// address its saved line goes to, and follows no address that points anywhere else.
enum DialDoor {
    /// Talks to the TV alone: no cookies, nothing kept.
    private static let web: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        // A TV that answers "go to this other address" is not followed: Kea talks to the TV and to nothing behind it.
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// The door to one app on a TV.
    struct Door: Sendable {
        var url: URL
        /// The TV's address on the network.
        var host: String
        /// How to wake the TV when it sleeps. Nil when the TV did not say.
        var wake: DialTV.Wake?
    }

    /// The door to the TV's YouTube app, when the TV has this door and YouTube behind it.
    /// - Parameter host: the TV's address on the network, as plain numbers ("192.0.2.7").
    static func youTube(on host: String) async -> Door? {
        // Only a plain address on the home network: it goes into web addresses as it is.
        guard DialTV.isHome(host) else { return nil }
        let answer = await Task.detached(priority: .userInitiated) { search(for: host) }.value
        var folders: [URL] = []
        if let answer, let found = await apps(in: answer, host: host) { folders.append(found) }
        // Many TVs keep the door here, and not every TV answers the search.
        if let usual = URL(string: "http://\(host):8080/ws/apps/"), !folders.contains(usual) { folders.append(usual) }
        for folder in folders {
            let door = folder.appendingPathComponent("YouTube")
            if await state(of: door) != nil { return Door(url: door, host: host, wake: answer.flatMap(DialTV.wake(in:))) }
        }
        return nil
    }

    /// Wakes a sleeping TV, the way its own answer says to. A TV that is on takes no notice.
    nonisolated static func wake(_ door: Door) {
        guard let wake = door.wake else { return }
        let packet = DialTV.wakePacket(for: wake.card)
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0, !packet.isEmpty else { return }
        defer { close(socket) }
        var yes: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var port: UInt16 = 9
        #if DEBUG
        // A stand-in TV in a test cannot listen on so low a port.
        if let other = ProcessInfo.processInfo.environment["KEA_TEST_WAKE_PORT"].flatMap({ UInt16($0) }) { port = other }
        #endif
        // To everyone on this network, since a sleeping machine may have no address, and straight to the TV.
        for target in ["255.255.255.255", door.host] {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            guard inet_pton(AF_INET, target, &address.sin_addr) == 1 else { continue }
            _ = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socket, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// What the TV says about the app now. Nil when it does not answer, or has no such app.
    static func state(of door: URL) async -> DialTV.App? {
        guard let (data, response) = try? await web.data(from: door), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return DialTV.app(in: String(decoding: data.prefix(20_000), as: UTF8.self))
    }

    /// Starts the app with what it should open. True when the TV took it, false when it said no, and nil when
    /// it said nothing at all (a TV that sleeps).
    static func start(_ door: URL, body: String) async -> Bool? {
        var request = URLRequest(url: door)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("text/plain; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        guard let (_, response) = try? await web.data(for: request), let code = (response as? HTTPURLResponse)?.statusCode else {
            #if DEBUG
            await MainActor.run { DebugState.castLog.append("door start: no answer") }
            #endif
            return nil
        }
        #if DEBUG
        await MainActor.run { DebugState.castLog.append("door start: \(code)") }
        #endif
        return (200..<300).contains(code)
    }

    /// Closes the app on the TV.
    static func stop(_ door: URL, run: String) async {
        var request = URLRequest(url: door.appendingPathComponent(run))
        request.httpMethod = "DELETE"
        _ = try? await web.data(for: request)
    }

    /// Reads the folder of the TV's apps from the answer of the description the search points at.
    private static func apps(in answer: String, host: String) async -> URL? {
        guard let location = DialTV.location(in: answer, host: host),
              let (_, response) = try? await web.data(from: location), let http = response as? HTTPURLResponse else { return nil }
        return DialTV.apps(from: http.value(forHTTPHeaderField: "Application-URL"), host: host)
    }

    /// Puts the search to the network and waits a moment for the answer of one TV. Answers of other machines
    /// are not read.
    nonisolated static func search(for host: String) -> String? {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return nil }
        defer { close(socket) }
        var wait = timeval(tv_sec: 0, tv_usec: 400_000)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var hops: UInt8 = 2
        setsockopt(socket, IPPROTO_IP, IP_MULTICAST_TTL, &hops, socklen_t(MemoryLayout<UInt8>.size))

        var everyone = sockaddr_in()
        everyone.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        everyone.sin_family = sa_family_t(AF_INET)
        everyone.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &everyone.sin_addr)
        var wanted = in_addr()
        guard inet_pton(AF_INET, host, &wanted) == 1 else { return nil }
        // Once to everyone, as the rules ask, and once straight to the TV.
        var straight = everyone
        straight.sin_addr = wanted
        let question = Array(DialTV.search.utf8)
        for var target in [everyone, straight] {
            _ = withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socket, question, question.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let until = Date().addingTimeInterval(2)
        while Date() < until {
            var from = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socket, &buffer, buffer.count, 0, $0, &size) }
            }
            guard count > 0 else { continue }
            if from.sin_addr.s_addr == wanted.s_addr { return String(decoding: buffer[0..<count], as: UTF8.self) }
        }
        return nil
    }
}
