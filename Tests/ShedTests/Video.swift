import Foundation
import Testing

@testable import ShedApp

@Test func videoLinks() {
  let id = "M7lc1UVf-VE"
  for prefix in [
    "https://www.youtube.com/watch?v=", "https://youtu.be/", "https://m.youtube.com/shorts/",
    "https://youtube.com/embed/",
  ] {
    #expect(VideoLink(prefix + id)?.id == id)
  }
  for text in [
    "http://youtu.be/" + id, "https://youtube.com.example/watch?v=" + id,
    "https://youtu.be/123", "https://youtu.be/" + id + "%27", "https://a@youtu.be/" + id,
  ] {
    #expect(VideoLink(text) == nil)
  }
}

@Test @MainActor func downloaderReportsFileAndErrors() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  func tool(_ body: String) throws -> URL {
    let url = folder.appendingPathComponent(UUID().uuidString)
    try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
  }
  let link = try #require(VideoLink("https://youtu.be/M7lc1UVf-VE"))
  var seen = [Double]()
  let file = try await YouTubeDownload.run(
    link, tool: tool("echo 'SHED  50.0%'; echo 'FILE /tmp/a song.m4a'"), folder: folder
  ) { seen.append($0) }
  #expect(file.path == "/tmp/a song.m4a" && seen == [0.5])
  await #expect(throws: YouTubeDownload.Failure.self) {
    try await YouTubeDownload.run(
      link, tool: tool("echo 'ERROR: unavailable' >&2; exit 1"), folder: folder
    ) { _ in }
  }
  #expect(YouTubeDownload.arguments(link, folder: folder).suffix(2).first == "--")
}
