import Foundation
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedApp
@testable import ShedAudio

// Fixed layouts still occur in saved projects. Build those fixtures here
// without exposing a fixed-model separation command in the application.
extension Session {
  func installLegacy(_ parts: [StemAsset], model: SeparationModel) throws {
    guard parts.map(\.track.kind) == model.sources,
      parts.allSatisfy({ $0.track.generatorID == model.rawValue && $0.track.external == nil })
    else { throw CocoaError(.fileReadCorruptFile) }
    var next = p
    next.automaticParts = nil
    next.separationModel = model
    next.stems = []
    try commitMix(next, adding: parts)
  }
}

private final class MixerTransport: Transport {
  var renderFailed = false
  var accept = true
  var target: StemKind?
  var start: Int64 = -1
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32,
            alternating: StemKind?) -> Bool {
    guard send(p, audio: audio, tone: tone, frame: frame, playing: playing) else { return false }
    target = alternating
    start = frame
    return true
  }
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    accept && p.stems.allSatisfy { audio[$0.id] != nil }
  }
}

@Test @MainActor func alternatingPracticeControls() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "source.wav")
  try fixture(1).write(file)
  let track = try await Track.open(file)
  let transport = MixerTransport()
  let s = Session(track, url: file, player: transport, recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  let model = SeparationModel.six
  let stems = try model.sources.map {
    try StemAsset(track.pcm, kind: $0, generator: model.rawValue, source: track.project.primarySource)
  }
  try s.installLegacy(stems, model: model)
  s.alternate(.bass)
  #expect(s.alternating == nil)
  s.select(3000, 36000)
  s.undo.removeAllActions()
  let before = s.p
  transport.accept = false
  s.alternate(.bass)
  #expect(s.alternating == nil && !s.playbackFailure.isEmpty)
  transport.accept = true
  s.alternate(.piano)
  #expect(transport.start == 3000 && transport.target == .piano && s.playbackFailure.isEmpty)
  #expect(s.p == before && !s.undo.canUndo)
  s.change(.piano) { $0.gainDB = -3 }
  #expect(transport.target == .piano)
  s.perform(.muteBass)
  #expect(s.alternating == nil && transport.target == nil)
  s.alternate(.bass)
  s.perform(.loop)
  #expect(s.alternating == nil && transport.target == nil)
  s.perform(.loop)
  s.alternate(.piano)
  s.edit { $0.originalMix = true }
  #expect(s.alternating == nil && !s.canAlternate)
}

@Test func separatorRegistry() throws {
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Models/registry.json")
  for variant in SeparationModel.allCases {
    let model = try Model.read(registry, id: variant.modelID)
    #expect(model.id == variant.rawValue)
    #expect(HTTPS.allowed(model.url))
    if variant == .detailed {
      #expect(throws: DownloadError.self) { try RoFormer(model: model, archive: Data()) }
    } else {
      #expect(throws: DownloadError.self) { try Demucs(model: model, archive: Data()) }
    }
  }
  let six = try Model.read(registry, id: .demucs6)
  #expect(six.sizeBytes == 66_097_287 && six.url.lastPathComponent == "HTDemucs6.mlpackage.zip")
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let bad = dir.appending(path: "registry.json")
  let json = try String(contentsOf: registry, encoding: .utf8)
  try json.replacingOccurrences(of: "/download/", with: "/download/../../wrong/")
    .write(to: bad, atomically: true, encoding: .utf8)
  #expect(throws: Error.self) { try Model.read(bad, id: .demucs6) }
  #expect(six.url.deletingLastPathComponent().lastPathComponent == "models-htdemucs-6s-v1")
  #expect(six.sha256 == "81f74eda978a5f586a81c5945b4b5b7bee96496df8b4f0c071a704f1ebe65b05")
  #expect(HTTPS.allowed(URL(string: "https://release-assets.githubusercontent.com/file")))
  #expect(!HTTPS.allowed(URL(string: "https://release-assets.githubusercontent.com.example.org/file")))
}

