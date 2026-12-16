import Foundation
import Testing

@testable import ShedAnalysis

@Test func roFormerReleasePins() throws {
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let model = try Model.read(registry, id: .roformer)
  #expect(model.sizeBytes == 327_642_134)
  #expect(model.sha256 == "eb420c4fc20175fbfe9a7f32b8fef3ab1dd3a814915ae5db4b4ca29238519794")
  #expect(HTTPS.allowed(model.url))
  let original = try String(contentsOf: registry, encoding: .utf8)
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let bad = dir.appending(path: "registry.json")
  for (from, to) in [
    ("github.com/jonkubis/", "example.org/jonkubis/"),
    ("github.com/jonkubis/", "github.com/another/"),
    (model.url.absoluteString, model.url.absoluteString + "?other"),
    (model.sha256, String(repeating: "a", count: 64)),
    (String(model.sizeBytes), "327642133"),
    ("79076395", "200000001"),
  ] {
    let changed = original.replacingOccurrences(of: from, with: to)
    try #require(changed != original)
    try changed.write(to: bad, atomically: true, encoding: .utf8)
    #expect(throws: CocoaError.self) { try Model.read(bad, id: .roformer) }
  }
}

@Test func roFormerExtractsOnlyCoreML() throws {
  let dir = try temporary()
  let fm = FileManager.default
  defer { try? fm.removeItem(at: dir) }
  let prefix = "bs_roformer_6stem.mlpackage/"
  let members = [
    "Manifest.json", "Data/com.apple.CoreML/model.mlmodel",
    "Data/com.apple.CoreML/weights/weight.bin",
  ]
  let entries =
    members.map { prefix + $0 } + [
      "driver.py", prefix + "driver.py", "other.mlpackage/Manifest.json",
    ]
  for path in entries {
    let file = dir.appending(path: path)
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(path.utf8).write(to: file)
  }
  let zip = Process()
  zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
  zip.currentDirectoryURL = dir
  zip.arguments = ["-q", "test.zip"] + entries
  try zip.run()
  zip.waitUntilExit()
  try #require(zip.terminationStatus == 0)
  let archive = try Data(contentsOf: dir.appending(path: "test.zip"))
  let stage = dir.appending(path: "stage")
  try fm.createDirectory(at: stage, withIntermediateDirectories: false)
  let package = try ModelID.roformer.unpack(archive, in: stage)
  for member in members {
    let data = try Data(contentsOf: package.appending(path: member))
    #expect(data == Data((prefix + member).utf8))
  }
  let files = try fm.subpathsOfDirectory(atPath: stage.path).filter { path in
    (try stage.appending(path: path).resourceValues(forKeys: [.isRegularFileKey])).isRegularFile
      == true
  }
  #expect(Set(files) == Set(members.map { prefix + $0 } + ["source.zip"]))
}
