import Foundation
import ShedCore
import ShedDSP
import Testing
@testable import ShedAudio

@Test func drumLock() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let song = fixture(3)
  var p = try await makeProject(dir, song)
  let silence = [Float](repeating: 0, count: song.left.count)
  var clicks = silence
  for i in stride(from: 24000, through: 120000, by: 24000) {
    for k in 0..<960 { clicks[i+k] = Float(sin(2 * .pi * 1200 * Double(k) / 48000) * exp(-Double(k)/200)) }
  }
  var audio = StemAudio()
  for kind in StemKind.allCases {
    let stem = StemTrack(kind: kind, generator: "fixture", source: p.primarySource.sha256, hash: p.primarySource.sha256)
    p.stems.append(stem)
    audio[stem.id] = PCM(rate: 48000, left: kind == .drums ? clicks : silence, right: kind == .other ? song.right : silence)
  }
  for engine in [StretchEngine.signalsmith, .bungee] {
    p.engine = engine
    for speed in [0.5, 1] {
      p.speedRatio = speed
      p.semitones = 0
      let reference = try Bounce.render(song, p, loop: false, audio: audio)
      p.semitones = -3
      let shifted = try Bounce.render(song, p, loop: false, audio: audio)
      let cents = 1200 * log2(frequency(shifted.right)/440)
      print(engine, speed, cents)
      #expect(abs(cents + 300) <= 2)
      #expect(shifted.left == reference.left)
      for i in stride(from: 24000, through: 120000, by: 24000) {
        let at = Int(Double(i)/speed)
        let window = at-4800..<at+4800
        let a = try #require(reference.left[window].firstIndex { abs($0) > 0.08 })
        let b = try #require(shifted.left[window].firstIndex { abs($0) > 0.08 })
        #expect(abs(a-b) <= 48)
      }
    }
  }
}
