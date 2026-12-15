import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedApp

// Independent note lists, with a bass voice, overtones and an amplitude envelope.
private typealias Voicing = (name: String, notes: [Int])
private let c: Voicing = ("C", [36, 60, 64, 67])
private let f: Voicing = ("F", [41, 60, 65, 69])
private let g: Voicing = ("G", [43, 59, 62, 67])
private let am: Voicing = ("Am", [45, 60, 64, 69])
private let rest: Voicing = ("N.C.", [])

private func render(_ sequence: [Voicing], lengths: [Int], rate: Double, cents: Double) -> PCM {
  var left = [Float]()
  for (chord, length) in zip(sequence, lengths) {
    var samples = [Float](repeating: 0, count: length)
    for (v, note) in chord.notes.enumerated() {
      let hz = 440 * exp2((Double(note - 69) + cents / 100) / 12)
      for i in samples.indices {
        let t = Double(i) / rate
        let phase = 2 * Double.pi * hz * t + Double(v)
        let env = min(1, t * 100) * exp(-1.5 * t) * (v == 0 ? 0.1 : 0.12)
        let tone = sin(phase) + 0.24 * sin(2 * phase) + 0.13 * sin(3 * phase)
        samples[i] += Float(env * tone)
      }
    }
    left += samples
  }
  return PCM(rate: rate, left: left, right: left.map { -$0 })
}

struct HarmonyTests {
  @Test func syntheticWCSR() async throws {
    let fm: Voicing = ("Fm", [41, 60, 65, 68])
    let db: Voicing = ("Db", [37, 61, 65, 68])
    let ab: Voicing = ("Ab", [44, 60, 63, 68])
    let eb: Voicing = ("Eb", [39, 58, 63, 67])
    let songs: [[Voicing]] = [
      [c, c, f, g, am, f, g, c, c, rest],
      [fm, fm, db, ab, eb, fm, eb, fm, rest],
      [
        ("Cmaj7", [36, 60, 64, 67, 71]), ("Dm7", [38, 60, 62, 65, 69]),
        ("G7", [43, 59, 62, 65, 67]),
        c, ("Fm7", [41, 60, 63, 65, 68]), ("Bm7b5", [47, 59, 62, 65, 69]), c,
      ],
      [
        rest, ("Dsus4", [38, 62, 67, 69]), ("D", [38, 62, 66, 69]), ("Dsus2", [38, 62, 64, 69]),
        ("Bdim", [47, 59, 62, 65]), c, rest,
      ],
      [("C/E", [40, 60, 64, 67]), f, ("G/B", [47, 59, 62, 67]), c, am, f, g, c],
    ]
    var scores = [Double]()
    var total = 0.0
    var correct = 0.0
    for (i, song) in songs.enumerated() {
      let rate = [44100.0, 48000, 22050, 32000, 48000][i]
      let cents = [0.0, 43, -39, 17, -27][i]
      let lengths = song.indices.map { Int(rate * [0.50, 0.36, 0.46, 0.56][$0 % 4]) }
      let pcm = render(song, lengths: lengths, rate: rate, cents: cents)
      let dir = try temporary()
      defer { try? FileManager.default.removeItem(at: dir) }
      var p = try await makeProject(dir, pcm)
      #expect(abs(p.primarySource.detectedTuningCents - cents) < 3)
      let frames = lengths.dropLast().reduce([Int64(0)]) { $0 + [$0.last! + Int64($1)] }
      let bars = frames.indices.filter { $0 % 4 == 0 }.map { frames[$0] }
      p.beatGrid = try BeatGrid.detected(
        frames, downbeats: bars, generator: "test", source: p.primarySource)
      p.semitones = -2
      p.speedRatio = 0.5
      p.snap = true
      let chart = try await AnalysisActor().analyze(pcm, project: p) { _ in }
      #expect(chart.chords.map(\.startFrame) == frames)
      #expect(chart.chords.last?.endFrame == p.primarySource.frameCount)
      if i < 2 {
        #expect(chart.keys.first?.tonicPitchClass == (i == 0 ? 0 : 5))
        #expect(chart.keys.first?.isMinor == (i == 1))
      }
      let labels = chart.chords.map { $0.label(.concert, key: nil, semitones: 0) }
      var hit = 0
      for k in song.indices where labels[k] == song[k].name { hit += lengths[k] }
      let score = Double(hit) / Double(pcm.left.count)
      scores.append(score)
      total += Double(pcm.left.count) / rate
      correct += Double(hit) / rate
      print("Synthetic", i, "WCSR", score, labels, "expected", song.map(\.name))
    }
    let mean = scores.reduce(0, +) / Double(scores.count)
    let sd = sqrt(scores.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(scores.count - 1))
    print(
      "Synthetic WCSR", correct / total, correct, "of", total, "seconds, n", scores.count, "mean",
      mean, "SD", sd)
    #expect(correct / total > 0.9)
  }

