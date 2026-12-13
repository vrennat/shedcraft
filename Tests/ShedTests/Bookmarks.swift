import Foundation
import ShedAudio
import Testing

@testable import ShedCore

@Test func fallbackScope() throws {
  var attempts = [URL.BookmarkCreationOptions]()
  let ref = try AudioSourceRef(
    url: URL(fileURLWithPath: "/test"), hash: "", rate: 48000,
    frames: 1, tuning: 0
  ) { flags in
    attempts.append(flags)
    if flags.contains(.withSecurityScope) { throw CocoaError(.fileReadNoPermission) }
    return Data([1])
  }
  #expect(!ref.securityScoped)
  #expect(
    attempts == [
      [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
      [.withoutImplicitSecurityScope],
    ])
}

@Test func reselectLostSource() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture())
  let root = dir.appendingPathComponent("Lost.shed")
  let file = dir.appendingPathComponent("test.wav")
  let other = dir.appendingPathComponent("different.wav")
  try fixture(1, 12).write(other)
  p.primarySource.bookmark = Data([1, 2, 3])
  try PackageStore.save(p, to: root)
  await #expect(throws: SourceAccessError.self) { try await Track.open(root) }
  await #expect(throws: Error.self) { try await Track.open(root, reselecting: other) }
  let restored = try await Track.open(root, reselecting: file)
  #expect(restored.diskState == p)
  #expect(restored.project.primarySource.bookmark != p.primarySource.bookmark)
  try restored.save(restored.project, to: root, replacing: p)
  #expect(try await Track.open(root).project == restored.project)
}
