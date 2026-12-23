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

/// 1,500 of these make a second, so a beat of 1,000 is 90 BPM and can be doubled or halved twice.
private let unit: Int64 = 32

private func longSong(_ dir: URL) async throws -> Project {
  var p = try await song(dir)
  p.primarySource.frameCount = 100_000 * unit
  return p
}

/// Beats every `gap` units in bars of these lengths, after `pickup` beats.
private func detected(
  _ bars: [Int], pickup: Int = 0, gap: Int64 = 1000, source: AudioSourceRef
) throws -> BeatGrid {
  let frames = (0..<Int64(pickup + bars.reduce(0, +))).map { $0 * gap * unit }
  var starts = [Int64]()
  var next = pickup
  for bar in bars {
    starts.append(Int64(next) * gap * unit)
    next += bar
  }
  return try BeatGrid.detected(frames, downbeats: starts, generator: "test", source: source)
}

private func barlines(_ grid: BeatGrid) -> [Int64] {
  grid.beats.filter { $0.barNumber > 0 && $0.isDownbeat }.map { $0.sourceFrame / unit }
}

@Test func doubledBeatsKeepBarlines() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await longSong(dir)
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
  #expect(grid.beats.map(\.sourceFrame) == (0..<18).map { $0 * 500 * unit })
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
  var p = try await longSong(dir)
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
  var p = try await longSong(dir)
  let source = p.primarySource
  p.beatGrid = try detected([8, 8, 8], pickup: 3, source: source)
  try p.scaleBeats(doubling: false)
  var grid = p.resolvedGrid
  #expect(grid.meter == .common && barlines(grid) == [3000, 11000, 19000])
  #expect(grid.beats.prefix(3).map { $0.sourceFrame / unit } == [1000, 3000, 5000])
  #expect(grid.beats.prefix(3).map(\.beatInBar) == [4, 1, 2])
  // Two bars become one, except where a section or a lock starts a bar.
  p.beatGrid = try detected(Array(repeating: 4, count: 8), source: source)
  p.sections = [
    SongSection(startFrame: 0, endFrame: 12000 * unit, label: "A"),
    SongSection(startFrame: 12000 * unit, endFrame: source.frameCount, label: "B"),
  ]
  let sections = p.sections
  try p.lockBar(7, at: 24000 * unit)
  try p.scaleBeats(doubling: false)
  grid = p.resolvedGrid
  #expect(barlines(grid) == [0, 8000, 12000, 20000, 24000])
  #expect(grid.beats.filter(\.isUserLocked).map(\.sourceFrame) == [24000 * unit])
  #expect(p.sections == sections)
  try p.validate()
}

@Test func scaledBeatsStaySteadyOnlyWhereBothSidesAre() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await longSong(dir)
  p.beatGrid = try BeatGrid.detected(
    [0, 32000, 64000, 96000], downbeats: [0], unsteady: [64000], generator: "test",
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
  var p = try await longSong(dir)
  let grid = try detected([2, 2, 2, 2], source: p.primarySource)
  let plain = p
  p.beatGrid = grid
  try p.scaleBeats(doubling: true)
  try p.lockBar(3, at: 4100 * unit)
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
  #expect(p == start)
}