  @Test func sectionsAndSilence() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = Array(repeating: c, count: 16)
    let b = Array(repeating: ("Db", [37, 61, 65, 68]), count: 16)
    let d = Array(repeating: g, count: 16)
    let sequence = a + b + a + d
    let pcm = render(
      sequence, lengths: Array(repeating: 4000, count: sequence.count), rate: 16000, cents: 0)
    var p = try await makeProject(dir, pcm)
    p.bpm = 240
    let actor = AnalysisActor()
    let chart = try await actor.analyze(pcm, project: p) { _ in }
    #expect(chart.sections.map(\.label) == ["Chorus", "Interlude", "Chorus", "Outro"])
    #expect(chart.sections.map(\.startFrame) == [0, 64000, 128000, 192000])
    #expect(chart.sections.map(\.endFrame) == [64000, 128000, 192000, 256000])
    try chart.applying(to: p).validate()
    let silent = [Float](repeating: 0, count: pcm.left.count)
    let quiet = try await actor.analyze(
      PCM(rate: pcm.rate, left: silent, right: silent), project: p
    ) { _ in }
    #expect(quiet.chords.allSatisfy { $0.rootPitchClass == nil })
    #expect(quiet.keys.isEmpty && quiet.sections.count == 1)
    #expect(
      quiet.sections.first?.startFrame == 0
        && quiet.sections.last?.endFrame == p.primarySource.frameCount)
  }
}

extension HarmonyTests {
  @Test func preserveFrameEditsAndLoopability() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let samples = [Float](repeating: 0, count: 8 * 48000)
    let pcm = PCM(rate: 48000, left: samples, right: samples)
    var p = try await makeProject(dir, pcm)
    var chord = ChordEvent(startFrame: 6000, endFrame: 30000, rootPitchClass: 5, quality: "m7")
    chord.isUserEdited = true
    p.chords = [chord]
    let actor = AnalysisActor()
    let chart = try await actor.analyze(pcm, project: p) { _ in }
    let merged = try chart.applying(to: p)
    #expect(merged.chords.filter(\.isUserEdited) == [chord])
    #expect(
      merged.chords.first?.startFrame == 0
        && merged.chords.last?.endFrame == p.primarySource.frameCount)
    try merged.validate()

    p.sections = [
      SongSection(startFrame: 0, endFrame: 24000, label: "A"),
      SongSection(startFrame: 24000, endFrame: p.primarySource.frameCount, label: "B"),
    ]
    p.renameSection(id: p.sections[1].id, to: "Verse")
    try p.useManualTempo(120, barOne: 480)
    let result = try await actor.analyze(pcm, project: p) { _ in }
    let aligned = try result.applying(to: p)
    #expect(aligned.sections.allSatisfy { p.validLoop($0.startFrame, $0.endFrame) })
    #expect(
      aligned.sections.last?.id == p.sections[1].id && aligned.sections.last?.label == "Verse")
  }

  @Test func cancelInsideSparseGrid() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pcm = render([c], lengths: [6 * 16000], rate: 16000, cents: 0)
    var p = try await makeProject(dir, pcm)
    p.beatGrid = try BeatGrid.detected(
      [0], downbeats: [0], generator: "sparse", source: p.primarySource)
    let work = Task {
      try await AnalysisActor().analyze(pcm, project: p) { progress in
        if progress > 0 && progress < 0.8 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    await #expect(throws: CancellationError.self) { try await work.value }
  }
}

