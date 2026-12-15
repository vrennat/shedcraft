import Accelerate
import Foundation
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedApp
@testable import ShedAudio

private func note(_ hz: Double, level: Double, start: Int = 0, end: Int = 48000) -> PCM {
  var wave = [Float](repeating: 0, count: 48000)
  for i in start..<end {
    wave[i] = Float(level * cos(2 * .pi * hz * Double(i) / 8000))
  }
  return PCM(rate: 8000, left: wave, right: wave)
}

private func sum(_ parts: [PCM]) -> PCM {
  let mix = parts.reduce([Float](repeating: 0, count: 48000)) { vDSP.add($0, $1.left) }
  return PCM(rate: 8000, left: mix, right: mix)
}

@Test func adaptiveActivityAndOverlap() throws {
  let guitar = note(366, level: 0.4)
  let horns = note(274, level: 0.1, start: 36000)
  let nearSilence = note(632, level: 0.00001)
  let click = note(180, level: 0.3, end: 20)
  let synth = note(412, level: 0.015)
  let mix = sum([guitar, horns, synth])
  let raw: [StemKind: PCM] = [
    .guitar: guitar, .horns: horns, .strings: note(366, level: 0.25),
    .piano: nearSilence, .drums: click, .other: mix, .synth: synth,
  ]
  #expect(try InstrumentSelection.choose(raw, in: mix) == [.guitar, .horns])
  #expect(try InstrumentSelection.choose(raw, in: mix, isolating: .synth) == [.synth])
  #expect(try InstrumentSelection.choose(raw, in: mix, isolating: .piano).isEmpty)
  #expect(try InstrumentSelection.choose(raw, in: note(220, level: 0)).isEmpty)
  #expect(throws: Error.self) { try InstrumentSelection.choose([.bass: fixture()], in: mix) }
  let bleed = note(366, level: 0.016)
  #expect(try InstrumentSelection.choose([.bass: bleed, .guitar: guitar], in: guitar) == [.guitar])
  let quietBass = note(110, level: 0.016)
  #expect(try InstrumentSelection.choose([.bass: quietBass, .guitar: guitar],
                                         in: sum([quietBass, guitar])) == [.bass, .guitar])
  let softKeys = note(462, level: 0.028)
  #expect(try InstrumentSelection.choose([.piano: softKeys, .guitar: guitar],
                                         in: sum([softKeys, guitar])) == [.guitar, .piano])
  let synthBass = note(110, level: 0.24)
  let bass = note(110, level: 0.2)
  #expect(try InstrumentSelection.choose([.bass: bass, .synth: synthBass], in: bass) == [.bass])
  let stabs = sum([note(380, level: 0.3, end: 3800), note(380, level: 0.3, start: 24000, end: 27200)])
  #expect(try InstrumentSelection.choose([.strings: stabs, .guitar: guitar],
                                          in: sum([stabs, guitar])) == [.guitar, .strings])
  let bad = note(214, level: .infinity)
  #expect(throws: Error.self) { try InstrumentSelection.choose([.bass: bad], in: mix) }
}

private func closeTo(_ actual: PCM, _ expected: PCM) -> Bool {
  for channel in [\PCM.left, \PCM.right] {
    if vDSP.maximumMagnitude(vDSP.subtract(actual[keyPath: channel], expected[keyPath: channel])) > 1e-6 {
      return false
    }
  }
  return true
}

@Test func bowedBassOverlap() throws {
  let bass = note(82, level: 0.24), cello = note(227, level: 0.22)
  let duet = sum([bass, cello]), silence = note(82, level: 0)
  let parts = try MegaSeparator.resolveBowedBass([
    "bass": note(82, level: 0.08), "bowed_strings": duet, "double_bass": bass,
  ])
  let low = try #require(parts["bass"]), upper = try #require(parts["bowed_strings"])
  #expect(closeTo(low, bass))
  #expect(closeTo(upper, cello))
  for model in [SeparationModel.four, .six] {
    var raw: [StemKind: PCM] = [.bass: low, .strings: upper, .drums: silence]
    let providers = try InstrumentModel.combine(
      &raw, with: [.bass: duet, .drums: silence], model: model)
    #expect(providers[.bass] == nil)
    #expect(try closeTo(#require(raw[.bass]), bass))
    #expect(try InstrumentSelection.choose(raw, in: duet) == [.bass, .strings])
  }
  let single = try MegaSeparator.resolveBowedBass([
    "bass": silence, "bowed_strings": bass, "double_bass": bass,
  ])
  #expect(try closeTo(#require(single["bass"]), bass))
  #expect(try closeTo(#require(single["bowed_strings"]), silence))
  let unrelated = try MegaSeparator.resolveBowedBass([
    "bass": bass, "bowed_strings": cello, "double_bass": bass,
  ])
  #expect(try closeTo(#require(unrelated["bowed_strings"]), cello))
  #expect(try closeTo(#require(unrelated["bass"]), bass))
}

