import Foundation
import Testing
@testable import KeaCore

@Suite struct PluginRedirectTests {
    private func redirect(to address: String, allowed: Set<String>) async -> URLRequest? {
        let guardian = PluginRedirects(allowed: allowed)
        let task = URLSession.shared.dataTask(with: URL(string: "https://api.example.com/start")!)
        let response = HTTPURLResponse(url: URL(string: "https://api.example.com/start")!, statusCode: 302, httpVersion: nil, headerFields: nil)!
        return await guardian.urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response,
                                         newRequest: URLRequest(url: URL(string: address)!))
    }

    @Test func followsOnlyListedHttpsSites() async {
        let allowed: Set<String> = ["api.example.com", "cdn.example.com"]
        #expect(await redirect(to: "https://cdn.example.com/data", allowed: allowed) != nil)
        #expect(await redirect(to: "https://evil.example.net/steal", allowed: allowed) == nil)
        #expect(await redirect(to: "http://cdn.example.com/data", allowed: allowed) == nil)
        #expect(await redirect(to: "https://169.254.169.254/latest", allowed: allowed) == nil)
    }
}
