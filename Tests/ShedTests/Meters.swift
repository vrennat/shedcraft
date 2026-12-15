import Foundation
import ShedAudio
import ShedCore
import ShedDSP
import Testing

@testable import ShedApp

private func sine(_ hz: Double, amplitude: Float, rate: Double = 48000, count: Int) -> [Float] {
  (0..<count).map { amplitude * Float(sin(2 * .pi * hz * Double($0) / rate)) }
}

private func render(_ graph: OpaquePointer, frames: Int) {
  var left = [Float](repeating: 0, count: frames)
  var right = left
  shedRender(graph, &left, &right, Int32(frames))
}

@Test func metersReadStemsAfterTheirFaders() throws {
  let tone = sine(1000, amplitude: 0.5, count: 48000)
  let graph = try #require(shedCreate(48000, tone, tone, 48000))
  defer { shedDestroy(graph) }
  #expect(shedStage(graph, 0, tone, tone, 48000))
  #expect(shedStage(graph, 1, tone, tone, 48000))
  var settings = ShedSettings()
  settings.speed = 1
  settings.bpm = 120
  #expect(StemKind.allCases.count == Int(ShedStemCount))
  #expect(shedStage(graph, 4, tone, tone, 48000))
  #expect(shedStage(graph, 5, tone, tone, 48000))
  #expect(shedStage(graph, 9, tone, tone, 48000))
  #expect(!shedStage(graph, 10, tone, tone, 48000))
  settings.mask = 1 << 10
  #expect(!shedSend(graph, settings, 0, 1))
  settings.mask = 51 | (1 << 9)
  settings.targetStem = 11
  #expect(!shedSend(graph, settings, 0, 1))
  settings.targetStem = 10
  settings.voices.9.gain = 0.125
  settings.voices.4.gain = 0.25
  settings.voices.5.gain = 0.5
  settings.voices.0 = ShedVoice(pitch: 0, gain: 1, offset: 0)
  settings.voices.1 = ShedVoice(pitch: 0, gain: 0, offset: 0)
  #expect(shedSend(graph, settings, 0, 1))
  render(graph, frames: 8192)

  var stems = [Float](repeating: 0, count: Int(ShedStemCount))
  var output = [Float](repeating: 0, count: 2)
  shedMeters(graph, &stems, &output)
  #expect(stems[0] > 0.3 && stems[0] < 0.7)
  #expect(stems[4] > 0.09 && abs(stems[5] - 2 * stems[4]) < 0.001)
  #expect(abs(stems[4] - 2 * stems[9]) < 0.001)
  #expect(stems[1] == 0 && stems[2] == 0)
  #expect(output[0] > 0.3 && output[1] > 0.3)

  var scope = [Float](repeating: 0, count: Int(ShedScopeSize))
  shedScope(graph, &scope, Int32(ShedScopeSize))
  #expect(scope.map(abs).max()! > 0.3)

  // Taking the peaks clears them.
  shedMeters(graph, &stems, &output)
  #expect(stems[0] == 0 && output[0] == 0)
  shedUnstage(graph, 9)
  #expect(!shedSend(graph, settings, 0, 1))
  settings.mask = 3
  settings.targetStem = 0
  #expect(shedSend(graph, settings, 0, 1))
}

@Test func equalizerCurveMatchesItsBands() {
  let bells = [
    EQBand(slot: 0, frequency: 1000, gain: 6), EQBand(slot: 1, frequency: 12000, gain: -9),
  ]
  let db = EQ.response(of: bells, rate: 48000, at: [20, 1000, 12000])
  #expect(abs(db[0]) < 0.5)
  #expect(abs(db[1] - 6) < 0.3)
  #expect(abs(db[2] + 9) < 0.3)
  #expect(EQ.response(of: [], rate: 48000, at: [500]) == [0])
}

@Test func equalizerShapesDoWhatTheyAreNamed() {
  func response(_ kind: EQBand.Kind, gain: Float = 0, at hz: [Double]) -> [Float] {
    EQ.response(
      of: [EQBand(slot: 3, kind: kind, frequency: 1000, gain: gain, q: 0.707)], rate: 48000, at: hz)
  }
  let ends: [Double] = [30, 1000, 18000]
  let low = response(.lowShelf, gain: 6, at: ends)
  #expect(abs(low[0] - 6) < 0.2 && abs(low[1] - 3) < 0.2 && abs(low[2]) < 0.2)
  let high = response(.highShelf, gain: -6, at: ends)
  #expect(abs(high[0]) < 0.2 && abs(high[2] + 6) < 0.2)
  let lowCut = response(.lowCut, at: ends)
  #expect(lowCut[0] < -50 && abs(lowCut[1] + 3) < 0.2 && abs(lowCut[2]) < 0.2)
  let highCut = response(.highCut, at: ends)
  #expect(abs(highCut[0]) < 0.2 && highCut[2] < -40)
  #expect(response(.notch, at: [1000])[0] < -60)
}

