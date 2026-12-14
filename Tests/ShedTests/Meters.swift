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
  settings.mask = 3
  settings.voices.0 = ShedVoice(pitch: 0, gain: 1, offset: 0)
  settings.voices.1 = ShedVoice(pitch: 0, gain: 0, offset: 0)
  #expect(shedSend(graph, settings, 0, 1))
  render(graph, frames: 8192)

  var stems = [Float](repeating: 0, count: 4)
  var output = [Float](repeating: 0, count: 2)
  shedMeters(graph, &stems, &output)
  #expect(stems[0] > 0.3 && stems[0] < 0.7)
  #expect(stems[1] == 0 && stems[2] == 0)
  #expect(output[0] > 0.3 && output[1] > 0.3)

  var scope = [Float](repeating: 0, count: Int(ShedScopeSize))
  shedScope(graph, &scope, Int32(ShedScopeSize))
  #expect(scope.map(abs).max()! > 0.3)

  // Taking the peaks clears them.
  shedMeters(graph, &stems, &output)
  #expect(stems[0] == 0 && output[0] == 0)
}

@Test func equalizerCurveMatchesItsBands() {
  let db = EQ.response(gains: [0, 0, 6, 0, -9], rate: 48000, at: [20, 1000, 12000])
  #expect(abs(db[0]) < 0.5)
  #expect(abs(db[1] - 6) < 0.3)
  #expect(abs(db[2] + 9) < 0.3)
  #expect(EQ.response(gains: [0, 0, 0, 0, 0], rate: 48000, at: [500]) == [0])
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