@Test func damagedDoublingIsRefused() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await longSong(dir)
  p.beatGrid = try detected([2, 2, 2, 2], source: p.primarySource)
  try p.scaleBeats(doubling: false)
  try p.scaleBeats(doubling: true)
  let text = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
  let meter = #"{"numerator":2,"denominator":4}"#, other = #"{"denominator":4,"numerator":2}"#
  let used = text.contains("[" + meter + "]") ? meter : other
  for (good, bad) in [
    ("\"halvings\":1", "\"halvings\":\(Int.min)"), ("\"halvings\":1", "\"halvings\":\(Int.max)"),
    ("[" + used + "]", "[" + Array(repeating: used, count: 6).joined(separator: ",") + "]"),
    ("[" + used + "]", "[" + used.replacingOccurrences(of: "2", with: "0") + "]"),
  ] {
    let damaged = text.replacingOccurrences(of: good, with: bad)
    #expect(damaged != text)
    let read = try JSONDecoder().decode(Project.self, from: Data(damaged.utf8))
    #expect(throws: Error.self) { try read.validate() }
  }
  // A mark for a doubling that never happened, or on a beat inside a bar.
  p.beatGrid = try detected([4, 4], source: p.primarySource)
  try p.scaleBeats(doubling: true)
  let marked = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
  for split in [-1, 0, 2, 99] {
    let damaged = marked.replacingOccurrences(of: "\"split\":1", with: "\"split\":\(split)")
    #expect(damaged != marked)
    let read = try JSONDecoder().decode(Project.self, from: Data(damaged.utf8))
    #expect(throws: Error.self) { try read.validate() }
  }
  let inside = marked.replacingOccurrences(of: "\"beatInBar\":2", with: "\"beatInBar\":2,\"split\":1")
  #expect(inside != marked)
  let read = try JSONDecoder().decode(Project.self, from: Data(inside.utf8))
  #expect(throws: Error.self) { try read.validate() }
  // Beats at the very end of an impossibly long recording.
  p.primarySource.frameCount = .max
  p.beatGrid = try BeatGrid.detected(
    [0, .max - 1], downbeats: [0], generator: "test", source: p.primarySource)
  #expect(throws: GridEditError.self) { try p.scaleBeats(doubling: true) }
}

