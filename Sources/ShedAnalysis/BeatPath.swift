import Foundation

/// Turns the network's beat evidence into one continuous pulse. Picking its
/// peaks alone drops every beat it is unsure of, and switches between half and
/// double time wherever its preference does. This finds the best sequence of
/// beats for the whole song instead, so a weak beat is inferred from its
/// neighbours. Times are frames of evidence, 50 a second.
struct BeatPath {
  /// What a change of tempo costs, per unit of log period.
  var stiffness: Float = 30
  /// Evidence is clipped so no single beat, or missing beat, decides a passage.
  var floor: Float = -3
  var ceiling: Float = 4

  /// Shortest and longest beats considered: 300 and 40 BPM.
  static let periods = 10...75
  /// Every beat of a song stays within one octave of tempo, which leaves no
  /// room to change between half and double time.
  static let octave = 2.0

  func decode(_ logits: [Float]) throws -> [Int] {
    // Infer beats between the ones heard, not through silence around the song,
    // where every beat costs and a slower pulse would win.
    guard let start = logits.firstIndex(where: { $0 > 0 }),
      let end = logits.lastIndex(where: { $0 > 0 })
    else { return [] }
    let evidence = logits[start...end].map { min(ceiling, max(floor, $0)) }
    var best: (score: Float, beats: [Int]) = (-.infinity, [])
    var shortest = Double(Self.periods.lowerBound)
    while shortest * Self.octave <= Double(Self.periods.upperBound) * 1.001 {
      try Task.checkCancellation()
      let band = Int((shortest - 1e-9).rounded(.up))...Int(shortest * Self.octave + 1e-9)
      let found = follow(evidence, periods: band)
      if found.score > best.score { best = found }
      shortest *= cbrt(2)
    }
    let beats = best.beats.map { start + $0 }
    let heard = beats.indices.filter { Self.peak(logits, beats[$0]) > 0 }
    guard let first = heard.first, let last = heard.last else { return [] }
    return Array(beats[first...last])
  }

  /// The strongest evidence within two frames of a beat.
  static func peak(_ logits: [Float], _ beat: Int) -> Float {
    logits[max(0, beat - 2)...min(logits.count - 1, beat + 2)].max()!
  }

  /// Average evidence below which a passage has no usable pulse. On annotated
  /// songs only about one such beat in seven was right, no better than chance.
  static let clear: Float = 0.5
  /// Shorter dips keep their beats. Their neighbours still place them, and a
  /// metronome that skips a beat or two is worse than one that carries on.
  static let shortestLoss = 8

  /// Indices of beats in passages where the network mostly heard no pulse.
  /// Each beat is judged with the four on either side of it.
  static func unsteady(_ beats: [Int], in logits: [Float]) -> [Int] {
    let chance = beats.map { 1 / (1 + exp(-peak(logits, $0))) }
    let lost = beats.indices.map { i in
      let near = chance[max(0, i - 4)...min(beats.count - 1, i + 4)]
      return near.reduce(0, +) / Float(near.count) < clear
    }
    var result = [Int]()
    var start = 0
    for i in 0...lost.count where i == lost.count || !lost[i] {
      if i - start >= shortestLoss { result += start..<i }
      start = i + 1
    }
    return result
  }

  /// Viterbi over the time of a beat and the period that led to it.
  private func follow(_ evidence: [Float], periods: ClosedRange<Int>)
    -> (score: Float, beats: [Int])
  {
    let count = evidence.count
    let width = periods.count
    guard count > 0 else { return (-.infinity, []) }
    let change = periods.flatMap { to in
      periods.map { from in -stiffness * abs(Float(log(Double(to) / Double(from)))) }
    }
    var score = [Float](repeating: 0, count: count * width)
    var back = [UInt8](repeating: 0, count: count * width)
    score.withUnsafeMutableBufferPointer { score in
      for t in 0..<count {
        for k in 0..<width {
          let before = t - periods.lowerBound - k
          var value: Float = 0
          if before >= 0 {
            value = -.infinity
            for j in 0..<width {
              let candidate = score[before * width + j] + change[k * width + j]
              if candidate > value {
                value = candidate
                back[t * width + k] = UInt8(j)
              }
            }
          }
          score[t * width + k] = value + evidence[t]
        }
      }
    }
    // A song can only end on a beat whose next one falls past the end.
    let ends = (max(0, count - periods.upperBound) * width..<score.count).filter {
      $0 / width + periods.lowerBound + $0 % width >= count
    }
    var state = ends.max { score[$0] < score[$1] }!
    let total = score[state]
    var beats = [Int]()
    while true {
      let t = state / width
      let k = state % width
      beats.append(t)
      let before = t - periods.lowerBound - k
      guard before >= 0 else { break }
      state = before * width + Int(back[state])
    }
    return (total, beats.reversed())
  }
}