extension HarmonyTests {
  @Test func symbolsAndProgressions() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    var p = try await makeProject(dir, fixture(2))
    let section = SongSection(startFrame: 0, endFrame: 96000, label: "A")
    p.sections = [section]
    p.setKey(tonic: 5, minor: true)
    for (i, name) in ["Fm7", "Db", "Ab", "Eb"].enumerated() {
      let start = Int64(i * 24000)
      var chord = ChordEvent(
        startFrame: start, endFrame: start + 24000, rootPitchClass: nil, quality: "")
      chord.edit(try #require(ChordSymbol(name)))
      p.chords.append(chord)
    }
    let original = p.chords
    #expect(p.chordLabel(p.chords[0]) == "Fm7")
    let degrees = p.romanProgression(in: section)
    #expect(degrees == ["i7", "VI", "III", "VII"])
    p.semitones = -2
    #expect(p.chordLabel(p.chords[0]) == "Ebm7")
    #expect(p.romanProgression(in: section) == degrees)
    p.chordDisplayMode = .nashville
    #expect(p.chordLabel(p.chords[0]) == "1m7")
    #expect(p.chords == original)
    p.chords[0].edit(try #require(ChordSymbol("F♯m7/A")))
    #expect(p.chordLabel(p.chords[0], mode: .concert) == "Em7/G")
    p.chords[0].edit(try #require(ChordSymbol("Ebm7/Gb")), semitones: p.semitones)
    #expect(p.chords[0].rootPitchClass == 5 && p.chords[0].bassPitchClass == 8)
    #expect(p.chordLabel(p.chords[0], mode: .concert) == "Ebm7/Gb")
    p.chords[0].edit(try #require(ChordSymbol("N.C.")))
    #expect(p.chords[0].isUserEdited && p.chordLabel(p.chords[0]) == "N.C.")
    for bad in ["", "X", "Am/", "Db/B/A", "F#x", "C/Am"] { #expect(ChordSymbol(bad) == nil) }
    try p.validate()
  }

  @Test func viterbiBridgesWeakEvidence() throws {
    func feature(_ third: Double) -> BeatFeatures {
      var x = [Double](repeating: 0, count: 12)
      x[0] = 1
      x[7] = 1
      x[3] = third
      x[4] = 1 - third
      let norm = sqrt(x.reduce(0) { $0 + $1 * $1 })
      return BeatFeatures(
        start: 0, end: 1, chroma: x.map { $0 / norm }, bass: [Double](repeating: 0, count: 12),
        downbeat: false, level: 1)
    }
    let engine = ChordViterbiDSP()
    let weak = feature(0.54)
    #expect(try engine.recognize([weak]).first?.quality == "m")
    let result = try engine.recognize([feature(0), weak, feature(0), feature(1), feature(1)])
    #expect(result.map(\.quality) == ["maj", "maj", "maj", "m", "m"])
  }

  @Test func reanalysisAndPersistence() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pcm = render(
      Array(repeating: c, count: 16), lengths: [Int](repeating: 8000, count: 16), rate: 16000,
      cents: 0)
    let p = try await makeProject(dir, pcm)
    let actor = AnalysisActor()
    let first = try await actor.analyze(pcm, project: p) { _ in }
    var live = try first.applying(to: p)
    let next = try await actor.analyze(pcm, project: live) { _ in }
    live.chords[1].edit(try #require(ChordSymbol("Fm7")))
    live.setKey(tonic: 5, minor: true)
    live.sections = [
      SongSection(startFrame: 0, endFrame: 32000, label: "A"),
      SongSection(startFrame: 32000, endFrame: 64000, label: "B"),
      SongSection(startFrame: 64000, endFrame: 128000, label: "A"),
    ]
    live.renameSection(id: live.sections[1].id, to: " Middle eight ")
    live.semitones = -2
    live.markers = [Marker(.beat, "tempo", 4321)]
    let edited = try next.applying(to: live)
    #expect(edited.chords[1] == live.chords[1] && edited.keys == live.keys)
    var partial = try first.applying(to: p)
    partial.setKey(tonic: 2, minor: false, in: 32000..<64000)
    let preserved = try next.applying(to: partial)
    #expect(preserved.keys.map(\.tonicPitchClass) == [0, 2, 0])
    #expect(preserved.keys[1] == partial.keys[1])
    #expect(edited.chordLabel(edited.chords[1]) == "Ebm7")
    #expect(
      edited.markers == live.markers && edited.sections.map(\.label) == ["A", "Middle eight", "A"])
    #expect(edited.sections[1] == live.sections[1])
    #expect(edited.chartOrigin?.sourceSHA256 == p.primarySource.sha256)
    let root = dir.appendingPathComponent("Song.shed")
    try PackageStore.save(edited, to: root)
    #expect(try PackageStore.read(root) == edited)
    // Two adjacent edits inside one generated span must not produce an empty gap.
    var adjacent = live
    adjacent.renameSection(id: adjacent.sections[0].id, to: "Intro")
    let overlay = try next.applying(to: adjacent)
    #expect(overlay.sections.prefix(2) == adjacent.sections.prefix(2))
    var stale = live
    try stale.useManualTempo(100, barOne: 0)
    #expect(throws: AnalysisError.self) { try next.applying(to: stale) }
    stale = live
    stale.beatGrid = live.resolvedGrid
    try stale.beatGrid?.lock(bar: 2, at: 34000, frameCount: 128000)
    #expect(throws: AnalysisError.self) { try next.applying(to: stale) }
    let retimed = try await actor.analyze(pcm, project: stale) { _ in }
    let moved = try retimed.applying(to: stale)
    #expect(moved.sections[1].startFrame == 34000 && moved.sections[1].id == live.sections[1].id)
    #expect(moved.chords.first { $0.isUserEdited } == live.chords[1])
    #expect(moved.beatGrid == stale.beatGrid)
    stale.chartOrigin = ChartOrigin(generatorID: "bad", sourceSHA256: "other")
    #expect(throws: Error.self) { try stale.validate() }
  }
}

private final class HarmonyPlayer: Transport {
  var renderFailed = false
  var seeks = 0
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    if frame >= 0 { seeks += 1 }
    return true
  }
}

@Test @MainActor func analysisSession() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("song.wav")
  let a = [Voicing](repeating: c, count: 8)
  let b = [Voicing](repeating: ("Db", [37, 61, 65, 68]), count: 8)
  try render(a + b, lengths: Array(repeating: 8000, count: 16), rate: 16000, cents: 0).write(file)
  let player = HarmonyPlayer()
  let s = Session(
    try await Track.open(file), url: file, player: player, recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  s.perform(.play)
  s.analyze()
  s.job?.cancel()
  await s.job?.value
  #expect(s.p.chartOrigin == nil && s.p.chords.isEmpty && s.job == nil)
  let old = s.p
  s.undo.groupsByEvent = false
  s.undo.beginUndoGrouping()
  s.analyze()
  await s.job?.value
  s.undo.endUndoGrouping()
  try #require(s.p.sections.count == 2)
  #expect(s.p.chords.count == 16 && s.playing && player.seeks == 1)
  s.undo.undo()
  #expect(s.p == old)
  s.undo.redo()
  #expect(s.p.sections.map(\.label) == ["A", "B"])
  s.undo.beginUndoGrouping()
  s.perform(.next)
  #expect(s.p.loop && s.p.a == 64000 && s.p.b == 128000)
  s.perform(.previous)
  #expect(s.p.loop && s.p.a == 0 && s.p.b == 64000)
  s.undo.endUndoGrouping()
}

@Test @MainActor func detectedBeatsRedoTheChart() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("song.wav")
  let song = [Voicing](repeating: c, count: 8) + [Voicing](repeating: am, count: 8)
  try render(song, lengths: Array(repeating: 8000, count: 16), rate: 16000, cents: 0).write(file)
  let s = Session(
    try await Track.open(file), url: file, player: HarmonyPlayer(),
    recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  // Chart on a tempo grid that is half a beat off the recording.
  s.setTempo(120, barOne: 4000)
  s.analyze()
  await s.job?.value
  let detected = (0..<16).map { Int64($0 * 8000) }
  #expect(!s.p.chords.isEmpty)
  #expect(!s.p.chords.dropFirst().allSatisfy { detected.contains($0.startFrame) })
  try await s.applyBeats(
    BeatPrediction(beats: detected, downbeats: stride(from: 0, to: 16, by: 4).map { detected[$0] }),
    startedWith: s.p)
  #expect(s.p.chords.allSatisfy { detected.contains($0.startFrame) })
}

extension HarmonyTests {
  @Test func twoChordsInABar() throws {
    let beats = (0..<4).flatMap { _ in [c, c, f, f, g, g, am, am] }
    let pcm = render(beats, lengths: beats.map { _ in 8000 }, rate: 16000, cents: 0)
    let frames = beats.indices.map { Int64($0 * 8000) }
    let found = try analyzeHarmony(
      pcm, beats: frames,
      downbeats: Set(stride(from: 0, to: beats.count, by: 4).map { frames[$0] }),
      meter: .common)
    #expect(
      found.chords.map(\.rootPitchClass) == beats.map { [c.0: 0, f.0: 5, g.0: 7][$0.0] ?? 9 })
  }

  @Test func repetitionWithVariableBeats() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = [c, am, f, g]
    let b: [Voicing] = [
      ("Db", [37, 61, 65, 68]), ("Bbm", [46, 61, 65, 70]), ("Gb", [42, 61, 66, 70]),
      ("Ab", [44, 60, 63, 68]),
    ]
    let song = (a + b + a).flatMap { Array(repeating: $0, count: 3) }
    let lengths = song.indices.map { [4000, 4700, 5200, 4500, 4900][$0 % 5] }
    let pcm = render(song, lengths: lengths, rate: 16000, cents: 18)
    var p = try await makeProject(dir, pcm)
    let starts = lengths.dropLast().reduce([Int64(0)]) { $0 + [$0.last! + Int64($1)] }
    let bars = starts.indices.filter { $0 % 3 == 0 }.map { starts[$0] }
    p.beatGrid = try BeatGrid.detected(
      starts, downbeats: bars, generator: "test", source: p.primarySource)
    let result = try await AnalysisActor().analyze(pcm, project: p) { _ in }
    #expect(result.sections.map(\.startFrame) == [0, starts[12], starts[24]])
    #expect(result.sections.map(\.label) == ["Chorus", "Bridge", "Chorus"])
    #expect(
      result.sections.map(\.endFrame) == [starts[12], starts[24], p.primarySource.frameCount])
  }
}

