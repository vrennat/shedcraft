import Foundation
import ShedCore

/// Splits a song into sections at barlines and letters the ones that return.
/// Boundaries weigh where the harmony or loudness changes and where a repeated
/// passage starts or stops, against how usual the section's length is.
enum SectionSegmenter {
  private struct Bar {
    let beat: Int
    /// The mean chroma and the loudness, compared across a possible boundary.
    let sound: [Double]
    /// Chroma at each quarter of the bar, compared between repeats.
    let quarters: [[Double]]
  }

  static func segment(_ beats: [BeatFeatures], meter: Meter, minimumFrames: Int64) throws
    -> [SongSection]
  {
    guard let end = beats.last?.end else { return [] }
    let bars = measure(beats)
    let count = bars.count
    let evidence = try evidence(bars)
    func start(_ bar: Int) -> Int64 { bar == count ? end : beats[bars[bar].beat].start }

    // A clip this short has nothing longer than four-bar parts to show.
    let short = count <= 16

    // The cheapest way to reach each barline, by sections of up to 32 bars.
    var best = [Double](repeating: -.infinity, count: count + 1)
    var back = [Int](repeating: 0, count: count + 1)
    best[0] = 0
    for j in 1...count {
      try Task.checkCancellation()
      for i in max(0, j - 32)..<j {
        let edge = i == 0 || j == count
        guard j - i >= 2 || edge, i == 0 || start(j) - start(i) >= minimumFrames,
          i == 0 || start(i) >= minimumFrames && end - start(i) >= minimumFrames
        else { continue }
        // Intros and outros come in any length.
        let penalty = short && j - i == 4 ? 0 : lengthPenalty(j - i)
        let score =
          best[i] - penalty * (edge ? 0.3 : 1) + (i == 0 ? 0 : evidence[i] - (short ? 0.65 : 0.75))
        if score > best[j] { (best[j], back[j]) = (score, i) }
      }
    }
    var cuts = [count]
    while cuts.last! > 0 { cuts.append(back[cuts.last!]) }
    cuts.reverse()

    var forms = [Range<Int>]()
    return zip(cuts, cuts.dropFirst()).map { lo, hi in
      let matches = forms.map { form in
        let length = min(form.count, hi - lo)
        return (0..<length).reduce(0) {
          $0 + similarity(bars[form.lowerBound + $1], bars[lo + $1])
        } / Double(length)
      }
      let match = matches.indices.max { matches[$0] < matches[$1] }
        .flatMap { matches[$0] >= 0.6 ? $0 : nil }
      let index = match ?? forms.count
      if match == nil { forms.append(lo..<hi) }
      let letter = String(UnicodeScalar(65 + index % 26)!)
      return SongSection(
        startFrame: beats[bars[lo].beat].start, endFrame: start(hi),
        label: index < 26 ? letter : letter + String(1 + index / 26))
    }
  }

  /// Phrases of eight or sixteen bars are the usual ones.
  private static func lengthPenalty(_ bars: Int) -> Double {
    switch bars {
    case 8, 16: 0
    case _ where bars % 4 == 0: 0.25 + 0.6 * max(0, Double(bars - 16) / 8)
    case _ where bars % 2 == 0: 0.9
    default: 1.5
    }
  }

  private static func measure(_ beats: [BeatFeatures]) -> [Bar] {
    let firsts = beats.indices.filter { $0 == 0 || beats[$0].downbeat }
    let ends = firsts.dropFirst() + [beats.count]
    let levels = zip(firsts, ends).map { a, b in
      sqrt(beats[a..<b].reduce(0) { $0 + $1.level * $1.level } / Double(b - a))
    }
    var loud = levels.sorted()[Int(Double(levels.count) * 0.95)]
    if loud == 0 { loud = 1 }
    return zip(zip(firsts, ends), levels).map { range, level in
      let (a, b) = range
      var chroma = [Double](repeating: 0, count: 12)
      for beat in beats[a..<b] {
        for j in 0..<12 { chroma[j] += beat.chroma[j] }
      }
      let norm = sqrt(chroma.reduce(0) { $0 + $1 * $1 })
      if norm > 0 { chroma = chroma.map { $0 / norm } }
      return Bar(
        beat: a, sound: chroma + [2 * max(-3, log(level / loud + 1e-4))],
        quarters: (0..<4).map { beats[a + $0 * (b - a) / 4].chroma })
    }
  }

  private static func similarity(_ a: Bar, _ b: Bar) -> Double {
    var total = 0.0
    for (x, y) in zip(a.quarters, b.quarters) {
      if x == y {
        total += 1
        continue
      }
      for j in 0..<12 { total += x[j] * y[j] }
    }
    return total / 4
  }

  /// How strongly each barline looks like the start of a section.
  private static func evidence(_ bars: [Bar]) throws -> [Double] {
    let count = bars.count
    var novelty = [Double](repeating: 0, count: count)
    var repetition = novelty
    // A checkerboard kernel: how different the four bars either side are.
    for cut in 1..<max(1, count) {
      let radius = min(cut, count - cut, 4)
      var difference = [Double](repeating: 0, count: 13)
      var weight = 0.0
      for k in 0..<radius {
        let distance = (Double(k) + 0.5) / Double(radius)
        let w = exp(-0.5 * distance * distance)
        weight += w
        for j in 0..<13 {
          difference[j] += w * (bars[cut + k].sound[j] - bars[cut - 1 - k].sound[j])
        }
      }
      let coverage = min(1, Double(radius) / Double(min(4, max(1, count / 2))))
      novelty[cut] = sqrt(coverage * difference.reduce(0) { $0 + $1 * $1 }) / weight
    }
    // At each lag, where four bars that repeat meet four that do not.
    if count >= 8 {
      for lag in 4..<(count - 3) where count - lag >= 8 {
        try Task.checkCancellation()
        let diagonal = (0..<(count - lag)).map { similarity(bars[$0], bars[$0 + lag]) }
        for i in 4...(diagonal.count - 4) {
          let step =
            abs(diagonal[i..<(i + 4)].reduce(0, +) - diagonal[(i - 4)..<i].reduce(0, +)) / 4
          for cut in [i, i + lag] { repetition[cut] = max(repetition[cut], step) }
        }
      }
    }
    // Relative to what stands out in this song.
    func scaled(_ values: [Double]) -> [Double] {
      let sorted = values.dropFirst().sorted()
      guard !sorted.isEmpty else { return values }
      let high = sorted[Int(Double(sorted.count - 1) * 0.95)]
      return values.map { min(1.5, $0 / (high + 0.3)) }
    }
    return zip(scaled(novelty), scaled(repetition)).map(+)
  }
}
