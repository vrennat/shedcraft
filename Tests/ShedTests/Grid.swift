import Foundation
import ShedAudio
import ShedCore
import ShedDSP
import Testing

@testable import ShedAnalysis
@testable import ShedApp

private func song(_ dir: URL) async throws -> Project {
  var p = try await makeProject(dir, fixture())
  p.primarySource.frameCount = 480000
  return p
}

@Test func manualGrid() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  p.grid = 72000
  p.bpm = 90
  let grid = p.resolvedGrid
  #expect(grid.beats.prefix(4).map(\.sourceFrame) == [8000, 40000, 72000, 104000])
  #expect(grid.beats.prefix(4).map(\.beatInBar) == [3, 4, 1, 2])
  #expect(grid.beats[2].barNumber == 1 && grid.index(at: 7999) == nil)
  #expect(grid.index(at: 104000) == 3)
}

@Test func lockedBarsAndMeter() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  let n = p.primarySource.frameCount
  var grid = p.resolvedGrid
  try grid.lock(bar: 1, at: 1000, frameCount: n)
  try grid.lock(bar: 3, at: 201000, frameCount: n)
  try grid.lock(bar: 2, at: 81000, frameCount: n)
  #expect(
    grid.beats.prefix(9).map(\.sourceFrame) == [
      1000, 21000, 41000, 61000, 81000, 111000, 141000, 171000, 201000,
    ])
  let saved = grid
  #expect(throws: Error.self) { try grid.lock(bar: 2, at: 201100, frameCount: n) }
  #expect(throws: Error.self) { try grid.lock(bar: 1, at: -1, frameCount: n) }
  #expect(grid == saved)
  p.beatGrid = grid
  let frames = (0..<19).map { Int64($0 * 25000) }
  let detected = try BeatGrid.detected(
    frames, downbeats: [0, 100000, 200000, 300000, 400000],
    generator: "test", source: p.primarySource)
  try p.replaceGrid(detected)
  #expect(p.resolvedGrid.beats.prefix(9) == grid.beats.prefix(9))
  p.beatGrid?.setMeter(Meter(3, 4))
  try p.validate()
  let locks = p.resolvedGrid.beats.filter(\.isUserLocked).map(\.sourceFrame)
  #expect(locks == [1000, 81000, 201000])
  try p.replaceGrid(detected)
  #expect(p.resolvedGrid.meter == Meter(3, 4))
  #expect(p.resolvedGrid.beats.filter(\.isUserLocked).map(\.sourceFrame) == locks)
  let before = p
  let short = try BeatGrid.detected(
    [0, 10000], downbeats: [0], generator: "test", source: p.primarySource)
  #expect(throws: Error.self) { try p.replaceGrid(short) }
  #expect(p == before)
}

@Test func chartStateAndValidation() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  p.beatGrid = p.resolvedGrid
  p.sections = [
    SongSection(startFrame: 0, endFrame: 96000, label: "Intro"),
    SongSection(startFrame: 96000, endFrame: 480000, label: "A"),
  ]
  p.keys = [KeySegment(startFrame: 0, endFrame: 480000, tonicPitchClass: 5, isMinor: true)]
  p.chords = [
    ChordEvent(startFrame: 0, endFrame: 24000, rootPitchClass: nil, quality: ""),
    ChordEvent(startFrame: 24000, endFrame: 96000, rootPitchClass: 5, quality: "m7"),
  ]
  p.chords[1].isUserEdited = true
  p.chordDisplayMode = .roman
  let url = dir.appendingPathComponent("Chart.shed")
  try PackageStore.save(p, to: url)
  #expect(try PackageStore.read(url) == p)
  let invalid: [(inout Project) -> Void] = [
    { $0.sections[1].startFrame += 1 }, { $0.sections[0].endFrame += 1 },
    { $0.sections[1].endFrame -= 1 }, { $0.chords[1].rootPitchClass = 12 },
    { $0.chords[1].bassPitchClass = -1 }, { $0.chords[1].startFrame = 0 },
    { $0.chords[0].quality = "m" }, { $0.keys[0].tonicPitchClass = 12 },
    { $0.keys[0].endFrame += 1 }, { $0.primarySource.sha256 = String(repeating: "f", count: 64) },
  ]
  for change in invalid {
    var bad = p
    change(&bad)
    #expect(throws: Error.self) { try bad.validate() }
  }
  for frames: [Int64] in [[], [-1, 0], [12, 12], [10, 5], [0, 480000]] {
    #expect(throws: Error.self) {
      try BeatGrid.detected(frames, downbeats: [], generator: "test", source: p.primarySource)
    }
  }
}