extension HarmonyTests {
  @Test func extensionsAndBass() throws {
    let cases = [
      ("6", [0, 4, 7, 9]), ("m6", [0, 3, 7, 9]), ("add9", [0, 2, 4, 7]),
      ("9", [0, 2, 4, 7, 10]), ("maj9", [0, 2, 4, 7, 11]), ("m9", [0, 2, 3, 7, 10]),
      ("7sus4", [0, 5, 7, 10]),
    ]
    let engine = ChordViterbiDSP()
    func feature(_ pcs: [Int], bass: Int = 0, strength: Double = 1) -> BeatFeatures {
      BeatFeatures(
        start: 0, end: 1, chroma: (0..<12).map { pcs.contains($0) ? 1 / sqrt(Double(pcs.count)) : 0 },
        bass: (0..<12).map { $0 == bass ? strength : 0 }, downbeat: true, level: 1,
        isolatedBass: true)
    }
    let key = KeySegment(startFrame: 0, endFrame: 1, tonicPitchClass: 0, isMinor: false)
    for (name, pcs) in cases {
      let found = try #require(engine.recognize([feature(pcs)]).first)
      #expect(found.label(.concert, key: nil, semitones: 0) == "C" + name)
      var chord = found
      let symbol = try #require(ChordSymbol("C" + name + "/Gb"))
      chord.edit(symbol)
      #expect(ChordSymbol(chord.label(.concert, key: nil, semitones: 0)) == symbol)
      let roman = ["m6", "m9"].contains(name) ? "i" + name.dropFirst() : "I" + name
      #expect(chord.label(.roman, key: key, semitones: 3) == roman + "/b5")
      #expect(chord.label(.nashville, key: key, semitones: 3) == "1" + name + "/b5")
      let shifted = try #require(ChordSymbol(chord.label(.concert, key: nil, semitones: -2)))
      chord.edit(shifted, semitones: -2)
      #expect(chord.label(.concert, key: nil, semitones: 0) == "C" + name + "/Gb")
    }
    for low in 1..<12 {
      let strong = feature([0, 4, 7], bass: low)
      #expect(try engine.recognize([strong]).first?.bassPitchClass == low)
      let weak = feature([0, 4, 7], bass: low, strength: 0.7)
      #expect(try engine.recognize([weak]).first?.bassPitchClass == nil)
    }
    #expect(ChordSymbol("Bdim")?.quality == "dim")
  }

