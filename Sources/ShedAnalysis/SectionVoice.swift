import Foundation
import ShedCore

/// Tells apart sections that share a form letter only because the band plays
/// the same loop under them, by the tune that is sung over each one.
///
/// The segmenter letters repeats by the sound of the accompaniment. A song on
/// one chord loop gives its verses and choruses one letter, yet the voice
/// sings something else in each. Sections of one letter whose sung melodies
/// differ are split into letters of their own.
enum SectionVoice {
  /// How the split is decided; see `Tuning.standard`.
  struct Tuning: Sendable {
    /// Sections of one letter are sung alike when their match is at least this.
    var same = 0.5
    /// A split must leave more match inside the parts than between them.
    var margin = 0.12
    /// What a part counts as when it has nothing to compare inside itself.
    var alone = 0.7
    /// Letters whose sections are sung alike join at this match; above 1 never.
    var join = 0.7
    static let standard = Tuning()
  }

  /// The sung melody of one section: chroma per beat, nil where nobody sings.
  struct Melody {
    let chroma: [[Double]?]
  }

  static func melodies(_ sections: [SongSection], voice: [BeatFeatures]) -> [Melody] {
    let levels = voice.map(\.level).sorted()
    guard !levels.isEmpty else { return sections.map { _ in Melody(chroma: []) } }
    let loud = levels[Int(Double(levels.count - 1) * 0.9)]
    return sections.map { section in
      Melody(
        chroma: voice.filter { $0.start >= section.startFrame && $0.start < section.endFrame }
          .map { $0.level > 0.15 * loud ? $0.chroma : nil })
    }
  }

  /// How much alike two melodies are, from 0 to 1, allowing for a beat or two
  /// of drift in where the barline falls.
  static func match(_ a: Melody, _ b: Melody) -> Double {
    var best = 0.0
    for shift in -2...2 {
      var total = 0.0
      var counted = 0
      for i in a.chroma.indices {
        let j = i + shift
        guard b.chroma.indices.contains(j) else { continue }
        switch (a.chroma[i], b.chroma[j]) {
        case (let x?, let y?):
          counted += 1
          total += zip(x, y).reduce(0) { $0 + $1.0 * $1.1 }
        case (nil, nil): break
        default: counted += 1
        }
      }
      if counted > 0 { best = max(best, total / Double(counted)) }
    }
    // Two sections without a voice are the same by silence.
    return best
  }

  /// `match` on chroma averaged over two beats, which forgives where a note lands.
  static func smooth(_ a: Melody, _ b: Melody) -> Double {
    func pairs(_ m: Melody) -> Melody {
      Melody(
        chroma: stride(from: 0, to: m.chroma.count - 1, by: 2).map { i in
          switch (m.chroma[i], m.chroma[i + 1]) {
          case (let x?, let y?):
            let s = zip(x, y).map { $0 + $1 }
            let n = sqrt(s.reduce(0) { $0 + $1 * $1 })
            return n > 0 ? s.map { $0 / n } : nil
          case (let x?, nil): return x
          case (nil, let y?): return y
          default: return nil
          }
        })
    }
    return match(pairs(a), pairs(b))
  }

  /// Whether a section has a voice for more than a third of its beats.
  static func sung(_ melody: Melody) -> Bool {
    !melody.chroma.isEmpty && melody.chroma.filter { $0 != nil }.count * 3 > melody.chroma.count
  }

  /// New letters for `forms`, splitting where one letter's sections are sung differently.
  static func split(
    _ forms: [String], melodies: [Melody], tuning: Tuning = .standard
  ) -> [String] {
    guard forms.count == melodies.count else { return forms }
    var groups = [[Int]]()
    let letters = forms.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    for letter in letters {
      var pending = [forms.indices.filter { forms[$0] == letter }]
      while let group = pending.popLast() {
        if let (a, b) = divide(group, melodies, tuning) {
          pending += [a, b]
        } else {
          groups.append(group)
        }
      }
    }
    // Letters that sing the same tune over different accompaniment are one part.
    while tuning.join <= 1 {
      var best: (a: Int, b: Int, match: Double)?
      for a in groups.indices {
        for b in 0..<a {
          let pairs = groups[a].flatMap { i in groups[b].map { (i, $0) } }
          guard pairs.allSatisfy({ sung(melodies[$0.0]) && sung(melodies[$0.1]) }) else { continue }
          let m =
            pairs.reduce(0) { $0 + smooth(melodies[$1.0], melodies[$1.1]) } / Double(pairs.count)
          if m >= tuning.join && m > (best?.match ?? 0) { best = (a, b, m) }
        }
      }
      guard let best else { break }
      groups[best.b] += groups[best.a]
      groups.remove(at: best.a)
    }
    // Lettered by where each group first appears.
    var name = [Int: String]()
    for (n, group) in groups.map({ $0.sorted() }).sorted(by: { $0[0] < $1[0] }).enumerated() {
      let letter = String(UnicodeScalar(65 + n % 26)!)
      for i in group { name[i] = n < 26 ? letter : letter + String(1 + n / 26) }
    }
    return forms.indices.map { name[$0]! }
  }

  private static func divide(_ group: [Int], _ melodies: [Melody], _ tuning: Tuning)
    -> ([Int], [Int])?
  {
    guard group.count >= 2 else { return nil }
    var table = [[Double]](
      repeating: [Double](repeating: 1, count: group.count), count: group.count)
    var worst = (0, 1, Double.infinity)
    for i in group.indices {
      for j in group.indices where j < i {
        let m = smooth(melodies[group[i]], melodies[group[j]])
        table[i][j] = m
        table[j][i] = m
        if m < worst.2 { worst = (j, i, m) }
      }
    }
    guard worst.2 < tuning.same else { return nil }
    // Two seeds: the least alike pair; the rest join the seed they sing like more.
    var left = [worst.0]
    var right = [worst.1]
    for _ in 0..<3 {
      let seeds = (left, right)
      left = []
      right = []
      for i in group.indices {
        // A section counts as like itself, which keeps each seed with its own side.
        func mean(_ side: [Int]) -> Double {
          side.reduce(0) { $0 + table[i][$1] } / Double(side.count)
        }
        if mean(seeds.0) >= mean(seeds.1) { left.append(i) } else { right.append(i) }
      }
      if left.isEmpty || right.isEmpty { return nil }
    }
    func within(_ side: [Int]) -> Double {
      var total = 0.0
      var count = 0
      for a in side {
        for b in side where b < a {
          total += table[a][b]
          count += 1
        }
      }
      return count == 0 ? tuning.alone : total / Double(count)
    }
    var between = 0.0
    for a in left { for b in right { between += table[a][b] } }
    between /= Double(left.count * right.count)
    guard (within(left) + within(right)) / 2 - between >= tuning.margin, between < tuning.same
    else { return nil }
    return (left.map { group[$0] }, right.map { group[$0] })
  }
}