@Test func variableClickAndCountIn() throws {
  let silence = [Float](repeating: 0, count: 48000)
  let g = try #require(shedCreate(48000, silence, silence, 48000))
  defer { shedDestroy(g) }
  var s = ShedSettings()
  s.speed = 1
  s.bpm = 120
  s.click = true
  var l = silence
  var r = silence
  #expect(!shedStageBeats(g, [1, 1], nil, 2))
  #expect(!shedStageBeats(g, [0, 48000], nil, 2))
  #expect(shedStageBeats(g, [3000, 11000, 23000, 40000], nil, 4))
  #expect(shedSend(g, s, 0, 1))
  shedRender(g, &l, &r, 48000)
  for i in [3000, 11000, 23000, 40000] { #expect(abs(l[i + 12]) > 0.1) }
  #expect(l[12] == 0 && abs(l[24012]) < 0.01 && l[26012] == 0)
  s.countIn = 2
  s.speed = 0.5
  #expect(shedSend(g, s, 11000, 1))
  shedRender(g, &l, &r, 48000)
  var state = ShedStatus()
  #expect(shedPoll(g, &state))
  #expect(shedPoll(g, &state))
  #expect(state.count == 0 && state.frame == 11000)
  #expect(abs(l[12]) > 0.1 && abs(l[24012]) > 0.1)
  #expect(shedStageBeats(g, [12000, 17000], nil, 2))
  #expect(shedSend(g, s, -1, -1))
  shedRender(g, &l, &r, 16000)
  #expect(l[12] == 0 && abs(l[2012]) > 0.1 && abs(l[12012]) > 0.1)
}

@Test func clickSkipsUnsteadyBeats() throws {
  let silence = [Float](repeating: 0, count: 48000)
  let g = try #require(shedCreate(48000, silence, silence, 48000))
  defer { shedDestroy(g) }
  var s = ShedSettings()
  s.speed = 1
  s.bpm = 120
  s.click = true
  s.countIn = 1
  var l = silence
  var r = silence
  #expect(shedStageBeats(g, [0, 10000, 20000, 30000], [true, false, false, true], 4))
  #expect(shedSend(g, s, 0, 1))
  shedRender(g, &l, &r, 48000)
  // One counted beat, as long as the first in the grid, then the song.
  #expect(abs(l[12]) > 0.1 && abs(l[10012]) > 0.1 && abs(l[40012]) > 0.1)
  #expect(l[12000..<40000].allSatisfy { $0 == 0 })
}

@Test func unsteadyBeatsKeepTheirBars() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  let frames = (0..<16).map { Int64($0 * 1000) }
  let bars = stride(from: 0, to: 16, by: 4).map { frames[$0] }
  let plain = try BeatGrid.detected(
    frames, downbeats: bars, generator: "test", source: p.primarySource)
  let loose = try BeatGrid.detected(
    frames, downbeats: bars, unsteady: Set(frames[4..<12]), generator: "test",
    source: p.primarySource)
  #expect(loose.beats.map(\.barNumber) == plain.beats.map(\.barNumber))
  #expect(loose.beats.filter { !$0.isSteady }.map(\.sourceFrame) == Array(frames[4..<12]))
  // Projects saved before this, and steady ones since, have no such field.
  let old = try JSONEncoder().encode(plain)
  #expect(!String(decoding: old, as: UTF8.self).contains("steady"))
  #expect(try JSONDecoder().decode(BeatGrid.self, from: old) == plain)
  #expect(try JSONDecoder().decode(BeatGrid.self, from: JSONEncoder().encode(loose)) == loose)
  p.beatGrid = loose
  try p.lockBar(3, at: 8100)
  let steady = p.resolvedGrid.beats.map(\.isSteady)
  #expect(steady[4...12].allSatisfy { $0 })
}

/// Beats every `gap` frames in bars of these lengths, after `pickup` beats.
private func detected(
  _ bars: [Int], pickup: Int = 0, gap: Int64 = 1000, source: AudioSourceRef
) throws -> BeatGrid {
  let frames = (0..<Int64(pickup + bars.reduce(0, +))).map { $0 * gap }
  var starts = [Int64]()
  var next = pickup
  for bar in bars {
    starts.append(Int64(next) * gap)
    next += bar
  }
  return try BeatGrid.detected(frames, downbeats: starts, generator: "test", source: source)
}

