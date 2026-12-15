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
    let degree = (root - tonic + 12) % 12
    let third = third(quality)
    return (isMinor ? minor : major).contains {
      $0[degree] != nil && (third == nil || $0[degree] == third)
    }
  }

  private static func third(_ quality: String) -> Bool? {
    ["maj", "7", "maj7"].contains(quality) ? false : ["m", "m7"].contains(quality) ? true : nil
  }

  /// The share of chorded time each key can explain. The chords are steadier
  /// evidence than the raw chroma, where a strong fifth looks like a new tonic.
  private static func chordEvidence(
    _ beats: [BeatFeatures], _ chords: [ChordEvent], tonic: Int, isMinor: Bool
  ) -> (diatonic: Double, home: Double, bass: Double) {
    var total = 0.0
    var diatonic = 0.0
    var home = 0.0
    var bass = 0.0
    for (beat, chord) in zip(beats, chords) {
      guard let root = chord.rootPitchClass else { continue }
      let length = Double(beat.end - beat.start)
      total += length
      bass += length * beat.bass[tonic]
      let degree = (root - tonic + 12) % 12
      let third = third(chord.quality)
      if fits(root: root, quality: chord.quality, tonic: tonic, isMinor: isMinor) {
        diatonic += length
      }
      if degree == 0 && (third == nil || third == isMinor) { home += length }
    }
    guard total > 0 else { return (0, 0, 0) }
    return (diatonic / total, home / total, bass / total)
  }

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
    let spread = sqrt(x.reduce(0) { $0 + $1 * $1 })
    guard let end = beats.last?.end, spread > 0 else { return [] }
    let played = chords.compactMap(\.rootPitchClass)
    var best = -Double.infinity
    var key = KeySegment(startFrame: 0, endFrame: end, tonicPitchClass: 0, isMinor: false)
    for (mode, profile) in profiles.enumerated() {
      let y = centered(profile)
      let norm = sqrt(y.reduce(0) { $0 + $1 * $1 })
      for tonic in 0..<12 {
        var correlation = 0.0
        for j in 0..<12 { correlation += x[(tonic + j) % 12] * y[j] }
        let chords = chordEvidence(beats, chords, tonic: tonic, isMinor: mode == 1)
        // Songs tend to begin and, more often, end at home.
        let edges = (played.first == tonic ? 0.5 : 0) + (played.last == tonic ? 1.0 : 0)
        let score =
          correlation / (norm * spread) + chords.diatonic + 0.8 * chords.home
          + 0.3 * chords.bass + 0.05 * edges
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
