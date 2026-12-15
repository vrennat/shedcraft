import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedAnalysis

struct BarlineTests {
  // Downbeat logits per beat, from a list of strong and weak positions.
  private func strength(_ count: Int, _ strong: Set<Int>, _ weak: Set<Int> = []) -> [Float] {
    (0..<count).map { strong.contains($0) ? 10 : weak.contains($0) ? 4 : -9 }
  }

  @Test func halfBarsStayInTheMeter() {
    let logits = strength(24, [0, 4, 8, 12, 16, 20], [2, 6, 10, 14, 18, 22])
    #expect(BeatThis.barlines(logits, meter: 4) == [0, 4, 8, 12, 16, 20])
    #expect(BeatThis.meter(Array(stride(from: 0, to: 24, by: 2))) == 2)
    #expect(BeatThis.meter([0, 4, 6, 8, 10, 12, 16]) == 4)
  }

  @Test func pickupAndOddBarSurvive() {
    #expect(BeatThis.barlines(strength(14, [1, 5, 9, 13]), meter: 4) == [1, 5, 9, 13])
    let odd = strength(30, [0, 4, 8, 10, 14, 18, 22, 26])
    #expect(BeatThis.barlines(odd, meter: 4) == [0, 4, 8, 10, 14, 18, 22, 26])
  }

  // Barlines are chosen from the downbeat logit at each beat, so picking must
  // read it at the beat's frame: two beats a second here, bars from beat 2.
  @Test func pickReadsStrengthAtEachBeat() {
    var beats = [Float](repeating: -9, count: 1000)
    var down = beats
    for k in 0..<40 {
      beats[25 * k] = 5
      if k % 4 == 2 { down[25 * k] = k == 22 ? -1 : 5 }
    }
    let found = BeatThis.pick((beats, down), rate: 50, length: 1000)
    #expect(found.downbeats == stride(from: 2, to: 40, by: 4).map { Int64(25 * $0) })
  }

  @Test func secondPassOutvotesAWeakWindow() throws {
    let mel = (0..<3000).flatMap { [Float](repeating: $0 == 100 ? 1 : 0, count: 128) }
    var calls = 0
    // The first pass marks every frame weakly; the shifted pass disagrees.
    let (beats, _) = try BeatThis.ensemble(mel, progress: { _ in }) { chunk in
      calls += 1
      let value: Float = calls <= 3 ? 2 : -8
      return ([Float](repeating: value, count: 1500), [Float](repeating: value, count: 1500))
    }
    #expect(beats.count == 3000 && beats.allSatisfy { $0 == -3 })
  }

  @Test func chordsReadSeparatedBassAndOther() throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let silence = [Float](repeating: 0, count: 80)
    try PCM(rate: 8000, left: silence, right: silence).write(url, pcm24: true)
    let source = try AudioSourceRef(
      url: url, hash: String(repeating: "a", count: 64), rate: 8000, frames: 80, tuning: 0)
    func stem(_ kind: StemKind, _ level: Float) throws -> StemAsset {
      let channel = [Float](repeating: level, count: 80)
      return try StemAsset(
        PCM(rate: 8000, left: channel, right: channel), kind: kind, generator: "test",
        source: source)
    }
    let all = try [stem(.drums, 0.5), stem(.bass, 0.25), stem(.other, 0.125)]
    let mix = try #require(AnalysisActor.harmony(all, source: source))
    #expect(mix.left.allSatisfy { abs($0 - 0.375) < 0.001 })
    #expect(AnalysisActor.harmony(Array(all.prefix(2)), source: source) == nil)
  }
}
