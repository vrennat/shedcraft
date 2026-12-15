import Foundation
import ShedAudio
import ShedCore
import ShedDSP

struct BeatFeatures: Sendable {
  let start, end: SourceFrame
  let chroma, bass: [Double]
  let downbeat: Bool

  static func extract(_ pcm: PCM, grid: BeatGrid, tuning: Double, progress: ProgressHandler) throws
    -> [BeatFeatures]
  {
    guard let bank = shedChromaCreate(pcm.rate, tuning) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    defer { shedChromaDestroy(bank) }
    func normalized(_ values: [Float]) -> [Double] {
      // Compress large octave doublings without promoting the noise floor.
      let peak = values.max() ?? 0
      let weights = values.map { $0 > max(0.0001, 0.09 * peak) ? pow(Double($0), 0.65) : 0 }
      let norm = sqrt(weights.reduce(0) { $0 + $1 * $1 })
      return norm > 0 ? weights.map { $0 / norm } : weights
    }
    var events = [BeatFeatures]()
    var chroma = [Float](repeating: 0, count: 12)
    var bass = chroma
    // Include any pickup before the first beat, and the final partial beat.
    var start: Int64 = 0
    var downbeat = false
    var lastReport: Int64 = 0
    try pcm.left.withUnsafeBufferPointer { l in
      try pcm.right.withUnsafeBufferPointer { r in
        for i in 0...grid.beats.count {
          try Task.checkCancellation()
          let beat = i < grid.beats.count ? grid.beats[i] : nil
          let end = beat?.sourceFrame ?? Int64(l.count)
          if start < end {
            // A sparse prediction can leave minutes between two anchors.
            // Pool chunks of at most one second and keep cancellation bounded.
            let blocks = Int64(ceil(Double(end - start) / pcm.rate))
            var full = [Float](repeating: 0, count: 12)
            var low = full
            for k in 0..<blocks {
              try Task.checkCancellation()
              let a = start + k * (end - start) / blocks
              let b = start + (k + 1) * (end - start) / blocks
              shedChromaRead(
                bank, l.baseAddress! + Int(a), r.baseAddress! + Int(a),
                b - a, &chroma, &bass)
              for j in 0..<12 {
                full[j] += chroma[j] / Float(blocks)
                low[j] += bass[j] / Float(blocks)
              }
              if b - lastReport >= Int64(pcm.rate) {
                progress(0.8 * Double(b) / Double(l.count))
                lastReport = b
              }
            }
            events.append(
              BeatFeatures(
                start: start, end: end, chroma: normalized(full),
                bass: normalized(low), downbeat: downbeat))
          }
          start = end
          downbeat = beat?.isDownbeat ?? false
        }
      }
    }
    return events
  }
}

protocol ChordRecognizer: Sendable {
  func recognize(_ beats: [BeatFeatures]) throws -> [ChordEvent]
}

struct ChordViterbiDSP: ChordRecognizer {
  private struct Template: Sendable {
    let root: Int
    let quality: String
    let notes: [Int]
    let scale: Double
  }

  private static let templates: [Template] = {
    let shapes = [
      ("maj", [0, 4, 7]), ("m", [0, 3, 7]), ("7", [0, 4, 7, 10]), ("m7", [0, 3, 7, 10]),
      ("maj7", [0, 4, 7, 11]), ("dim", [0, 3, 6]), ("m7b5", [0, 3, 6, 10]),
      ("sus4", [0, 5, 7]), ("sus2", [0, 2, 7]), ("aug", [0, 4, 8]), ("dim7", [0, 3, 6, 9]),
    ]
    return (0..<12).flatMap { root in
      shapes.map { quality, offsets in
        Template(
          root: root, quality: quality, notes: offsets.map { (root + $0) % 12 },
          scale: 1 / sqrt(Double(offsets.count)))
      }
    }
  }()

  func recognize(_ beats: [BeatFeatures]) throws -> [ChordEvent] {
    guard !beats.isEmpty else { return [] }
    let none = Self.templates.count
    var scores = [Double](repeating: 0, count: none + 1)
    var back = [UInt8]()
    back.reserveCapacity(beats.count * scores.count)
    // One change cost per beat makes the best incoming path either the previous
    // state itself or the global winner. This keeps Viterbi linear in states.
    // Chords mostly change at barlines, so changing there is cheaper.
    var best = none
    for beat in beats {
      try Task.checkCancellation()
      let change = scores[best] - (beat.downbeat ? 0.08 : 0.16)
      let winner = best
      var high = -Double.infinity
      for i in scores.indices {
        let stay = scores[i] >= change
        back.append(UInt8(stay ? i : winner))
        let emission: Double
        if i == none {
          // Flat noise scores about 0.55; a dense full mix about 0.8.
          emission = 0.62
        } else {
          let t = Self.templates[i]
          let cosine = t.notes.reduce(0.0) { $0 + beat.chroma[$1] } * t.scale
          // Spread-out chroma flatters four-note and unusual shapes.
          let rare = ["dim", "m7b5", "sus4", "sus2", "aug", "dim7"].contains(t.quality)
          emission =
            cosine + 0.12 * beat.bass[t.root] - (t.notes.count == 4 ? 0.03 : 0)
            - (rare ? 0.04 : 0)
        }
        scores[i] = (stay ? scores[i] : change) + emission
        if scores[i] > high {
          high = scores[i]
          best = i
        }
      }
    }
    var chords = [ChordEvent]()
    for i in beats.indices.reversed() {
      let beat = beats[i]
      let t = best == none ? nil : Self.templates[best]
      var bass: Int?
      if let t, let low = t.notes.first(where: { beat.bass[$0] > 0.85 }), low != t.root {
        bass = low
      }
      chords.append(
        ChordEvent(
          startFrame: beat.start, endFrame: beat.end,
          rootPitchClass: t?.root, quality: t?.quality ?? "", bassPitchClass: bass))
      best = Int(back[i * scores.count + best])
    }
    return chords.reversed()
  }
}

enum KeyEstimator {
  // Krumhansl–Kessler probe-tone profiles in tonic-relative order.
  private static let profiles = [
    [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88],
    [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17],
  ]

  static func estimate(_ beats: [BeatFeatures], chords: [ChordEvent]) -> [KeySegment] {
    var histogram = [Double](repeating: 0, count: 12)
    for (beat, chord) in zip(beats, chords) where chord.rootPitchClass != nil {
      for i in 0..<12 {
        histogram[i] += beat.chroma[i] * Double(beat.end - beat.start)
      }
    }
    func centered(_ x: [Double]) -> [Double] {
      let mean = x.reduce(0, +) / 12
      return x.map { $0 - mean }
    }
    let x = centered(histogram)
    guard let end = beats.last?.end, x.contains(where: { $0 > 0 }) else { return [] }
    var best = -Double.infinity
    var key = KeySegment(startFrame: 0, endFrame: end, tonicPitchClass: 0, isMinor: false)
    for (mode, profile) in profiles.enumerated() {
      let y = centered(profile)
      let norm = sqrt(y.reduce(0) { $0 + $1 * $1 })
      for tonic in 0..<12 {
        var score = 0.0
        for j in 0..<12 { score += x[(tonic + j) % 12] * y[j] }
        if score / norm > best {
          best = score / norm
          key.tonicPitchClass = tonic
          key.isMinor = mode == 1
        }
      }
    }
    return [key]
  }
}
