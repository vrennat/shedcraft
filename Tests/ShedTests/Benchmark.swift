import Foundation
import ShedCore
import ShedDSP
import Testing

@testable import ShedAnalysis
@testable import ShedAudio
@testable import ShedCore

/// Scores key, chords and sections on the synthetic corpus:
/// `SHED_BENCH=dev` (seeds 0..<64) or `SHED_BENCH=held` (seeds 1000..<1064), with
/// `swift test -c release -Xswiftc -enable-testing --filter benchmark`.
private let benchSet = ProcessInfo.processInfo.environment["SHED_BENCH"]

struct Analyzed {
  let chords: [ChordEvent]
  let keys: [KeySegment]
  let sections: [SongSection]
}

/// The harmony half of the analysis on a given beat grid, four beats to a bar.
func analyzeHarmony(_ pcm: PCM, beats: [Int64], downbeats: Set<Int64>, meter: Meter) throws
  -> Analyzed
{
  var bar = 0
  var beat = 0
  let anchors = beats.map { frame in
    if downbeats.contains(frame) {
      bar += 1
      beat = 0
    }
    beat += 1
    return BeatAnchor(sourceFrame: frame, barNumber: bar, beatInBar: beat)
  }
  let grid = BeatGrid(generatorID: "bench", sourceSHA256: "", meter: meter, beats: anchors)
  let tuning = pcm.left.withUnsafeBufferPointer { l in
    pcm.right.withUnsafeBufferPointer { r in
      shedTuning(l.baseAddress!, r.baseAddress!, Int64(l.count), pcm.rate)
    }
  }
  let features = try BeatFeatures.extract(pcm, grid: grid, tuning: tuning) { _ in }
  let chords = try ChordViterbiDSP().recognize(features)
  return Analyzed(
    chords: chords, keys: KeyEstimator.estimate(features, chords: chords),
    sections: try SectionSegmenter.segment(features, meter: meter, minimumFrames: 1))
}

/// The usual weighted key score: exact 1, a fifth away 0.5, relative 0.3, parallel 0.2.
func keyScore(_ key: KeySegment?, tonic: Int, minor: Bool) -> Double {
  guard let key else { return 0 }
  let up = (key.tonicPitchClass - tonic + 12) % 12
  if key.isMinor == minor { return up == 0 ? 1 : up == 7 ? 0.5 : 0 }
  if up == (minor ? 3 : 9) { return 0.3 }
  return up == 0 ? 0.2 : 0
}

/// Matches section starts after the first within two seconds.
private func boundaryF(_ found: [Double], _ truth: [Double]) -> Double {
  var unused = found
  var hits = 0
  for time in truth {
    if let i = unused.indices.filter({ abs(unused[$0] - time) <= 2 }).first {
      unused.remove(at: i)
      hits += 1
    }
  }
  return found.isEmpty || truth.isEmpty ? 0 : 2 * Double(hits) / Double(found.count + truth.count)
}

/// Do two moments that are the same part of the form get the same letter?
private func pairwiseF(_ found: [String], _ truth: [Int]) -> Double {
  var both = 0
  var same = 0
  var claimed = 0
  for i in truth.indices {
    for j in 0..<i {
      let a = found[i] == found[j]
      let b = truth[i] == truth[j]
      if a { claimed += 1 }
      if b { same += 1 }
      if a && b { both += 1 }
    }
  }
  return claimed + same == 0 ? 0 : 2 * Double(both) / Double(claimed + same)
}

/// Compares a chart with what was composed. Frames are at `rate`.
func scores(_ found: Analyzed, against song: Song, rate: Double) -> [String: Double] {
  var scores = [String: Double]()
  // A negative tonic means the song has no single known key.
  if song.tonic >= 0 {
    let key = keyScore(found.keys.first, tonic: song.tonic, minor: song.minor)
    scores["key"] = key
    scores["keyExact"] = key == 1 ? 1 : 0
  }
  scores["kinds"] = Double(
    Set(found.chords.map { "\($0.rootPitchClass ?? -1)\($0.quality)" }).count)
  scores["sections"] = Double(found.sections.count)
  // Datasets annotate only some things; the rest goes unscored.
  if !song.sections.isEmpty {
    scores["boundaryF"] = boundaryF(
      found.sections.dropFirst().map { Double($0.startFrame) / rate },
      song.sections.dropFirst().map(\.start))
    // Sampled twice a second, which needs no beats in the truth.
    let moments = Array(stride(from: 0.25, to: song.sections.last!.end, by: 0.5))
    scores["formF"] = pairwiseF(
      moments.map { t in found.sections.last { Double($0.startFrame) / rate <= t }?.label ?? "" },
      moments.map { t in song.sections.last { $0.start <= t }?.form ?? -1 })
  }
  guard !song.chords.isEmpty else { return scores }
  var root = 0.0
  var majmin = 0.0
  var total = 0.0
  for truth in song.chords {
    total += truth.end - truth.start
    for chord in found.chords where chord.rootPitchClass == truth.root {
      let overlap = max(
        0,
        min(truth.end, Double(chord.endFrame) / rate)
          - max(truth.start, Double(chord.startFrame) / rate))
      root += overlap
      if ["maj", "7", "maj7"].contains(chord.quality) && !truth.minor
        || ["m", "m7"].contains(chord.quality) && truth.minor
      {
        majmin += overlap
      }
    }
  }
  scores["root"] = root / total
  scores["majmin"] = majmin / total
  // Runs of one chord, against the runs in the truth: 1 is right, more flickers.
  var runs = 0
  var last: String?
  for chord in found.chords {
    let name = "\(chord.rootPitchClass ?? -1) \(chord.quality)"
    if name != last { runs += 1 }
    last = name
  }
  scores["changes"] = Double(runs) / Double(song.chords.count)
  return scores
}

private func score(seed: Int) throws -> [String: Double] {
  let (song, pcm) = syntheticSong(seed: seed)
  let frames = song.beats.map { Int64(($0 * pcm.rate).rounded()) }
  let found = try analyzeHarmony(
    pcm, beats: frames, downbeats: Set(frames.indices.filter { $0 % 4 == 0 }.map { frames[$0] }),
    meter: .common)
  return scores(found, against: song, rate: pcm.rate)
}

@Test(.enabled(if: benchSet != nil))
func benchmark() async throws {
  let base = benchSet == "held" ? 1000 : 0
  let count = 64
  let results = try await withThrowingTaskGroup(of: (Int, [String: Double]).self) { group in
    for i in 0..<count {
      group.addTask { (i, try score(seed: base + i)) }
    }
    var results = [(Int, [String: Double])]()
    for try await result in group { results.append(result) }
    return results.sorted { $0.0 < $1.0 }.map(\.1)
  }
  if ProcessInfo.processInfo.environment["SHED_BENCH_EACH"] != nil {
    for (i, result) in results.enumerated() {
      print(
        "Bench song", base + i,
        result.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.2f", $0.value))" }
          .joined(separator: "  "))
    }
  }
  for metric in results[0].keys.sorted() {
    let values = results.map { $0[metric]! }
    let mean = values.reduce(0, +) / Double(count)
    let sd = sqrt(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(count - 1))
    print("Bench", benchSet!, metric, String(format: "%.3f SD %.3f n %d", mean, sd, count))
  }
}