@Test func bowedUnequalLevels() throws {
  let silence = note(82, level: 0)
  for ratio in [0.15, 0.25, 0.5, 2.0, 4.0] {
    let bass = note(82, level: 0.24), cello = note(227, level: 0.24 * ratio)
    let duet = sum([bass, cello])
    let parts = try MegaSeparator.resolveBowedBass([
      "bass": silence, "bowed_strings": duet, "double_bass": bass,
    ])
    #expect(try closeTo(#require(parts["bass"]), bass))
    #expect(try closeTo(#require(parts["bowed_strings"]), cello))
    for model in SeparationModel.allCases {
      var companion = Dictionary(uniqueKeysWithValues: model.sources.map { ($0, silence) })
      companion[.bass] = duet
      var raw = companion
      raw[.bass] = bass
      raw[.strings] = cello
      let ids = try InstrumentModel.combine(&raw, with: companion, model: model)
      #expect(ids[.bass] == nil)
      #expect(try closeTo(#require(raw[.bass]), bass))
      #expect(try closeTo(#require(raw[.strings]), cello))
    }
  }
}

@Test func bowedIsolationNeedsSignalInOther() throws {
  let bass = note(82, level: 0.4), quiet = note(227, level: 0.02)
  let guitar = note(374, level: 0.2)
  let mix = sum([bass, guitar, quiet]), other = sum([quiet, guitar])
  let source = try AudioSourceRef(
    url: URL(fileURLWithPath: #filePath), hash: String(repeating: "b", count: 64),
    rate: mix.rate, frames: Int64(mix.left.count), tuning: 0)
  func isolate(_ estimate: PCM, from pcm: PCM) throws -> [StemAsset] {
    try InstrumentModel.assemble(
      [.strings: estimate], mix: pcm, source: source, isolating: .strings,
      context: mix, progress: { _ in })
  }
  #expect(try InstrumentSelection.choose([.strings: quiet], in: mix).isEmpty)
  let parts = try isolate(quiet, from: other)
  #expect(parts.map(\.track.kind) == [.strings, .other])
  #expect(closeTo(sum(parts.map(\.pcm)), other))
  #expect(closeTo(parts[1].pcm, guitar))
  #expect(throws: InstrumentError.self) { try isolate(quiet, from: guitar) }
  // Most of this note is already in Bass. A weak copy in Other isn't a new part.
  let bleed = note(82, level: 0.025)
  #expect(throws: InstrumentError.self) { try isolate(bleed, from: sum([bleed, guitar])) }
  #expect(throws: InstrumentError.self) { try isolate(note(227, level: 0.003), from: other) }
  #expect(throws: Error.self) { try isolate(quiet, from: fixture()) }
  let partial = note(227, level: 0.02, end: 32000)
  let phrase = try isolate(quiet, from: partial)
  #expect(vDSP.maximumMagnitude(phrase[0].pcm.left[32000...]) == 0)
  #expect(vDSP.maximumMagnitude(phrase[1].pcm.left[32000...]) == 0)
  let attenuated = note(227, level: 0.012)
  let lower = try isolate(quiet, from: attenuated)
  #expect(closeTo(lower[0].pcm, attenuated))
  #expect(closeTo(lower[1].pcm, note(227, level: 0)))
}

@Test func combineCompanionEstimates() throws {
  let drums = note(177, level: 0.2), bass = note(82, level: 0.2)
  let fixed: [StemKind: PCM] = [.drums: drums, .bass: bass]
  for model in [SeparationModel.four, .six] {
    var raw: [StemKind: PCM] = [
      .drums: note(177, level: 0.15), .bass: note(82, level: 0.15), .horns: note(455, level: 0.25),
    ]
    let ids = try InstrumentModel.combine(&raw, with: fixed, model: model)
    #expect(ids[.drums] == model.blendID(for: .drums) && ids[.bass] == model.blendID(for: .bass))
    #expect(try closeTo(#require(raw[.drums]), note(177, level: 0.185)))
    #expect(try closeTo(#require(raw[.bass]), note(82, level: 0.17)))
    #expect(try closeTo(#require(raw[.horns]), note(455, level: 0.25)))
    raw[.drums] = note(455, level: 0.2)
    raw[.bass] = note(82, level: 0.01)
    let fallback = try InstrumentModel.combine(&raw, with: fixed, model: model)
    #expect(fallback[.drums] == model.rawValue && fallback[.bass] == model.rawValue)
    #expect(try closeTo(#require(raw[.drums]), drums))
    #expect(try closeTo(#require(raw[.bass]), bass))
    raw[.bass] = note(82, level: -0.2)
    let phase = try InstrumentModel.combine(&raw, with: fixed, model: model)
    #expect(phase[.bass] == model.rawValue)
    #expect(try closeTo(#require(raw[.bass]), bass))
    raw[.drums] = fixture()
    #expect(throws: Error.self) { try InstrumentModel.combine(&raw, with: fixed, model: model) }
  }
}

@Test func chooseLocalCompanion() async throws {
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  func resolve(_ available: [ModelID], _ target: StemKind? = nil, bundled: Bool = true)
    async throws -> InstrumentModel?
  {
    try await InstrumentModel.automatic(package: bundled ? registry : nil, target: target) { id in
      guard available.contains(id) else { return nil }
      return (try Model.read(registry, id: id), Data())
    }
  }
  for id in [ModelID.roformer, .demucs, .demucs6] {
    let available: [ModelID] = id == .roformer ? [.demucs, .roformer] : [id, .demucs6]
    guard case .hybrid(_, let companion, _) = try await resolve(available) else {
      Issue.record("Expected a companion for \(id)")
      continue
    }
    #expect(companion.id == id.rawValue)
  }
  if case .mega = try await resolve([]) {} else { Issue.record("Need Mega offline") }
  if case .mega = try await resolve([.roformer], .horns) {} else { Issue.record("Need Mega for horns") }
  if case .archive = try await resolve([.roformer], .piano) {} else { Issue.record("Need Detailed") }
  if case .some = try await resolve([.demucs], bundled: false) { Issue.record("Basic lacks piano") }
}

@Test @MainActor func autoFirstUseAndOfflineFallback() async throws {
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let standard = try Model.read(registry, id: .demucs6)
  let package = registry.deletingLastPathComponent().appending(path: "Mega.mlmodelc")
  let local = InstrumentModel.mega(package)
  var calls = 0
  func fetch() -> (model: Model, archive: Data) {
    calls += 1
    return (standard, Data())
  }
  let first = try await Session.resolveSeparation(local, isolating: nil, standard: fetch)
  guard case .hybrid(let bundled, let companion, _) = first else {
    Issue.record("Fresh installs should pair the bundled model with Standard")
    return
  }
  #expect(bundled == package && companion.id == standard.id && calls == 1)
  _ = try await Session.resolveSeparation(first, isolating: nil, standard: fetch)
  _ = try await Session.resolveSeparation(local, isolating: .horns, standard: fetch)
  #expect(calls == 1)
  let offline = try await Session.resolveSeparation(local, isolating: nil) {
    throw URLError(.notConnectedToInternet)
  }
  guard case .mega = offline else {
    Issue.record("Expected offline separation")
    return
  }
  await #expect(throws: CancellationError.self) {
    try await Session.resolveSeparation(local, isolating: nil) { throw CancellationError() }
  }
  await #expect(throws: URLError.self) {
    try await Session.resolveSeparation(nil, isolating: nil) { throw URLError(.notConnectedToInternet) }
  }
}