/// Any mix of doubling, halving, meters, sections and locks keeps what the player placed, and
/// halving goes back exactly. Detecting the same beats again changes nothing, except that a
/// section moves if it starts on a barline that only doubling had added.
@Test func scalingKeepsEverythingInPlace() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let plain = try await longSong(dir)
  var random = SplitMix(state: 7)
  var redetected = 0, unlocked = 0, dragged = 0
  for _ in 0..<2000 {
    var p = plain
    let common = Int.random(in: 2...5, using: &random)
    let bars = (0..<Int.random(in: 6...14, using: &random)).map { _ in
      Int.random(in: 0..<5, using: &random) == 0 ? Int.random(in: 1...7, using: &random) : common
    }
    let prediction = try detected(
      bars, pickup: Int.random(in: 0...9, using: &random), source: p.primarySource)
    p.beatGrid = prediction
    if Bool.random(using: &random) { try p.setMeter(Meter(Int.random(in: 2...8, using: &random), 4)) }
    var doubled = 0, halved = false, recounted = false
    for _ in 0..<Int.random(in: 1...6, using: &random) {
      let grid = p.resolvedGrid
      let lines = grid.beats.filter { $0.isDownbeat && $0.sourceFrame > 0 }
      switch Int.random(in: 0..<6, using: &random) {
      case 5:
        guard Int.random(in: 0..<3, using: &random) == 0 else { continue }
        try p.setMeter(Meter(Int.random(in: 2...8, using: &random), 4))
        // Halving no longer goes back to the bars from before.
        doubled = 0
        recounted = halved
      case 0:
        // On a barline, or anywhere: cut freely, or left behind by an early version.
        let free = Bool.random(using: &random)
        guard let line = lines.randomElement(using: &random)?.sourceFrame, p.sections.count < 2
        else { continue }
        let cut = free ? Int64.random(in: 50...(line / 250 + 50), using: &random) * 250 : line
        guard p.primarySource.frameCount - cut > 48000, cut > 48000 else { continue }
        if free && Bool.random(using: &random) {
          p.splitAtPlayhead(cut)
          continue
        }
        p.sections = [
          SongSection(startFrame: 0, endFrame: cut, label: "A"),
          SongSection(startFrame: cut, endFrame: p.primarySource.frameCount, label: "B"),
        ]
      case 1:
        guard let bar = lines.filter({ $0.barNumber > 0 }).randomElement(using: &random) else { continue }
        try p.lockBar(bar.barNumber, at: bar.sourceFrame)
        // Dragged to where the player hears it. Another lock can be in the way.
        guard Int.random(in: 0..<3, using: &random) == 0 else { continue }
        let sections = p.sections
        try? p.lockBar(
          bar.barNumber, at: bar.sourceFrame + Int64.random(in: -3000...3000, using: &random) * unit)
        if p.manualSectionLayout == true { #expect(p.sections == sections) }
        try p.validate()
        continue
      case 2, 3:
        let before = p
        guard (try? p.scaleBeats(doubling: true)) != nil else { continue }
        var back = p
        try back.scaleBeats(doubling: false)
        #expect(back == before && p.sections == before.sections)
        doubled += 1
      default:
        let before = p
        guard (try? p.scaleBeats(doubling: false)) != nil else { continue }
        #expect(p.sections == before.sections)
        halved = true
        // Only barlines that doubling added can go from under a section.
        guard doubled == 0 else {
          doubled -= 1
          continue
        }
        let starts = Set(p.resolvedGrid.beats.filter(\.isDownbeat).map(\.sourceFrame))
        // A locked bar one stays bar one, even with a section less than a new bar before it.
        let one = try #require(grid.beats.first { $0.barNumber == 1 })
        #expect(p.sections.dropFirst().map(\.startFrame).allSatisfy { start in
          starts.contains(start) || !lines.contains { $0.sourceFrame == start }
            || (one.isUserLocked && start < one.sourceFrame)
        })
        if one.isUserLocked {
          #expect(p.resolvedGrid.beats.first { $0.barNumber == 1 }?.sourceFrame == one.sourceFrame)
        }
      }
      try p.validate()
      let next = p.resolvedGrid
      let locks = Set(next.beats.filter(\.isUserLocked).map(\.sourceFrame))
      #expect(Set(grid.beats.filter(\.isUserLocked).map(\.sourceFrame)).isSubset(of: locks))
    }
    let before = p
    let old = p.resolvedGrid
    let locked = old.beats.filter(\.isUserLocked)
    let locks = locked.map(\.sourceFrame)
    let moved = !Set(locks).isSubset(of: prediction.beats.map(\.sourceFrame))
    do { try p.replaceGrid(prediction) } catch {
      // Locked bars can conflict with new beats. Everything then stays.
      #expect(!locks.isEmpty && p == before)
      continue
    }
    let kept = p.resolvedGrid.beats.filter(\.isUserLocked)
    #expect(kept.map(\.sourceFrame) == locks)
    #expect(kept.map(\.barNumber) == locked.map(\.barNumber))
    if p.manualSectionLayout == true { #expect(p.sections == before.sections) }
    if moved {
      dragged += 1
      continue
    }
    var first = prediction
    if old.meterOverridden { first.setMeter(old.meter) }
    let detected = Set(first.beats.filter(\.isDownbeat).map(\.sourceFrame))
    // Detecting beats moves a section that was off the beat to a barline.
    let shared = detected.intersection(old.beats.filter(\.isDownbeat).map(\.sourceFrame))
    guard before.sections.dropFirst().allSatisfy({ shared.contains($0.startFrame) }) else { continue }
    redetected += 1
    #expect(p.sections == before.sections)
    guard locks.isEmpty else { continue }
    unlocked += 1
    if recounted {
      // Halving drops a different beat in a bar of an odd length than counting through it does.
      #expect(abs(p.resolvedGrid.beats.count - old.beats.count) <= bars.count)
      continue
    }
    #expect(p.resolvedGrid.beats.map(\.sourceFrame) == old.beats.map(\.sourceFrame))
    #expect(barlines(p.resolvedGrid) == barlines(old))
  }
  // Most rounds have to get this far for the test to mean anything.
  #expect(redetected > 1000 && unlocked > 600 && dragged > 100, "\(redetected), \(unlocked), \(dragged)")
}

