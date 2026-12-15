import Foundation
import Testing

@testable import ShedApp

@Test func aLaterTagIsAnUpdateAndNothingElseIs() {
  #expect(UpdateCheck.isNewer("v0.1.1", than: "0.1.0"))
  #expect(UpdateCheck.isNewer("v0.2.0", than: "0.1.9"))
  #expect(UpdateCheck.isNewer("v1.0", than: "0.9.9"))
  #expect(UpdateCheck.isNewer("v0.10.0", than: "0.9.0"))
  #expect(!UpdateCheck.isNewer("v0.1.0", than: "0.1.0"))
  #expect(!UpdateCheck.isNewer("v0.1.0", than: "0.1"))
  #expect(!UpdateCheck.isNewer("v0.0.9", than: "0.1.0"))
  #expect(!UpdateCheck.isNewer("nightly", than: "0.1.0"))
  #expect(!UpdateCheck.isNewer("v0.2.0-beta", than: "0.1.0"))
}

@Test func theReleaseReplyDecodes() throws {
  let json = #"{"tag_name":"v0.2.0","html_url":"https://github.com/vrennat/shedcraft/releases/tag/v0.2.0","id":1}"#
  let release = try JSONDecoder().decode(UpdateCheck.Release.self, from: Data(json.utf8))
  #expect(release.tag == "v0.2.0" && release.page.host == "github.com")
}
