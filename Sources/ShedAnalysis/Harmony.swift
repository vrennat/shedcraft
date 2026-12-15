import Foundation
import ShedAudio
import ShedCore
import ShedDSP

struct BeatFeatures: Sendable {
  let start, end: SourceFrame
  let chroma, bass: [Double]
  let downbeat: Bool
  /// Root mean square of the audio.
  let level: Double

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
            var power = 0.0
            for i in Int(start)..<min(l.count, Int(end)) {
              let mono = Double(l[i] + r[i]) / 2
              power += mono * mono
            }
            events.append(
              BeatFeatures(
                start: start, end: end, chroma: normalized(full), bass: normalized(low),
                downbeat: downbeat, level: sqrt(power / Double(end - start))))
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

  /// Decodes twice: the chords of the first pass give a key, and the second
  /// leans toward that key where the sound is ambiguous.
  func recognize(_ beats: [BeatFeatures]) throws -> [ChordEvent] {
    let first = try decode(beats, key: nil)
    guard let key = KeyEstimator.estimate(beats, chords: first).first else { return first }
    return try decode(beats, key: key)
  }

  private func decode(_ beats: [BeatFeatures], key: KeySegment?) throws -> [ChordEvent] {
    guard !beats.isEmpty else { return [] }
    let priors = Self.templates.map { t -> Double in
      // Spread-out chroma flatters unusual shapes.
      let rare = ["dim", "m7b5", "sus4", "sus2", "aug", "dim7"].contains(t.quality) ? 0.09 : 0
      let fits =
        key.map {
          KeyEstimator.fits(
            root: t.root, quality: t.quality, tonic: $0.tonicPitchClass, isMinor: $0.isMinor)
        } ?? false
      return (fits ? 0.04 : 0) - rare
    }
    let none = Self.templates.count
    var scores = [Double](repeating: 0, count: none + 1)
    var back = [UInt8]()
    back.reserveCapacity(beats.count * scores.count)
    // One change cost per beat makes the best incoming path either the previous
    // state itself or the global winner. This keeps Viterbi linear in states.
    // Chords mostly change at barlines, then halfway through a bar.
    var best = none
    var inBar = 0
    for beat in beats {
      try Task.checkCancellation()
      if beat.downbeat { inBar = 0 }
      let change = scores[best] - (beat.downbeat ? 0.12 : inBar == 2 ? 0.22 : 0.3)
      inBar += 1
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
          emission = cosine + 0.1 * beat.bass[t.root] + priors[i]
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
  // Albrecht and Shanahan's (2013) key profiles, in tonic-relative order.
  private static let profiles = [
    [0.238, 0.006, 0.111, 0.006, 0.137, 0.094, 0.016, 0.214, 0.009, 0.080, 0.008, 0.081],
    [0.220, 0.006, 0.104, 0.123, 0.019, 0.103, 0.012, 0.214, 0.062, 0.022, 0.061, 0.052],
  ]

  // The degrees a key uses, as semitones above its tonic with a minor third or
  // not. Each mode borrows freely from a second set: major keys the flat
  // seventh, minor keys the raised sixth and seventh.
  private static let major: [[Int: Bool]] = [
    [0: false, 2: true, 4: true, 5: false, 7: false, 9: true],
    [10: false],
  ]
  private static let minor: [[Int: Bool]] = [
    [0: true, 3: false, 5: true, 7: true, 8: false, 10: false],
    [5: false, 7: false],
  ]

  /// Whether the key's scale has this chord. Shapes without a third fit on
  /// their root alone.
  static func fits(root: Int, quality: String, tonic: Int, isMinor: Bool) -> Bool {
    fits(degree: (root - tonic + 12) % 12, third: third(quality), isMinor: isMinor)
  }

  private static func fits(degree: Int, third: Bool?, isMinor: Bool) -> Bool {
    (isMinor ? minor : major).contains {
      $0[degree] != nil && (third == nil || $0[degree] == third)
    }
  }

  private static func third(_ quality: String) -> Bool? {
    ["maj", "7", "maj7"].contains(quality) ? false : ["m", "m7"].contains(quality) ? true : nil
  }

  // Weights of a softmax over the 24 keys, fitted on composed and rendered test
  // songs, on band mixes from the AAM dataset and on the odd-numbered halves of
  // the GiantSteps key and Schubert Winterreise datasets. The even-numbered halves are for scoring. The pairs
  // are indexed major, minor; notes and degrees are counted from the tonic.
  private static let profileWeight = 2.81
  private static let diatonicWeight = 1.92
  private static let homeWeight = 3.30
  private static let tonicBassWeight = 0.51
  private static let firstWeight = 0.41
  private static let lastWeight = 0.81
  private static let bias = [0.07, -0.07]
  private static let chromaWeights = [
    [3.10, -1.85, -4.53, 0.48, 3.26, 2.82, -5.31, 1.78, 0.52, 1.30, -8.54, 1.82],
    [2.48, 0.77, 2.45, 0.38, -2.23, -7.24, 1.13, -3.38, -0.22, -3.15, 3.91, 4.09],
  ]
  private static let bassWeights = [
    [-1.92, -0.15, -1.30, -0.28, -0.79, 0.22, -1.10, 0.01, -0.73, 0.92, 2.76, -1.72],
    [1.67, 2.47, -2.21, -0.09, -0.01, 0.21, -3.00, 0.52, 3.10, 0.38, 0.23, 0.16],
  ]
  // Per degree above the tonic: chords with a major third, a minor one, neither.
  private static let chordWeights: [[[Double]]] = [
    [
      [-0.53, 0.67, -0.65],
      [-0.32, 0.15, 0.11],
      [0.25, 0.06, 0.00],
      [-0.39, 0.14, 0.09],
      [-0.33, -0.59, 0.08],
      [-0.02, -0.30, -0.63],
      [0.23, -0.05, -0.01],
      [1.09, -0.72, 0.17],
      [0.18, 0.26, 0.02],
      [0.35, 0.17, 0.13],
      [0.94, -0.07, -0.11],
      [0.02, -0.89, 0.17],
    ],
    [
      [1.82, 0.73, -0.37],
      [-0.33, 2.71, -0.11],
      [-0.13, -1.06, -0.11],
      [-2.05, -0.19, 0.17],
      [-0.06, -0.55, 0.04],
      [-1.69, -0.23, 0.17],
      [-0.32, 0.33, -0.07],
      [0.31, -0.16, 0.39],
      [0.22, -0.50, 0.74],
      [-0.03, 0.82, -0.19],
      [0.24, -1.21, 0.08],
      [-0.05, 0.31, -0.10],
    ],
  ]

  static func estimate(_ beats: [BeatFeatures], chords: [ChordEvent]) -> [KeySegment] {
    // Only chorded time counts: drums and silence say nothing about the key.
    var histogram = [Double](repeating: 0, count: 12)
    var low = histogram
    var time = 0.0
    var sounds = [Int: Double]()  // root * 3 + third
    for (beat, chord) in zip(beats, chords) {
      guard let root = chord.rootPitchClass else { continue }
      let length = Double(beat.end - beat.start)
      time += length
      let kind = third(chord.quality).map { $0 ? 1 : 0 } ?? 2
      sounds[root * 3 + kind, default: 0] += length
      for i in 0..<12 {
        histogram[i] += beat.chroma[i] * length
        low[i] += beat.bass[i] * length
      }
    }
    func centered(_ x: [Double]) -> [Double] {
      let mean = x.reduce(0, +) / 12
      return x.map { $0 - mean }
    }
    let x = centered(histogram)
    let spread = sqrt(x.reduce(0) { $0 + $1 * $1 })
    guard let end = beats.last?.end, spread > 0, time > 0 else { return [] }
    let sum = histogram.reduce(0, +)
    histogram = histogram.map { $0 / sum }
    low = low.map { $0 / time }
    let played = chords.compactMap(\.rootPitchClass)
    var best = -Double.infinity
    var key = KeySegment(startFrame: 0, endFrame: end, tonicPitchClass: 0, isMinor: false)
    for (mode, profile) in profiles.enumerated() {
      let y = centered(profile)
      let norm = sqrt(y.reduce(0) { $0 + $1 * $1 })
      for tonic in 0..<12 {
        var correlation = 0.0
        var notes = 0.0
        for j in 0..<12 {
          let i = (tonic + j) % 12
          correlation += x[i] * y[j]
          notes += chromaWeights[mode][j] * histogram[i] + bassWeights[mode][j] * low[i]
        }
        var diatonic = 0.0
        var home = 0.0
        var degrees = 0.0
        for (sound, length) in sounds {
          let root = sound / 3
          let kind = sound % 3
          let degree = (root - tonic + 12) % 12
          let third: Bool? = kind == 2 ? nil : kind == 1
          if fits(degree: degree, third: third, isMinor: mode == 1) { diatonic += length }
          if degree == 0 && (third == nil || third == (mode == 1)) { home += length }
          degrees += chordWeights[mode][degree][kind] * length
        }
        var score =
          profileWeight * correlation / (norm * spread) + tonicBassWeight * low[tonic]
        score += (diatonicWeight * diatonic + homeWeight * home + degrees) / time
        score += bias[mode] + notes
        // Songs tend to begin and end at home.
        if played.first == tonic { score += firstWeight }
        if played.last == tonic { score += lastWeight }
        if score > best {
          best = score
          key.tonicPitchClass = tonic
          key.isMinor = mode == 1
        }
      }
    }
    return [key]
  }
}