private struct SplitMix: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

@Test func halvingKeepsASectionInThePickup() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await longSong(dir)
  // The first downbeat is found two bars in, and the verse starts one bar before it.
  p.beatGrid = try detected([4, 4], pickup: 8, source: p.primarySource)
  p.sections = [
    SongSection(startFrame: 0, endFrame: 4000 * unit, label: "A"),
    SongSection(startFrame: 4000 * unit, endFrame: p.primarySource.frameCount, label: "B"),
  ]
  let sections = p.sections
  try p.scaleBeats(doubling: false)
  #expect(p.sections == sections)
  #expect(barlines(p.resolvedGrid) == [4000, 8000])
}

/// Where the player put bar one counts for more than a section before it, which stays in place.
@Test(arguments: [Meter.common, Meter(3, 4)])
func halvingKeepsAChosenBarOne(_ meter: Meter) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let plain = try await longSong(dir)
  let end = plain.primarySource.frameCount
  var manual = plain
  try manual.setMeter(meter)
  let bar = 2 * Int64(meter.numerator)
  let gap = manual.resolvedGrid.beats[1].sourceFrame - manual.resolvedGrid.beats[0].sourceFrame
  try manual.useManualTempo(manual.bpm, barOne: gap * bar)
  var locked = plain
  locked.beatGrid = try detected([4, 4], pickup: 8, source: plain.primarySource)
  try locked.lockBar(1, at: 8000 * unit)
  for var p in [manual, locked] {
    let one = try #require(p.resolvedGrid.beats.first { $0.barNumber == 1 }).sourceFrame
    // One bar before bar one, so halving can't have a barline on both.
    let cut = p.beatGrid?.generatorID == "manual" ? one - gap * bar / 2 : 4000 * unit
    p.sections = [
      SongSection(startFrame: 0, endFrame: cut, label: "A"),
      SongSection(startFrame: cut, endFrame: end, label: "B"),
    ]
    let start = p
    for doubling in [false, true] {
      try p.scaleBeats(doubling: doubling)
      let first = try #require(p.resolvedGrid.beats.first { $0.barNumber == 1 })
      #expect(first.sourceFrame == one && first.isDownbeat)
      #expect(p.sections == start.sections && p.grid == start.grid)
    }
  }
}

@Test func detectingAgainKeepsHalvedBarsInPlace() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let plain = try await longSong(dir)
  let grid = try detected([4, 4, 4, 4], source: plain.primarySource)
  var locked = plain
  locked.beatGrid = grid
  try locked.lockBar(2, at: 4000 * unit)
  try locked.scaleBeats(doubling: false)
  #expect(barlines(locked.resolvedGrid) == [0, 4000, 12000])
  let before = locked
  try locked.replaceGrid(grid)
  #expect(locked == before)

  var waltz = plain
  waltz.beatGrid = grid
  try waltz.setMeter(Meter(3, 4))
  waltz.sections = [
    SongSection(startFrame: 0, endFrame: 3000 * unit, label: "A"),
    SongSection(startFrame: 3000 * unit, endFrame: waltz.primarySource.frameCount, label: "B"),
  ]
  try waltz.scaleBeats(doubling: false)
  let halved = waltz
  try waltz.replaceGrid(grid)
  #expect(waltz == halved)
}

/// Every bar is half as long, so doubling adds no barline that shows it happened.
@Test func halvingGoesBackAfterShortBars() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await longSong(dir)
  p.beatGrid = try detected([2, 2, 2, 2, 2, 2], source: p.primarySource)
  try p.scaleBeats(doubling: false)
  let start = p
  for _ in 0..<2 {
    try p.scaleBeats(doubling: true)
    try p.scaleBeats(doubling: false)
    #expect(p == start)
  }
}