private func barlines(_ grid: BeatGrid) -> [Int64] {
  grid.beats.filter { $0.barNumber > 0 && $0.isDownbeat }.map(\.sourceFrame)
}

@Test func doubledBeatsKeepBarlines() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  let source = p.primarySource
  // Half-time swing, heard as two beats to the bar: the same bars, now in four.
  p.beatGrid = try detected([2, 2, 2, 2], pickup: 1, source: source)
  let two = p
  try p.scaleBeats(doubling: true)
  var grid = p.resolvedGrid
  #expect(grid.meter == .common && !grid.meterOverridden)
  #expect(barlines(grid) == barlines(two.resolvedGrid))
  var back = p
  try back.scaleBeats(doubling: false)
  #expect(back == two)
  #expect(grid.beats.map(\.sourceFrame) == (0..<18).map { $0 * 500 })
  #expect(grid.beats.prefix(6).map(\.beatInBar) == [3, 4, 1, 2, 3, 4])
  #expect(grid.beats.prefix(6).map(\.barNumber) == [0, 0, 1, 1, 1, 1])
  try p.validate()
  // In four already, each bar turns into two.
  p.beatGrid = try detected([4, 4, 4], source: source)
  let four = p
  try p.scaleBeats(doubling: true)
  grid = p.resolvedGrid
  #expect(grid.meter == .common && barlines(grid) == (0..<6).map { $0 * 2000 })
  try p.scaleBeats(doubling: false)
  #expect(p == four)
}

@Test(arguments: [
  [4, 4, 4, 4], [2, 4, 4, 3, 4, 4, 1], [4, 5, 4, 4, 4], [4, 6, 7, 4, 4], [3, 3, 3], [5, 5, 5],
  [2, 2, 4, 2, 3, 2, 2], [1, 2, 2, 2],
])
func halvingUndoesDoubling(_ bars: [Int]) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  for pickup in 0...3 {
    p.beatGrid = try detected(bars, pickup: pickup, source: p.primarySource)
    for meter in [nil, Meter(2, 4), .common] {
      if let meter { p.beatGrid?.setMeter(meter) }
      let start = p
      try p.scaleBeats(doubling: true)
      try p.validate()
      #expect(Set(barlines(start.resolvedGrid)).isSubset(of: barlines(p.resolvedGrid)))
      let once = p
      try p.scaleBeats(doubling: true)
      try p.validate()
      try p.scaleBeats(doubling: false)
      #expect(p == once)
      try p.scaleBeats(doubling: false)
      #expect(p == start)
    }
  }
}

@Test func halvedBeats() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  let source = p.primarySource
  p.beatGrid = try detected([8, 8, 8], pickup: 3, source: source)
  try p.scaleBeats(doubling: false)
  var grid = p.resolvedGrid
  #expect(grid.meter == .common && barlines(grid) == [3000, 11000, 19000])
  #expect(grid.beats.prefix(3).map(\.sourceFrame) == [1000, 3000, 5000])
  #expect(grid.beats.prefix(3).map(\.beatInBar) == [4, 1, 2])
  // Two bars become one, except where a section or a lock starts a bar.
  p.beatGrid = try detected(Array(repeating: 4, count: 8), source: source)
  p.sections = [
    SongSection(startFrame: 0, endFrame: 12000, label: "A"),
    SongSection(startFrame: 12000, endFrame: source.frameCount, label: "B"),
  ]
  let sections = p.sections
  try p.lockBar(7, at: 24000)
  try p.scaleBeats(doubling: false)
  grid = p.resolvedGrid
  #expect(barlines(grid) == [0, 8000, 12000, 20000, 24000])
  #expect(grid.beats.filter(\.isUserLocked).map(\.sourceFrame) == [24000])
  #expect(p.sections == sections)
  try p.validate()
}

@Test func scaledBeatsStaySteadyOnlyWhereBothSidesAre() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  p.beatGrid = try BeatGrid.detected(
    [0, 1000, 2000, 3000], downbeats: [0], unsteady: [2000], generator: "test",
    source: p.primarySource)
  let start = p
  try p.scaleBeats(doubling: true)
  #expect(p.resolvedGrid.beats.map(\.isSteady) == [true, true, true, false, false, false, true, true])
  try p.scaleBeats(doubling: false)
  #expect(p == start)
}