@Test func automaticProvenance() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var project = try await makeProject(dir, fixture())
  let sha = project.primarySource.sha256
  func part(_ kind: StemKind, _ id: String) -> StemTrack {
    StemTrack(kind: kind, generator: id, source: sha, hash: sha)
  }
  let other = part(.other, StemTrack.residualID)
  for model in [SeparationModel.four, .six] {
    let id = try #require(model.blendID(for: .bass))
    project.stems = [part(.bass, id), other]
    project.automaticParts = [.bass, .other]
    try project.validate()
    let saved = try JSONEncoder().encode(project)
    let restored = try JSONDecoder().decode(Project.self, from: saved)
    try restored.validate()
    #expect(restored == project)
    project.automaticParts = nil
    project.stems = [part(.bass, id)]
    #expect(throws: Error.self) { try project.validate() }
    project.automaticParts = [.vocals, .other]
    project.stems = [part(.vocals, id), other]
    #expect(throws: Error.self) { try project.validate() }
    project.automaticParts = [.bass, .other]
    project.stems = [part(.bass, id + "_unknown"), other]
    #expect(throws: Error.self) { try project.validate() }
  }
}

private final class AutoTransport: Transport {
  var renderFailed = false
  var accepting = true
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    accepting && p.stems.allSatisfy { audio[$0.id] != nil }
  }
}

