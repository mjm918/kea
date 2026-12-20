import Foundation
import Testing
@testable import KeaCore

@Suite struct ReleaseInfoTests {
    @Test func comparesVersions() {
        #expect(ReleaseInfo.isNewer("0.2.0", than: "0.1.0"))
        #expect(ReleaseInfo.isNewer("0.10.0", than: "0.9.9"))
        #expect(ReleaseInfo.isNewer("1.0", than: "0.99.99"))
        #expect(!ReleaseInfo.isNewer("0.1.0", than: "0.1.0"))
        #expect(!ReleaseInfo.isNewer("0.1.0", than: "0.1"))
        #expect(!ReleaseInfo.isNewer("0.0.9", than: "0.1.0"))
        #expect(!ReleaseInfo.isNewer("banana", than: "0.1.0"))
    }

    @Test func readsGitHubRelease() throws {
        let json = """
        {"tag_name":"v0.2.0","body":"New things","html_url":"https://github.com/mjm918/kea/releases/tag/v0.2.0",
         "draft":false,"prerelease":false,"assets":[
          {"name":"SHA256SUMS","browser_download_url":"https://github.com/mjm918/kea/releases/download/v0.2.0/SHA256SUMS"},
          {"name":"Kea-0.2.0.dmg","browser_download_url":"https://github.com/mjm918/kea/releases/download/v0.2.0/Kea-0.2.0.dmg"},
          {"name":"Kea-0.2.0.zip","browser_download_url":"https://github.com/mjm918/kea/releases/download/v0.2.0/Kea-0.2.0.zip"}]}
        """
        let info = try ReleaseInfo.parse(Data(json.utf8))
        #expect(info.version == "0.2.0")
        #expect(info.notes == "New things")
        #expect(info.zip?.lastPathComponent == "Kea-0.2.0.zip")
        #expect(info.dmg?.lastPathComponent == "Kea-0.2.0.dmg")
    }

    @Test func refusesDraftsAndPlainHttp() throws {
        let draft = #"{"tag_name":"v0.3.0","draft":true,"assets":[]}"#
        #expect(throws: ReleaseError.self) { try ReleaseInfo.parse(Data(draft.utf8)) }
        let plain = #"{"tag_name":"v0.3.0","assets":[{"name":"Kea-0.3.0.zip","browser_download_url":"http://example.com/Kea-0.3.0.zip"}]}"#
        #expect(try ReleaseInfo.parse(Data(plain.utf8)).zip == nil)
    }
}