@Test func detectingAgainKeepsDoubledBeats() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  let grid = try detected([2, 2, 2, 2], source: p.primarySource)
  let plain = p
  p.beatGrid = grid
  try p.scaleBeats(doubling: true)
  try p.lockBar(3, at: 4100)
  let doubled = p.resolvedGrid
  p = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
  try p.replaceGrid(grid)
  #expect(p.resolvedGrid == doubled)
  // A doubled manual tempo says nothing about the beats a later detection finds.
  var manual = plain
  try manual.scaleBeats(doubling: true)
  try manual.replaceGrid(grid)
  #expect(manual.resolvedGrid == grid)
}

@Test func scaledManualTempo() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  // More than a bar before bar one.
  try p.useManualTempo(120, barOne: 150000)
  let start = p
  try p.scaleBeats(doubling: true)
  #expect(p.bpm == 240 && p.grid == 150000)
  #expect(p.resolvedGrid.beats.first { $0.barNumber == 1 }?.sourceFrame == 150000)
  var plain = start
  try plain.useManualTempo(240, barOne: 150000)
  #expect(p.resolvedGrid.beats == plain.resolvedGrid.beats)
  let fast = p
  #expect(throws: GridEditError.self) { try p.scaleBeats(doubling: true) }
  #expect(p == fast)
  try p.scaleBeats(doubling: false)
  #expect(p.bpm == 120 && p.resolvedGrid.beats == start.resolvedGrid.beats)
}

@Test func damagedOctaveIsRefused() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  p.beatGrid = try detected([2, 2], source: p.primarySource)
  try p.scaleBeats(doubling: true)
  let text = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
  let bad = text.replacingOccurrences(of: "\"octave\":1", with: "\"octave\":\(Int.min)")
  #expect(bad != text)
  let read = try JSONDecoder().decode(Project.self, from: Data(bad.utf8))
  #expect(throws: Error.self) { try read.validate() }
}

@Test func inferredMeterAndPickup() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let source = try await song(dir).primarySource
  let frames = (0...12).map { Int64($0 * 100) }
  let six = try BeatGrid.detected(
    frames, downbeats: [0, 600, 1200], generator: "test", source: source)
  #expect(Meter.choices.contains(six.meter))
  let four = try BeatGrid.detected(
    frames, downbeats: [100, 500], generator: "test", source: source)
  #expect(four.beats[0].beatInBar == 4)
}

private final class GridPlayer: Transport {
  var renderFailed = false
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    true
  }
}

@Test @MainActor func gridSession() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appendingPathComponent("source.wav")
  try fixture(6).write(url)
  let s = Session(
    try await Track.open(url), url: url, player: GridPlayer(), recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  s.seek(300)
  s.perform(.forward)
  #expect(s.frame == 96300)
  s.seek(0)
  s.setMeter(.common)
  s.edit { $0.bpm = 60 }
  s.perform(.forward)
  #expect(s.frame == 96000)
  s.setTempo(120, barOne: 0)
  let frames = (0..<12).map { Int64($0 * 22000) }
  let prediction = BeatPrediction(beats: frames, downbeats: [0, 88000, 176000])
  let initial = s.p
  try s.write(to: dir.appending(path: "First.shed"), copy: false)
  #expect(initial.id != s.p.id)
  s.setMeter(Meter(3, 4))
  s.lockBar(2, at: 70000)
  s.edit { $0.semitones = 4 }
  s.undo.endUndoGrouping()
  s.undo.groupsByEvent = false
  s.undo.beginUndoGrouping()
  try s.installBeats(prediction, startedWith: initial)
  s.undo.endUndoGrouping()
  #expect(s.timing.beats[3].isUserLocked && s.timing.beats[3].sourceFrame == 70000)
  #expect(s.p.semitones == 4 && s.timing.meter == Meter(3, 4))
  #expect(s.timing.generatorID == ModelID.beats.rawValue)
  s.undo.undo()
  #expect(s.timing.generatorID == "manual" && s.timing.beats[3].isUserLocked)
  s.undo.redo()
  #expect(s.timing.generatorID == ModelID.beats.rawValue)
  s.undo.beginUndoGrouping()
  s.seek(0)
  s.perform(.forward)
  #expect(s.frame == 70000)
  let prior = s.p
  s.setTempo(118, barOne: 10)
  try s.installBeats(prediction, startedWith: prior)
  s.undo.endUndoGrouping()
  #expect(s.timing.generatorID == "manual" && s.p.grid == 10 && s.p.bpm == 118)
}