  @Test func separatedPedal() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    func part(_ notes: [Int]) -> PCM {
      render([("", notes)], lengths: [8000], rate: 16000, cents: 0)
    }
    let pcm = part([38, 60, 64, 67])
    let project = try await makeProject(dir, pcm)
    let assets = try [
      StemAsset(part([38]), kind: .bass, generator: "test", source: project.primarySource),
      StemAsset(part([60, 64, 67]), kind: .other, generator: "test", source: project.primarySource),
    ]
    let chart = try await AnalysisActor().analyze(pcm, project: project, stems: assets) { _ in }
    #expect(chart.chords.first?.label(.concert, key: nil, semitones: 0) == "C/D")
  }
}

extension HarmonyTests {
  @Test func modulationAndBorrowing() throws {
    func analyze(_ bars: [Voicing]) throws -> [KeySegment] {
      let song = bars.flatMap { Array(repeating: $0, count: 4) }
      let pcm = render(song, lengths: song.map { _ in 4000 }, rate: 16000, cents: 0)
      let frames = song.indices.map { Int64($0 * 4000) }
      return try analyzeHarmony(
        pcm, beats: frames, downbeats: Set(frames.filter { $0 % 16000 == 0 }),
        meter: .common).keys
    }
    let home = [c, am, f, g]
    let away: [Voicing] = [
      ("D", [38, 62, 66, 69]), ("Bm", [47, 62, 66, 71]), g, ("A", [45, 61, 64, 69]),
    ]
    let result = try analyze(home + away + home)
    #expect(result.map(\.tonicPitchClass) == [0, 2, 0])
    #expect(result.map(\.startFrame) == [0, 64000, 128000])
    #expect(result.map(\.endFrame) == [64000, 128000, 192000])
    let neighbor: [Voicing] = [g, ("Em", [40, 59, 64, 67]), c, away[0]]
    let related = try analyze(home + home + neighbor + neighbor)
    #expect(related.map(\.tonicPitchClass) == [0, 7])
    #expect(related.last?.startFrame == 128000)
    let borrowed = try analyze(home + [c, am, ("Fm", [41, 60, 65, 68]), g] + home)
    #expect(borrowed.map(\.tonicPitchClass) == [0])
  }
}
