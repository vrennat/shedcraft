import Foundation
import ShedCore
import ShedDSP
import Testing

@testable import ShedApp
@testable import ShedAudio

/// Each stem plays a tone of its own, so a level at that frequency is that stem's.
private let tones: [StemKind: Double] = [.drums: 150, .bass: 600, .vocals: 2400, .other: 9600,
  .guitar: 1200, .piano: 4800, .horns: 300, .strings: 900, .organ: 1800, .synth: 3600]

private func tone(_ hz: Double, count: Int) -> [Float] {
  (0..<count).map { Float(0.08 * sin(2 * .pi * hz * Double($0) / 48000)) }
}

/// Level in decibels at `hz`, over the middle second.
private func level(_ x: [Float], _ hz: Double) -> Double {
  let span = x[48000..<96000]
  var re = 0.0
  var im = 0.0
  for (i, v) in span.enumerated() {
    let w = 2 * .pi * hz * Double(i) / 48000
    re += Double(v) * cos(w)
    im += Double(v) * sin(w)
  }
  return 20 * log10(2 * hypot(re, im) / Double(span.count))
}

private struct StemSong {
  let pcm: PCM
  var project: Project
  let audio: StemAudio
  let assets: [UUID: StemAsset]
}

private func allStems(_ dir: URL) async throws -> StemSong {
  let count = 48000 * 3
  let parts = StemKind.allCases.map { tone(tones[$0]!, count: count) }
  let sum = (0..<count).map { i in parts.reduce(0) { $0 + $1[i] } }
  let pcm = PCM(rate: 48000, left: sum, right: sum)
  var p = try await makeProject(dir, pcm)
  p.automaticParts = StemKind.allCases
  var audio = StemAudio()
  var assets = [UUID: StemAsset]()
  for kind in StemKind.allCases {
    let part = PCM(rate: 48000, left: parts[kind.slot], right: parts[kind.slot])
    let generator = kind == .other ? StemTrack.residualID : StemTrack.megaID
    let asset = try StemAsset(part, kind: kind, generator: generator, source: p.primarySource)
    p.stems.append(asset.track)
    audio[asset.track.id] = part
    assets[asset.track.id] = asset
  }
  p.originalMix = false
  try p.validate()
  return StemSong(pcm: pcm, project: p, audio: audio, assets: assets)
}

private func render(_ song: StemSong, _ p: Project) throws -> [Float] {
  try Bounce.render(song.pcm, p, loop: false, audio: song.audio).left
}