@Test @MainActor func switchStemSets() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "source.wav")
  try fixture(0.25).write(file)
  let track = try await Track.open(file)
  let source = track.project.primarySource
  let transport = MixerTransport()
  let s = Session(
    track, url: file, player: transport, recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  defer { s.close() }
  s.undo.groupsByEvent = false
  func step(_ work: () throws -> Void) rethrows {
    s.undo.beginUndoGrouping()
    defer { s.undo.endUndoGrouping() }
    try work()
  }
  func generated(_ model: SeparationModel) throws -> [StemAsset] {
    try model.sources.map {
      try StemAsset(track.pcm, kind: $0, generator: model.rawValue, source: source)
    }
  }
  s.refreshRollSources()
  #expect(s.p.separationModel == .six)
  try step { try s.installLegacy(generated(.four), model: .four) }
  #expect(s.hasStems && !s.p.originalMix && s.audio.count == 4)
  step {
    s.change(.bass) {
      $0.gainDB = -4
      $0.alignmentOffsetFrames = 50
    }
    s.edit { $0.changeBand(2, stem: .bass) { $0.gain = 5 } }
  }
  let original = s.p
  let six = try generated(.six)
  #expect(throws: Error.self) { try s.installLegacy(Array(six.dropLast()), model: .six) }
  transport.accept = false
  #expect(throws: Error.self) { try s.installLegacy(six, model: .six) }
  #expect(s.p == original && s.assets.count == 4)
  transport.accept = true
  try step { try s.installLegacy(six, model: .six) }
  #expect(s.p.stems.map(\.kind) == SeparationModel.six.slots && s.audio.count == 6)
  #expect(s.p.stems[1].gainDB == -4 && s.p[equalizer: .bass].bands[2].gain == 5)
  #expect(s.p.stems[1].alignmentOffsetFrames == 0)
  step { s.edit { $0.originalMix = true } }
  transport.accept = false
  step { s.perform(.soloGuitar) }
  #expect(s.p.originalMix && !s.p.stems[4].isSoloed)
  transport.accept = true
  step { s.edit { $0.originalMix = false } }
  #expect(s.rollSources.count == 7)
  s.rollShown = [.piano, .guitar]
  #expect(s.rollLayers.map(\.kind) == [.guitar, .piano])
  // The same time and key can belong to two parts. Edit only the selected one.
  s.rollVisible = true
  let guitar = try #require(s.rollLayers.first { $0.kind == .guitar })
  let keys = try #require(s.rollLayers.first { $0.kind == .piano })
  for input in [guitar, keys] {
    s.rollCache.entries[input]?.notes = []
    step { s.addNote(key: 60, at: 0, to: input) }
  }
  let selected = try #require(s.noteSelection)
  let higher = PitchNote(key: 72, start: selected.note.start, end: selected.note.end)
  step { s.replaceNote(selected, with: higher) }
  #expect(s.p.noteParts[.guitar] == [selected.note])
  #expect(s.p.noteParts[.piano] == [higher])
  s.undo.undo()
  #expect(s.currentNotes == [selected.note, selected.note])
  s.undo.redo()
  s.notationVisible = true
  s.toggleRollPart(.guitar)
  #expect(s.currentNotes == [higher])
  s.toggleRollPart(.guitar)
  #expect(s.currentNotes.map(\.key).sorted() == [60, 72])
  #expect(Action.solos.count == 6 && Action.mutes.count == 6)
  step {
    s.perform(Action.solos[4])
    s.perform(Action.mutes[5])
  }
  #expect(s.p.stems[4].isSoloed && s.p.stems[5].isMuted)
  #expect(s.p.settings().voices.4.gain == 1 && s.p.settings().voices.5.gain == 0)
  var invalid = s.p
  invalid.separationModel = .four
  #expect(throws: Error.self) { try invalid.validate() }
  let external = try StemAsset(
    track.pcm, kind: .guitar, generator: "external", source: source, external: source)
  try step { try s.installExternal(external) }
  #expect(s.p.stems[4].id == external.track.id && s.p.stems.count == 6)
  step {
    s.edit {
      $0.practice = PracticeConfig()
      $0.practice?.target = .piano
    }
  }
  s.editEQ(of: .piano)
  let saved = s.p
  let root = dir.appending(path: "Six.shed")
  try track.save(saved, to: root, assets: s.assets)
  let reopened = try await Track.open(root)
  #expect(reopened.project == saved && reopened.assets.count == 6)
  #expect(reopened.project.settings().targetStem == 6)
  let detailed = try generated(.detailed)
  #expect(SeparationModel.detailed.sources == [.bass, .drums, .other, .vocals, .guitar, .piano])
  #expect(throws: Error.self) { try s.installLegacy(six, model: .detailed) }
  try step { try s.installLegacy(detailed, model: .detailed) }
  #expect(s.p.separationModel == .detailed)
  #expect(s.p.stems.map(\.kind) == SeparationModel.detailed.slots)
  #expect(s.p.stems[0].id == detailed[1].track.id && s.p.stems[1].id == detailed[0].track.id)
  #expect(s.p.stems[4].isSoloed && s.p.stems[5].isMuted)
  #expect(s.p.noteParts == saved.noteParts && s.p.practice?.target == .piano)
  let detailedFile = dir.appending(path: "Detailed.shed")
  try track.save(s.p, to: detailedFile, assets: s.assets)
  let detailCopy = try await Track.open(detailedFile)
  #expect(detailCopy.project == s.p && detailCopy.assets.count == 6)
  s.undo.undo()
  #expect(s.p == saved)
  try step { try s.installLegacy(generated(.four), model: .four) }
  #expect(s.p.stems.map(\.kind) == SeparationModel.four.slots && s.audio.count == 4)
  #expect(s.p.practice?.target == nil && s.eqStem == nil && s.p.separationModel == .four)
  #expect(s.p.noteParts == saved.noteParts && s.currentNotes.isEmpty)
  #expect(s.rollShown == [nil] && s.rollCache.entries.count == 5)
  s.undo.undo()
  #expect(s.p.stems == saved.stems && s.p.separationModel == .six && s.hasStems)
  s.rollShown = [.guitar, .piano]
  #expect(s.currentNotes.map(\.key).sorted() == [60, 72])
  #expect(s.undo.canRedo)
  s.edit { $0.practice?.target = .guitar }
  #expect(s.undo.canRedo)
  s.undo.redo()
  #expect(s.p.separationModel == .four)
  #expect(s.p.practice?.target == nil)
  #expect(s.hasStems)
  transport.accept = false
  s.undo.undo()
  #expect(s.undo.canRedo)
  #expect(!s.playbackFailure.isEmpty)
  transport.accept = true
  s.undo.redo()
  #expect(s.hasStems && s.p.separationModel == .four)
}
