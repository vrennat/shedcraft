import Foundation
import ShedCore

enum SectionSegmenter {
  // Gaussian checkerboard on the beat-chroma self-similarity matrix S = XXᵀ.
  // wᵀSw = ||Xᵀw||², so evaluate just the diagonal novelty curve without
  // allocating a quadratic matrix. Opposite halves of w have opposite signs.
  static func novelty(_ beats: [BeatFeatures], at cut: Int, radius: Int) -> Double {
    let n = min(cut, beats.count - cut, radius)
    guard n > 0 else { return 0 }
    var difference = [Double](repeating: 0, count: 12)
    var weight = 0.0
    for k in 0..<n {
      let distance = (Double(k) + 0.5) / Double(n)
      let w = exp(-0.5 * distance * distance)
      weight += w
      for j in 0..<12 {
        difference[j] += w * (beats[cut + k].chroma[j] - beats[cut - 1 - k].chroma[j])
      }
    }
    let coverage = Double(n) / Double(min(radius, beats.count / 2))
    return coverage * difference.reduce(0) { $0 + $1 * $1 } / (weight * weight)
  }

  static func segment(_ beats: [BeatFeatures], meter: Meter, minimumFrames: Int64) throws
    -> [SongSection]
  {
    guard let end = beats.last?.end else { return [] }
    let bar = meter.numerator
    let minimum = beats.count >= 4 * bar ? 2 * bar : bar
    let radius = 4 * bar
    var candidates = [(index: Int, score: Double)]()
    for i in beats.indices where beats[i].downbeat && i >= minimum && beats.count - i >= minimum {
      try Task.checkCancellation()
      candidates.append((i, novelty(beats, at: i, radius: radius)))
    }

    // Only downbeats are eligible. Suppress the shoulders of a peak and
    // recurring changes of harmony inside a repeating progression.
    let scores = candidates.map(\.score).sorted()
    let median = scores.isEmpty ? 0 : scores[scores.count / 2]
    // Distinct harmony clears 0.18. A real song in one key may peak near 0.1,
    // so there a break only has to stand out against that song's strongest.
    let strongest = scores.last ?? 0
    let threshold = max(0.045, median * 1.5, min(0.18, 0.55 * strongest))
    var starts = [0]
    var lastScore = 0.0
    for i in candidates.indices {
      let (cut, score) = candidates[i]
      guard score >= threshold || (candidates.count <= 3 && score >= 0.5),
        i == 0 || score > candidates[i - 1].score,
        i + 1 == candidates.count || score >= candidates[i + 1].score,
        beats[cut].start >= minimumFrames, end - beats[cut].start >= minimumFrames
      else { continue }
      let previous = starts.last!
      if cut - previous < minimum || beats[cut].start - beats[previous].start < minimumFrames {
        guard previous != 0 && score > lastScore else { continue }
        starts.removeLast()
      }
      starts.append(cut)
      lastScore = score
    }
    starts.append(beats.count)

    // Compare corresponding beats across the full section. Fixed sampling
    // keeps the cost bounded for long sections and tolerates differing lengths.
    func similarity(_ a: Range<Int>, _ b: Range<Int>) -> Double {
      let count = min(64, a.count, b.count)
      var total = 0.0
      for i in 0..<count {
        let x = beats[a.lowerBound + i * a.count / count].chroma
        let y = beats[b.lowerBound + i * b.count / count].chroma
        if x == y {
          total += 1
          continue
        }
        for j in 0..<12 { total += x[j] * y[j] }
      }
      return total / Double(count)
    }

    var forms = [Range<Int>]()
    var sections = [SongSection]()
    for i in 1..<starts.count {
      try Task.checkCancellation()
      let lo = starts[i - 1]
      var hi = starts[i]
      // A broad peak can lead or lag a returning phrase by a bar. Prefer
      // the nearby downbeat that recovers a strong repeat of a known form.
      if i + 1 < starts.count && !forms.isEmpty {
        let next = starts[i + 1]
        let limit = next == beats.count ? end : beats[next].start
        let peak = novelty(beats, at: hi, radius: radius)
        var best = peak
        for cut in max(lo + minimum, hi - bar)...min(next - minimum, hi + bar)
        where beats[cut].downbeat {
          guard beats[cut].start - beats[lo].start >= minimumFrames,
            limit - beats[cut].start >= minimumFrames
          else { continue }
          let strength = novelty(beats, at: cut, radius: radius)
          if strength * 1.25 > best && forms.contains(where: { similarity($0, cut..<next) >= 0.82 })
          {
            hi = cut
            best = strength * 1.25
          }
        }
        starts[i] = hi
      }
      let range = lo..<hi
      let match = forms.firstIndex { similarity($0, range) >= 0.82 }
      let index = match ?? forms.count
      if match == nil { forms.append(range) }
      let letter = String(UnicodeScalar(65 + index % 26)!)
      let label = index < 26 ? letter : letter + String(1 + index / 26)
      sections.append(
        SongSection(startFrame: beats[lo].start, endFrame: beats[hi - 1].end, label: label))
    }
    return sections
  }
}