@Test @MainActor func automaticMixLifecycle() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "input.wav")
  let bass = note(82, level: 0.36), piano = note(440, level: 0.25)
  let horns = note(360, level: 0.2), quiet = note(720, level: 0.008)
  let mix = sum([bass, piano, horns, quiet])
  try mix.write(file)
  let track = try await Track.open(file)
  let transport = AutoTransport()
  let s = Session(track, url: file, player: transport, recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  s.undo.groupsByEvent = false
  func step(_ body: () throws -> Void) rethrows {
    s.undo.beginUndoGrouping()
    defer { s.undo.endUndoGrouping() }
    try body()
  }
  let start = s.p, source = start.primarySource
  #expect(s.canSeparateStems)
  let raw: [StemKind: PCM] = [.bass: bass, .piano: piano, .horns: horns, .synth: quiet]
  let parts = try InstrumentModel.assemble(raw, mix: track.pcm, source: source,
                                          progress: { _ in })
  #expect(parts.map(\.track.kind) == [.bass, .piano, .horns, .other])
  #expect(closeTo(sum(parts.map(\.pcm)), track.pcm))
  let upper = try #require(AnalysisActor.upperHarmony(parts, source: source))
  #expect(closeTo(upper, sum([piano, horns, quiet])))
  transport.accepting = false
  #expect(throws: Error.self) { try s.installAutomatic(parts, startedWith: start) }
  #expect(s.p == start && s.assets.isEmpty)
  transport.accepting = true
  try step { try s.installAutomatic(parts, startedWith: start) }
  #expect(s.p.automaticParts == [.bass, .other, .piano, .horns])
  #expect(s.hasStems && !s.p.originalMix)
  let initial = s.p
  let fewer = try InstrumentModel.assemble([.bass: bass], mix: track.pcm, source: source,
                                            progress: { _ in })
  step { s.change(.horns) { $0.gainDB = -7 } }
  #expect(throws: InstrumentError.self) { try step { try s.installAutomatic(fewer, startedWith: initial) } }
  #expect(s.p.stems.last?.gainDB == -7)
  let adjusted = s.p
  #expect(throws: InstrumentError.self) {
    try step { try s.installAutomatic(fewer, startedWith: adjusted) }
  }
  #expect(s.p == adjusted)
  s.undo.undo()
  step {
    s.edit {
      $0.practice = PracticeConfig()
      $0.practice?.target = .horns
    }
  }
  #expect(throws: InstrumentError.self) { try step { try s.installAutomatic(fewer, startedWith: initial) } }
  #expect(s.p.practice?.target == .horns)
  let practicing = s.p
  #expect(throws: InstrumentError.self) {
    try step { try s.installAutomatic(fewer, startedWith: practicing) }
  }
  #expect(s.p == practicing)
  s.undo.undo()
  step { s.edit { $0.noteParts[.horns] = [PitchNote(key: 67, start: 0, end: 1000)] } }
  let scored = s.p
  #expect(throws: InstrumentError.self) {
    try step { try s.installAutomatic(fewer, startedWith: scored) }
  }
  #expect(s.p == scored)
  s.undo.undo()
  var broken = initial
  broken.stems.removeLast()
  #expect(throws: Error.self) { try broken.validate() }
  broken = initial
  broken.automaticParts = nil
  #expect(throws: Error.self) { try broken.validate() }
  let custom = try StemAsset(bass, kind: .bass, generator: "external", source: source, external: source)
  try step { try s.installExternal(custom) }
  #expect(throws: InstrumentError.self) { try s.installAutomatic(parts, startedWith: initial) }
  #expect(throws: InstrumentError.self) { try s.installAutomatic(parts, startedWith: s.p) }
  #expect(!s.canSeparateStems)
  s.separate()
  #expect(s.job == nil)
  let before = s.p
  let other = try #require(parts.last?.pcm)
  let pair = try InstrumentModel.assemble([.synth: quiet], mix: other, source: source,
                                        isolating: .synth, progress: { _ in })
  #expect(closeTo(sum(pair.map(\.pcm)), other))
  step { s.change(.horns) { $0.isSoloed = true } }
  #expect(throws: InstrumentError.self) { try s.installAutomatic(pair, startedWith: before, isolating: .synth) }
  s.undo.undo()
  step {
    s.change(.bass) { $0.gainDB = -7 }
    s.edit { $0.changeBand(1, stem: .horns) { $0.gain = 4 } }
  }
  let edited = s.p
  try step { try s.installAutomatic(pair, startedWith: before, isolating: .synth) }
  #expect(s.p.stems.first == edited.stems.first && s.p.stems.first?.id == custom.track.id)
  #expect(s.p[equalizer: .horns].bands[1].gain == 4)
  #expect(s.p.stems.filter(\.isSoloed).map(\.kind) == [.synth])
  let isolated = s.p
  s.undo.undo()
  #expect(s.p == edited && s.hasStems)
  s.undo.redo()
  #expect(s.p == isolated && s.hasStems)
  let package = dir.appending(path: "copy.shed")
  try track.save(isolated, to: package, assets: s.assets)
  let opened = try await Track.open(package)
  #expect(opened.project == isolated && opened.assets.count == 5)
  step { s.edit { $0.loop = true } }
  s.alternate(.bass)
  #expect(s.alternating == .bass)
  step { s.isolate(.synth) }
  #expect(s.alternating == nil)
  let fixed = try SeparationModel.four.sources.map {
    try StemAsset(track.pcm, kind: $0, generator: SeparationModel.four.rawValue, source: source)
  }
  try step { try s.installLegacy(fixed, model: .four) }
  #expect(s.canSeparateStems && s.p.automaticParts == nil)
  let oldData = try JSONEncoder().encode(s.p)
  #expect(!String(decoding: oldData, as: UTF8.self).contains("automaticParts"))
  let legacy = try JSONDecoder().decode(Project.self, from: oldData)
  try legacy.validate()
  #expect(legacy == s.p)
  s.undo.undo()
  #expect(s.p.stems == isolated.stems && s.hasStems)
}