@Suite(.serialized) struct StemEqualizerTests {
  @Test func aStemEqualizerChangesOnlyThatStem() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = try await allStems(dir)
    var shaped = song.project
    shaped.changeBand(2, stem: .bass) {
      $0.frequency = 600
      $0.gain = -12
    }
    try shaped.validate()
    #expect(shaped.bands == song.project.bands)
    let before = try render(song, song.project)
    let after = try render(song, shaped)
    #expect(abs(level(after, 600) - level(before, 600) + 12) < 0.3)
    for kind in StemKind.allCases where kind != .bass {
      #expect(abs(level(after, tones[kind]!) - level(before, tones[kind]!)) < 0.01)
      // Alone, every other stem is untouched to the bit.
      var a = song.project
      var b = shaped
      a.stems[kind.slot].isSoloed = true
      b.stems[kind.slot].isSoloed = true
      #expect(try render(song, a) == render(song, b))
    }
    var piano = song.project
    piano.changeBand(3, stem: .piano) {
      $0.frequency = 4800
      $0.gain = -6
    }
    let filtered = try render(song, piano)
    #expect(abs(level(filtered, 4800) - level(before, 4800) + 6) < 0.3)
    #expect(abs(level(filtered, 1200) - level(before, 1200)) < 0.01)
    var synth = song.project
    synth.changeBand(3, stem: .synth) {
      $0.frequency = 3600
      $0.gain = -9
    }
    let highSlot = try render(song, synth)
    #expect(abs(level(highSlot, 3600) - level(before, 3600) + 9) < 0.3)
    #expect(abs(level(highSlot, 4800) - level(before, 4800)) < 0.01)
    // The original recording hears only the whole mix's equalizer.
    var original = song.project
    original.originalMix = true
    shaped.originalMix = true
    #expect(try render(song, shaped) == song.pcm.left)
    original.changeBand(2) { $0.gain = 6 }
    shaped.changeBand(2) { $0.gain = 6 }
    #expect(try render(song, shaped) == render(song, original))
  }

  @Test func flatStemEqualizersLeaveTheMixUntouched() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = try await allStems(dir)
    var p = song.project
    p.changeBand(1) { $0.gain = -4 }
    let reference = try render(song, p)
    var bypassed = Equalization()
    bypassed.changeBand(0) { $0.gain = 9 }
    bypassed.addBand(.lowCut, frequency: 300, gain: 0)
    bypassed.bypassed = true
    var silent = Equalization()
    silent.addBand(.notch, frequency: 600, gain: 0)
    silent.changeBand(5) { $0.isEnabled = false }
    silent.changeBand(1) { $0.frequency = 4000 }
    for flat in [Equalization(), bypassed, silent] {
      var q = p
      for i in q.stems.indices { q.stems[i].equalizer = flat }
      try q.validate()
      #expect(try render(song, q) == reference)
    }
    #expect(!bypassed.applied.contains { $0.gain != 0 } && bypassed.shapesSound)
    #expect(!silent.shapesSound)
  }

  @Test func onlyAStemEqualizerThatWasSetIsSaved() throws {
    let source = try AudioSourceRef(
      url: URL(fileURLWithPath: #filePath), hash: String(repeating: "a", count: 64),
      rate: 48000, frames: 480_000, tuning: 0)
    var p = Project(source)
    p.stems = [StemTrack(kind: .vocals, generator: "fixture", source: source.sha256, hash: source.sha256)]
    let plain = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
    #expect(!plain.contains("\"equalizer\""))
    #expect(try JSONDecoder().decode(Project.self, from: Data(plain.utf8)) == p)
    p.changeBand(0, stem: .vocals) { $0.gain = 3 }
    #expect(p.stems[0].equalizer?.bands[0].gain == 3 && p.isEqualizerFlat())
    p.changeBand(0, stem: .vocals) { $0.gain = 0 }
    #expect(p.stems[0].equalizer == nil)
    // A stem that is not there has nothing to keep.
    p.changeBand(0, stem: .bass) { $0.gain = 3 }
    #expect(p[equalizer: .bass] == Equalization())
    p[equalizer: .vocals].bands[0] = EQBand(slot: 0, frequency: 5)
    #expect(throws: Error.self) { try p.validate() }
  }

  @Test func theSpectrumFollowsTheEditedStem() throws {
    let count = 48000
    let graph = try #require(
      shedCreate(48000, tone(440, count: count), tone(440, count: count), Int64(count)))
    defer { shedDestroy(graph) }
    var settings = ShedSettings()
    settings.speed = 1
    settings.bpm = 120
    withUnsafeMutableBytes(of: &settings.voices) { raw in
      let voices = raw.bindMemory(to: ShedVoice.self)
      for kind in StemKind.allCases {
        let part = tone(tones[kind]!, count: count)
        #expect(shedStage(graph, Int32(kind.slot), part, part, Int64(count)))
        voices[kind.slot] = ShedVoice(pitch: 0, gain: 1, offset: 0)
      }
    }
    func spectrum(_ source: Int32, mask: Int32) -> (Int32, [Float]) {
      settings.mask = mask
      #expect(shedSend(graph, settings, 0, 1))
      shedScopeSource(graph, source)
      var l = [Float](repeating: 0, count: 8192)
      var r = l
      shedRender(graph, &l, &r, 8192)
      var scope = [Float](repeating: 0, count: Int(ShedScopeSize))
      let shown = shedScope(graph, &scope, Int32(scope.count))
      return (shown, Analyzer().decibels(scope, rate: 48000))
    }
    func loudest(_ db: [Float]) -> Double {
      let column = db.indices.max { db[$0] < db[$1] }!
      return Analyzer.frequency(column: Double(column) + 0.5)
    }
    let (shown, bass) = spectrum(2, mask: 15)
    #expect(shown == 2 && abs(loudest(bass) / 600 - 1) < 0.1)
    // The bass tone is the only one there.
    let other = Int(Double(Analyzer.columns) * log(9600 / 20) / log(1000))
    #expect(bass[other] < bass.max()! - 40)
    let (output, mixed) = spectrum(0, mask: 15)
    #expect(output == 0 && mixed[other] > mixed.max()! - 20)
    let (last, piano) = spectrum(6, mask: 63)
    #expect(last == 6 && abs(loudest(piano) / 4800 - 1) < 0.1)
    let (slot, synth) = spectrum(10, mask: 1023)
    #expect(slot == 10 && abs(loudest(synth) / 3600 - 1) < 0.1)
    // While the original plays there is no stem to show.
    let (original, heard) = spectrum(2, mask: 0)
    #expect(original == 0 && abs(loudest(heard) / 440 - 1) < 0.1)
  }

  @Test @MainActor func stemEqualizersAreUndoneSavedAndReopened() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = try await allStems(dir)
    let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
    let file = dir.appending(path: "test.wav")
    let session = Session(
      try await Track.open(file, library: shelf.library), url: file, player: QuietPlayer(),
      recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: shelf)
    session.undo.groupsByEvent = false
    func step(_ change: () -> Void) {
      session.undo.beginUndoGrouping()
      change()
      session.undo.endUndoGrouping()
    }
    for (id, asset) in song.assets { session.assets[id] = asset }
    step {
      session.edit {
        $0.automaticParts = song.project.automaticParts
        $0.stems = song.project.stems
        $0.originalMix = true
      }
    }
    session.editEQ(of: .synth)
    #expect(session.eqOpen && session.eqTarget == .synth)
    step { session.equalize { $0.changeBand(3) { $0.gain = -6 } } }
    step { session.equalize { $0.bypassed = true } }
    #expect(session.p[equalizer: .synth].bands[3].gain == -6 && session.p[equalizer: .synth].bypassed)
    #expect(session.p.isEqualizerFlat() && !session.p.equalizerBypassed && !session.p.originalMix)
    session.undo.undo()
    #expect(!session.p[equalizer: .synth].bypassed)
    session.undo.undo()
    #expect(session.p.stems[StemKind.synth.slot].equalizer == nil && session.p.originalMix)
    session.undo.redo()
    session.undo.redo()
    let kept = session.p
    #expect(kept[equalizer: .synth].bypassed && kept[equalizer: .synth].bands[3].gain == -6)

    await session.rememberNow()
    session.close()
    await shelf.settled()
    let reopened = try await Track.open(file, library: shelf.library)
    #expect(reopened.project.stems.map(\.equalizer) == kept.stems.map(\.equalizer))

    let root = dir.appending(path: "Song.shed")
    try PackageStore.save(kept, to: root)
    #expect(try await Track.open(root).project.stems == kept.stems)
  }
}

private final class QuietPlayer: Transport {
  var renderFailed = false
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    true
  }
}