@Test func equalizerBandsReplaceTheFiveFixedOnes() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture(1))
  p.changeBand(2) { $0.gain = 5 }
  #expect(p.bands.map(\.frequency) == [80, 250, 1000, 4000, 12000])
  #expect(p.bands[2].gain == 5 && !p.isEqualizerFlat())

  let added = p.addBand(.bell, frequency: 50000, gain: 40)
  #expect(added == 5 && p.bands.count == 6)
  #expect(p.bands[5].frequency == 20000 && p.bands[5].gain == 15)
  p.removeBand(0)
  #expect(p.addBand(.lowCut, frequency: 40, gain: 9) == 0)
  #expect(p.bands.first { $0.slot == 0 }?.gain == 0)
  while p.addBand(.bell, frequency: 500, gain: 0) != nil {}
  #expect(p.bands.count == EQBand.limit)
  try p.validate()
  let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
  #expect(copy == p)

  p.resetEqualizer()
  #expect(p.isEqualizerFlat() && p.bands.count == 5)
}

@Test func analyzerFindsATone() throws {
  let columns = Analyzer().decibels(sine(1000, amplitude: 1, count: 4096), rate: 48000)
  #expect(columns.count == Analyzer.columns)
  let loudest = try #require(columns.indices.max { columns[$0] < columns[$1] })
  #expect(abs(Analyzer.frequency(column: Double(loudest) + 0.5) - 1000) < 60)
  #expect(abs(columns[loudest]) < 2)
  #expect(Analyzer().decibels([0, 0], rate: 48000).isEmpty)
}

@Test func metersFallSteadilyAndHoldTheirPeak() {
  var meter = LevelMeter()
  meter.update(1, elapsed: 0.1)
  #expect(meter.level == 0 && meter.peak == 0 && meter.clipped)
  meter.update(0, elapsed: 0.5)
  #expect(meter.level == -13 && meter.peak == 0 && meter.clipped)
  meter.update(0, elapsed: 1)
  #expect(meter.peak < 0 && !meter.clipped)
  meter.update(0, elapsed: 10)
  #expect(meter.level == LevelMeter.floor)
}

@Test func steeperCutsFallFasterFromTheSameCorner() {
  func response(_ slope: Int) -> [Float] {
    let cut = EQBand(slot: 0, kind: .lowCut, frequency: 1000, q: 0.7071, slope: slope)
    return EQ.response(of: [cut], rate: 48000, at: [125, 1000, 8000])
  }
  for slope in EQBand.slopes {
    let db = response(slope)
    // Three octaves below the corner, then the corner itself, then the pass band.
    #expect(abs(db[0] + Float(3 * slope)) < 2.5)
    #expect(abs(db[1] + 3) < 0.3)
    #expect(abs(db[2]) < 0.2)
  }
}

@Test func bypassingKeepsTheBandsButSilencesThem() throws {
  let source = try AudioSourceRef(
    url: URL(fileURLWithPath: #filePath), hash: String(repeating: "a", count: 64),
    rate: 48000, frames: 480_000, tuning: 0)
  var project = Project(source)
  project.changeBand(0) { $0.gain = 6 }
  let bands = project.bands
  #expect(!EQ.applied(project).isEmpty)
  project.equalizerBypassed = true
  #expect(project.bands == bands && EQ.applied(project).isEmpty)
  try project.validate()
}

private final class MeterTransport: Transport {
  var renderFailed = false
  var peak: Float = 1
  var requests = [Bool]()
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool { true }
  func levels(includeScope: Bool) -> Levels? {
    requests.append(includeScope)
    return Levels(
      stems: [peak], output: [peak, peak],
      scope: includeScope ? sine(1000, amplitude: peak, count: Int(ShedScopeSize)) : [])
  }
}

@Test @MainActor func hiddenEqualizerSkipsScopeButKeepsMetersLive() async throws {
  final class Follower: MeterFollower {
    var shown = [Float]()
    func show(_ meters: Meters) { shown.append(meters.output[0].level) }
  }
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appending(path: "test.wav")
  try fixture(1).write(url)
  let player = MeterTransport()
  let s = Session(
    try await Track.open(url), url: url, player: player, recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  let follower = Follower()
  s.meters.add(follower)
  s.display(at: 1)
  #expect(s.meters.spectrum.isEmpty)
  #expect(s.meters.stems[0].clipped && follower.shown.last == 0)
  s.toggleEQ()
  s.display(at: 2)
  #expect(s.meters.spectrum.count == Analyzer.columns)
  s.toggleEQ()
  player.peak = 0
  s.display(at: 3)
  #expect(s.meters.spectrum.isEmpty)
  #expect(s.meters.stems[0].level < 0 && s.meters.output[0].peak == 0)
  #expect(follower.shown.last == s.meters.output[0].level)
  s.toggleEQ()
  s.display(at: 4)
  #expect(player.requests == [false, true, false, true])
  #expect(s.meters.spectrum.max() == -120)
}