@Test func freeSectionsDoNotAddBarlines() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let plain = try await longSong(dir)
  var p = plain
  p.beatGrid = try detected([3, 3, 3, 3], source: p.primarySource)
  // Halfway through a bar, which doubling turns into a barline.
  p.splitAtPlayhead(4500 * unit)
  let start = p
  try p.scaleBeats(doubling: true)
  try p.scaleBeats(doubling: false)
  #expect(p == start)
  // In the pickup.
  p = plain
  p.beatGrid = try detected([4, 4, 4, 4], pickup: 3, source: p.primarySource)
  p.splitAtPlayhead(1000 * unit)
  let pickup = p
  try p.scaleBeats(doubling: true)
  try p.scaleBeats(doubling: false)
  #expect(p == pickup)
  // With a manual tempo, before and after the player has picked a meter.
  p = plain
  p.splitAtPlayhead(48000)
  for _ in 0..<2 {
    let manual = p
    try p.scaleBeats(doubling: true)
    try p.scaleBeats(doubling: false)
    #expect(p == manual)
    try p.setMeter(.common)
  }
}

/// Early versions could leave a section off the beat. Scaling isn't a reason to move it.
@Test func scalingLeavesSectionsOffTheBeat() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await longSong(dir)
  p.beatGrid = try detected([4, 4, 4, 4], source: p.primarySource)
  p.sections = [
    SongSection(startFrame: 0, endFrame: 5300 * unit, label: "A"),
    SongSection(startFrame: 5300 * unit, endFrame: p.primarySource.frameCount, label: "B"),
  ]
  (p.a, p.b, p.loop) = (0, 5300 * unit, true)
  let start = p
  for doubling in [true, false, false] {
    try p.scaleBeats(doubling: doubling)
    #expect(p.sections == start.sections && p.b == start.b)
  }
}

@Test func halvingKeepsAChosenMeter() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await longSong(dir)
  let grid = try detected([6, 6, 6, 6], source: p.primarySource)
  p.beatGrid = grid
  try p.scaleBeats(doubling: false)
  #expect(p.resolvedGrid.meter == Meter(3, 4))
  p.beatGrid = grid
  try p.setMeter(Meter(6, 4))
  try p.scaleBeats(doubling: false)
  let halved = p
  #expect(p.resolvedGrid.meter == Meter(6, 4) && barlines(p.resolvedGrid) == [0, 12000])
  try p.replaceGrid(grid)
  #expect(p == halved)
}

/// A locked bar keeps its number, however far the player dragged it from the detected one.
@Test func detectingAgainKeepsLockedBars() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let plain = try await longSong(dir)
  let grid = try detected([4, 4, 4, 4, 4, 4, 4, 4], source: plain.primarySource)
  // Bar one, or a later bar, half a bar late: where doubling the detected beats adds a barline.
  for bar in 1...3 {
    var p = plain
    p.beatGrid = grid
    try p.lockBar(bar, at: Int64(bar * 4 - 2) * 1000 * unit)
    try p.scaleBeats(doubling: true)
    let locked = p.resolvedGrid.beats.filter(\.isUserLocked)
    #expect(locked.map(\.barNumber) == [bar * 2 - 1])
    try p.replaceGrid(grid)
    #expect(p.resolvedGrid.beats.filter(\.isUserLocked) == locked)
  }
  var p = plain
  p.beatGrid = grid
  try p.lockBar(1, at: 2000 * unit)
  try p.scaleBeats(doubling: true)
  let moved = p
  #expect(barlines(p.resolvedGrid).prefix(4) == [2000, 3000, 4000, 6000])
  try p.replaceGrid(grid)
  #expect(p == moved)

  // Both of these are closest to the same detected barline.
  p = plain
  p.beatGrid = grid
  try p.scaleBeats(doubling: true)
  try p.lockBar(2, at: 3900 * unit)
  try p.lockBar(3, at: 4100 * unit)
  let start = p
  try p.replaceGrid(grid)
  #expect(p == start)
}