@Test @MainActor func legacyMixToAuto() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let input = dir.appending(path: "song.wav")
  let bass = note(87, level: 0.2), horns = note(445, level: 0.3)
  try sum([bass, horns]).write(input)
  let track = try await Track.open(input)
  let source = track.project.primarySource
  for model in SeparationModel.allCases {
    var legacy = track.project
    legacy.separationModel = model
    let stems = try model.slots.map { kind in
      let audio = kind == .bass ? bass : kind == .other ? horns : note(100, level: 0)
      return try StemAsset(audio, kind: kind, generator: model.rawValue, source: source)
    }
    legacy.stems = stems.map(\.track)
    legacy.stems[1].gainDB = -3
    let file = dir.appending(path: model.rawValue + ".shed")
    try track.save(legacy, to: file, assets: Dictionary(uniqueKeysWithValues: stems.map { ($0.track.id, $0) }))
    let old = try await Track.open(file)
    let session = Session(old, url: file, player: SilentTransport(), recovery: RecoverySnapshot(in: dir))
    defer { session.close() }
    #expect(session.p == legacy && session.hasStems)
    let result = try InstrumentModel.assemble([.bass: bass, .horns: horns], mix: track.pcm,
                                              source: source, progress: { _ in })
    session.undo.groupsByEvent = false
    session.undo.beginUndoGrouping()
    try session.installAutomatic(result, startedWith: legacy)
    session.undo.endUndoGrouping()
    #expect(session.p.automaticParts == [.bass, .other, .horns])
    #expect(session.p.stems.first?.gainDB == -3)
    let copy = dir.appending(path: model.rawValue + "-auto.shed")
    try track.save(session.p, to: copy, assets: session.assets)
    let reopened = try await Track.open(copy)
    #expect(reopened.project == session.p && reopened.assets.count == 3)
    session.undo.undo()
    #expect(session.p == legacy && session.hasStems)
  }
}

#if SHED_PREVIEW
@Test @MainActor func previewPreservesOriginalProject() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "source.wav")
  try fixture().write(file)
  let track = try await Track.open(file)
  let original = dir.appending(path: "Original.shed")
  try track.save(track.project, to: original, assets: [:])
  let opened = try await Track.open(original)
  let s = Session(opened, url: original, player: SilentTransport(), recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  #expect(s.location == nil)
  #expect(RecoverySnapshot.folder.lastPathComponent == "Recovery (Auto preview)")
  #expect(Library.standard().folder.lastPathComponent == "Library (Auto preview)")
  s.edit { $0.bpm = 112 }
  #expect(s.dirty)
  let copy = dir.appending(path: "Copy.shed")
  try s.write(to: copy, copy: false)
  #expect(s.location == copy && s.p.id != opened.project.id)
  let reopened = try await Track.open(original)
  #expect(opened.project == reopened.project)
  #expect(try await Track.open(copy).project.bpm == 112)
}
#endif
