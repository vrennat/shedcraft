import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

@Test(arguments: [72.0, 97, 120, 143])
func tempoFromClicks(bpm: Double) throws {
  let rate = 44100.0
  let start = 0.5
  var samples = [Float](repeating: 0, count: Int(rate * 40))
  var beat = 0
  var time = start
  while time < 39 {
    let first = Int(time * rate)
    let gain: Float = beat % 4 == 0 ? 0.9 : 0.4
    for k in 0..<2000 {
      samples[first + k] =
        gain * exp(-Float(k) / 300) * sin(Float(k) * 2 * .pi * 90 / Float(rate))
    }
    beat += 1
    time = start + Double(beat) * 60 / bpm
  }
  let result = try #require(TempoEstimate.find(PCM(rate: rate, left: samples, right: samples)))
  #expect(abs(result.bpm - bpm) < 0.2)
  // Bar one lands on an accented beat, within 30 ms.
  let bar = 4 * 60 / bpm
  let error = (Double(result.barOne) / rate - start).remainder(dividingBy: bar)
  #expect(abs(error) < 0.03, "offset \(error)")
}

@Test func noTempoInSilence() {
  let quiet = [Float](repeating: 0, count: 441000)
  #expect(TempoEstimate.find(PCM(rate: 44100, left: quiet, right: quiet)) == nil)
}

/// The beat model places beats 20 ms apart, so no single gap can say 113 BPM.
@Test(arguments: [97.0, 113, 136, 171])
func detectedTempoReadoutAveragesTheGaps(bpm: Double) throws {
  let rate = 44100.0
  var frames = (0..<200).map { Int64(((Double($0) * 60 / bpm / 0.02).rounded() * 0.02 * rate)) }
  // A missed beat and a doubled one must not move the readout.
  frames.remove(at: 50)
  frames.insert((frames[120] + frames[121]) / 2, at: 121)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data().write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  let source = try AudioSourceRef(
    url: url, hash: "test", rate: rate, frames: frames[frames.count - 1] + 1, tuning: 0)
  let grid = try BeatGrid.detected(frames, downbeats: [], generator: "test", source: source)
  let found = try #require(grid.typicalBPM(rate: rate))
  #expect(abs(found - bpm) < 0.3, "read \(found)")
}