@Test func scaledTempoStaysInRange() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await longSong(dir)
  // 205 BPM, so twice that is more than anything else accepts.
  p.beatGrid = try detected([4, 4, 4], gap: 439, source: p.primarySource)
  let start = p
  #expect(throws: GridEditError.self) { try p.scaleBeats(doubling: true) }
  #expect(p == start)
  // Detecting again finds the faster pulse after all.
  p.beatGrid = try detected([4, 4, 4], gap: 878, source: p.primarySource)
  try p.scaleBeats(doubling: true)
  let doubled = p
  let faster = try detected([4, 4, 4], gap: 439, source: p.primarySource)
  #expect(throws: GridEditError.self) { try p.replaceGrid(faster) }
  #expect(p == doubled)
  // In range until a locked bar pulls the beats together.
  p.beatGrid = try detected([4], gap: 750, source: p.primarySource)
  try p.scaleBeats(doubling: true)
  try p.lockBar(1, at: 180 * unit)
  let locked = p
  let similar = try detected([4], gap: 480, source: p.primarySource)
  #expect(throws: GridEditError.self) { try p.replaceGrid(similar) }
  #expect(p == locked)
}

/// Uneven beats don't double to exactly twice the typical tempo, so only trying tells.
@Test func scalingBackIsAlwaysOffered() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let plain = try await longSong(dir)
  var p = plain
  p.primarySource.frameCount = 18000 * unit
  p.beatGrid = try BeatGrid.detected(
    [0, 4375, 8875, 13500].map { $0 * unit }, downbeats: [0], generator: "test",
    source: p.primarySource)
  #expect(!p.canScaleBeats(doubling: false))
  let start = p
  try p.scaleBeats(doubling: true)
  #expect(p.canScaleBeats(doubling: false))
  try p.scaleBeats(doubling: false)
  #expect(p == start)

  // 20 BPM, but a locked bar makes the beats a little slower than that.
  p = plain
  p.primarySource.frameCount = 624_000
  try p.useManualTempo(20, barOne: 0)
  try p.lockBar(2, at: 590_400)
  let slow = p
  try p.scaleBeats(doubling: true)
  #expect(p.canScaleBeats(doubling: false))
  try p.scaleBeats(doubling: false)
  #expect(p == slow)
}

/// Halving and doubling cancel out. A meter chosen after that counts the detected beats.
@Test(arguments: [3, 5, 4, 7])
func detectingAgainKeepsAMeterChosenAfterScaling(_ width: Int) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let plain = try await longSong(dir)
  let grid = try detected([4, 4, 4, 4, 4, 4], source: plain.primarySource)
  for steps in [[false, true], [false, true, true], [false, false, true], [true], [false]] {
    var p = plain
    p.beatGrid = grid
    for doubling in steps { try p.scaleBeats(doubling: doubling) }
    try p.setMeter(Meter(width, 4))
    let start = p.resolvedGrid
    for _ in 0..<2 {
      try p.replaceGrid(grid)
      #expect(p.resolvedGrid.meter == start.meter && p.resolvedGrid.meterOverridden)
      #expect(p.resolvedGrid.beats.map(\.sourceFrame) == start.beats.map(\.sourceFrame), "\(steps)")
      #expect(barlines(p.resolvedGrid) == barlines(start), "\(steps)")
    }
  }
}

@Test func scaledManualBars() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await song(dir)
  for meter in [Meter(2, 4), Meter(3, 4), Meter(6, 4), Meter(8, 4)] {
    // The first beat is three quarters of a beat in, so doubling adds one before it.
    try p.useManualTempo(120, barOne: 18000)
    try p.setMeter(meter)
    let start = p
    try p.scaleBeats(doubling: true)
    #expect(p.resolvedGrid.beats.first?.sourceFrame == 6000)
    #expect(p.resolvedGrid.meter == meter)
    try p.scaleBeats(doubling: false)
    #expect(p == start)
  }
}
