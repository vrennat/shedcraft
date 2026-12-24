import Accelerate
import Foundation
import ShedAnalysis
import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

/// Exercise the packaged resources without launching the app or modifying the library.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_RELEASE_APP"] != nil))
@MainActor func releaseAutomaticSections() async throws {
  let env = ProcessInfo.processInfo.environment
  let app = try #require(env["SHED_RELEASE_APP"])
  let bundle = try #require(Bundle(path: app))
  try #require(bundle.bundleIdentifier == "org.shedcraft.macos")
  try #require(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "0.2.0")
  try #require(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "3")
  let package = try #require(bundle.url(forResource: "Mega", withExtension: "mlmodelc"))
  let registry = try #require(bundle.url(forResource: "registry", withExtension: "json"))
  // Simulate an upgrade from a Mac with only the original six-part model cached.
  let choice = try await InstrumentModel.automatic(package: package) { @Sendable id in
    guard id == .demucs6 else { return nil }
    let manager = try ModelDownloadManager(registry: registry, id: id)
    return try manager.installed().map { (manager.model, $0) }
  }
  let model = try #require(choice)
  guard case .hybrid(_, let companion, _) = model, companion.id == ModelID.demucs6.rawValue else {
    Issue.record("Expected the bundled model paired with the cached six-part model")
    return
  }

  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let input = dir.appending(path: "input.wav")
  let source = URL(fileURLWithPath: try #require(env["SHED_RELEASE_AUDIO"]))
  try FileManager.default.copyItem(at: source.resolvingSymlinksInPath(), to: input)
  let track = try await Track.open(input)
  let s = Session(track, url: input, player: SilentTransport(), recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  s.undo.groupsByEvent = false
  do {
    s.undo.beginUndoGrouping()
    defer { s.undo.endUndoGrouping() }
    try await s.splitAutomatically(model, startedWith: s.p)
  }
  let layout = try #require(s.p.automaticParts)
  try #require(s.hasStems && !s.p.originalMix && layout.count >= 2)
  let end = s.length
  s.undo.beginUndoGrouping()
  s.edit { $0.splitAtPlayhead(end / 2) }
  s.undo.endUndoGrouping()
  try #require(s.p.sections.count == 2)
  let second = s.p.sections[1]
  s.practice(second.startFrame, second.endFrame)
  s.undo.beginUndoGrouping()
  s.edit {
    $0.moveSectionStart(id: second.id, to: end / 3)
    $0.renameSection(id: second.id, to: "Bridge")
  }
  s.undo.endUndoGrouping()
  try #require(s.p.a == end / 3 && s.p.sections.first?.endFrame == end / 3)
  s.undo.undo()
  try #require(s.p.a == second.startFrame && s.p.sections.last == second)
  s.undo.redo()
  try #require(s.p.loop && s.p.a == end / 3 && s.p.sections.last?.label == "Bridge")

  let copy = dir.appending(path: "Edited.shed")
  try track.save(s.p, to: copy, assets: s.assets)
  let reopened = try await Track.open(copy)
  try #require(reopened.project == s.p && reopened.project.automaticParts == layout)
  let json = try Data(contentsOf: copy.appending(path: "project.json"))
  try #require(try JSONDecoder().decode(Project.self, from: json).schemaVersion == Project.currentSchemaVersion)
  let audio = reopened.assets.mapValues { $0.pcm }
  try #require(audio.count == layout.count)
  let rendered = try Bounce.render(reopened.pcm, reopened.project, loop: true, audio: audio)
  var original = reopened.project
  original.originalMix = true
  let reference = try Bounce.render(reopened.pcm, original, loop: true)
  try #require(rendered.left.count == Int(end - end / 3))
  for channel in [\PCM.left, \PCM.right] {
    let delta = vDSP.subtract(rendered[keyPath: channel], reference[keyPath: channel])
    #expect(vDSP.maximumMagnitude(delta) < 1e-5)
  }
  print("RELEASE-LOOP", layout.count, "parts", rendered.left.count, "frames")
}
