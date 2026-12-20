import Foundation
import Testing
@testable import KeaCore

@Suite struct MediaNameTests {
    private func name(_ path: String) -> String? { MediaName.fromFile(URL(string: "https://example.com/media/" + path)!) }

    @Test func dropsHashesSizesAndDevices() {
        #expect(name("account-video-d3dd9b1318284d437db6f2cdfa95f530.mp4") == "Account video")
        #expect(name("account-video-mobile-1260d0f7e84132816a4f4e9d71da70c1.mp4") == "Account video")
        #expect(name("receive-video-4c3b036d098b02b14f877f4db0cf712f.webm") == "Receive video")
        #expect(name("tapestry_background_v1.mp4") == "Tapestry background v1")
        #expect(name("Product%20Tour_1080p.mp4") == "Product Tour")
    }

    @Test func saysNothingForEmptyNames() {
        #expect(name("video-mobile-e5e935f406286130b88f3ed8f7503254.mp4") == nil)
        #expect(name("videoplayback.mp4") == nil)
        #expect(name("1280x720.mp4") == nil)
        #expect(name("master.m3u8") == nil)
    }
}
