import Foundation

@testable import ShedAudio

/// Songs composed here, so their chords, key, form and beats are exact and no
/// copyrighted audio is needed. `syntheticSong` plays one with additive tones,
/// fast enough to run hundreds; `Render.swift` plays it on sampled instruments.
struct Song {
  enum Part: CaseIterable { case keys, bass, lead, drums }
  struct Note {
    let part: Part
    let midi: Int
    let start, length: Double
    let velocity: Int
  }
  struct Chord: Codable {
    let start, end: Double
    let root: Int
    let minor: Bool
  }
  struct Section: Codable {
    let start, end: Double
    let form: Int
  }
  let bpm: Double
  let tonic: Int
  let minor: Bool
  let beats: [Double]
  let chords: [Chord]
  let sections: [Section]
  let notes: [Note]
}

/// SplitMix64, so a seed gives the same song on every run.
struct Random: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// A chord as semitones above the tonic and its intervals, one per bar.
private typealias Bar = (Int, [Int])
private let maj = [0, 4, 7]
private let minorTriad = [0, 3, 7]
private let dom = [0, 4, 7, 10]
private let min7 = [0, 3, 7, 10]
private let maj7 = [0, 4, 7, 11]

private struct Style {
  let minor: Bool
  let scale: [Int]
  let verse, chorus, bridge: [Bar]
}

private let major = [0, 2, 4, 5, 7, 9, 11]
private let aeolian = [0, 2, 3, 5, 7, 8, 10]
private let dorian = [0, 2, 3, 5, 7, 9, 10]
private let mixolydian = [0, 2, 4, 5, 7, 9, 10]

private let styles: [Style] = [
  // I V vi IV, then I vi IV V.
  Style(
    minor: false, scale: major, verse: [(0, maj), (9, minorTriad), (5, maj), (7, maj)],
    chorus: [(0, maj), (7, maj), (9, minorTriad), (5, maj)],
    bridge: [(2, minorTriad), (7, maj), (4, minorTriad), (9, minorTriad)]),
  // Starts off the tonic, as much dance pop does.
  Style(
    minor: false, scale: major, verse: [(9, minorTriad), (5, maj), (0, maj), (7, maj)],
    chorus: [(5, maj), (7, maj), (4, minorTriad), (9, minorTriad)],
    bridge: [(2, min7), (7, dom), (0, maj7), (0, maj7)]),
  Style(
    minor: true, scale: aeolian, verse: [(0, minorTriad), (8, maj), (10, maj), (0, minorTriad)],
    chorus: [(0, minorTriad), (10, maj), (3, maj), (8, maj)],
    bridge: [(5, minorTriad), (0, minorTriad), (8, maj), (7, maj)]),
  Style(
    minor: true, scale: aeolian,
    verse: [(0, minorTriad), (0, minorTriad), (5, minorTriad), (0, minorTriad)],
    chorus: [(8, maj), (10, maj), (0, minorTriad), (0, minorTriad)],
    bridge: [(3, maj), (10, maj), (5, minorTriad), (7, maj)]),
  // Mixolydian rock.
  Style(
    minor: false, scale: mixolydian, verse: [(0, maj), (10, maj), (5, maj), (0, maj)],
    chorus: [(5, maj), (0, maj), (10, maj), (0, maj)],
    bridge: [(7, minorTriad), (5, maj), (7, minorTriad), (5, maj)]),
  // A modal tune: eight bars of one chord, the bridge a half step up.
  Style(
    minor: true, scale: dorian,
    verse: Array(repeating: (0, min7), count: 8),
    chorus: Array(repeating: (0, min7), count: 8),
    bridge: Array(repeating: (1, min7), count: 8)),
  Style(
    minor: false, scale: major, verse: [(2, min7), (7, dom), (0, maj7), (9, min7)],
    chorus: [(0, maj7), (9, min7), (2, min7), (7, dom)],
    bridge: [(5, maj7), (4, min7), (2, min7), (7, dom)]),
  Style(
    minor: true, scale: aeolian, verse: [(0, minorTriad), (10, maj), (8, maj), (7, maj)],
    chorus: [(8, maj), (3, maj), (10, maj), (0, minorTriad)],
    bridge: [(5, minorTriad), (7, maj), (0, minorTriad), (0, minorTriad)]),
]

/// Sections of verse (0), chorus (1) and bridge (2), sometimes with an intro and
/// outro (3) and of 4 to 16 bars. The chorus is louder in only half the songs,
/// so form has to be heard from more than volume. Seeds below 1000 are for
/// tuning; report changes against 1000 and up too.
func compose(seed: Int) -> Song {
  var rng = Random(state: UInt64(seed) &* 0x2545_F491_4F6C_DD1D &+ 1)
  let style = styles[seed % styles.count]
  let tonic = Int.random(in: 0..<12, using: &rng)
  let bpm = Double(Int.random(in: 76...168, using: &rng))
  let beat = 60 / bpm
  var forms = [
    [0, 1, 0, 1, 2, 1], [0, 0, 1, 0, 1, 2, 1, 1], [1, 0, 1, 0, 1, 1], [0, 1, 0, 1, 2, 0, 1],
  ].randomElement(using: &rng)!
  var lengths = (0..<3).map { _ in [8, 8, 8, 16].randomElement(using: &rng)! }
  lengths[2] = [4, 8, 8, 12].randomElement(using: &rng)!
  lengths.append([2, 4, 8].randomElement(using: &rng)!)
  if Bool.random(using: &rng) { forms.insert(3, at: 0) }
  if Bool.random(using: &rng) { forms.append(3) }
  var bars = [(Bar, Int)]()
  // The bar each section starts at, and the end.
  var starts = [0]
  for form in forms {
    let loop = [style.verse, style.chorus, style.bridge, style.verse][form]
    for i in 0..<lengths[form] { bars.append((loop[i % loop.count], form)) }
    starts.append(bars.count)
  }
  var notes = [Song.Note]()
  func play(_ part: Song.Part, _ midi: Int, at beats: Double, for length: Double, _ velocity: Int) {
    notes.append(
      .init(
        part: part, midi: midi, start: beats * beat, length: length * beat,
        velocity: min(127, max(1, velocity + Int.random(in: -8...8, using: &rng)))))
  }

  // How each section comps, so verse and chorus differ in more than harmony.
  let comping = (0..<4).map { _ in Int.random(in: 0..<3, using: &rng) }
  var loud = [78, 100, 88, 74]
  if Bool.random(using: &rng) {
    loud = (0..<4).map { _ in Int.random(in: 84...96, using: &rng) }
  }
  var chords = [Song.Chord]()
  for (bar, entry) in bars.enumerated() {
    let (degree, intervals) = entry.0
    let form = entry.1
    let root = (tonic + degree) % 12
    let start = Double(bar * 4)
    let minor = intervals.contains(3)
    if let last = chords.last, last.root == root, last.minor == minor {
      chords[chords.count - 1] = .init(
        start: last.start, end: (start + 4) * beat, root: root, minor: minor)
    } else {
      chords.append(.init(start: start * beat, end: (start + 4) * beat, root: root, minor: minor))
    }
    // Voice the chord between G3 and F#4, in whatever inversion that gives.
    let voicing = intervals.map { 55 + (root + $0 - 55 % 12 + 24) % 12 }.sorted()
    switch comping[form] {
    case 0:
      for note in voicing { play(.keys, note, at: start, for: 3.9, loud[form] - 8) }
    case 1:
      for k in 0..<4 {
        for note in voicing { play(.keys, note, at: start + Double(k), for: 0.75, loud[form] - 12) }
      }
    default:
      for k in 0..<8 {
        play(.keys, voicing[k % voicing.count], at: start + Double(k) / 2, for: 0.9, loud[form] - 6)
      }
    }
    // Root on the downbeat, then fifths, octaves and passing tones.
    let low = 28 + (root + 8) % 12
    for k in 0..<4 {
      let offset =
        k == 0
        ? 0
        : [0, 0, 7, 12, intervals[1], Bool.random(using: &rng) ? 2 : -2].randomElement(using: &rng)!
      play(.bass, low + offset, at: start + Double(k), for: 0.875, loud[form])
    }
    // Eighth notes: mostly chord tones, otherwise anything in the scale.
    for k in 0..<8 where form != 3 && Double.random(in: 0..<1, using: &rng) < 0.6 {
      let pitch =
        Double.random(in: 0..<1, using: &rng) < 0.6
        ? root + intervals.randomElement(using: &rng)!
        : tonic + style.scale.randomElement(using: &rng)!
      play(
        .lead, 67 + (pitch - 67 % 12 + 24) % 12, at: start + Double(k) / 2, for: 0.5,
        loud[form] - 4)
    }
    // General MIDI: kick 36, snare 38, closed hat 42, ride 51, crash 49.
    for k in 0..<4 {
      play(.drums, k % 2 == 0 ? 36 : 38, at: start + Double(k), for: 0.25, loud[form])
      for half in [0.0, 0.5] {
        play(.drums, form == 1 ? 51 : 42, at: start + Double(k) + half, for: 0.25, loud[form] - 30)
      }
    }
    if starts.contains(bar) && form == 1 { play(.drums, 49, at: start, for: 2, 96) }
  }
  return Song(
    bpm: bpm, tonic: tonic, minor: style.minor,
    beats: (0..<bars.count * 4).map { Double($0) * beat }, chords: chords,
    sections: forms.indices.map {
      .init(
        start: Double(starts[$0] * 4) * beat, end: Double(starts[$0 + 1] * 4) * beat,
        form: forms[$0])
    },
    notes: notes)
}

/// The score as overtone-rich tones standing in for the bass and instrument
/// stems, with drum bleed, noise and detuning.
func syntheticSong(seed: Int) -> (score: Song, pcm: PCM) {
  let score = compose(seed: seed)
  var rng = Random(state: UInt64(seed) &+ 7)
  let rate = 22050.0
  let cents = Double.random(in: -50...50, using: &rng)
  let rolloff = Double.random(in: 0.8...1.8, using: &rng)
  let melody = Double.random(in: 0.5...1.4, using: &rng)
  let bleed = Float.random(in: 0.02...0.09, using: &rng)
  let beat = 60 / score.bpm
  var samples = [Float](repeating: 0, count: Int((score.beats.last! + beat) * rate))
  func hiss() -> Float {
    Float(Int64(truncatingIfNeeded: rng.next() >> 40) - 0x80_0000) / 0x80_0000
  }

  for note in score.notes {
    let a = Int(note.start * rate)
    guard note.part != .drums else {
      guard note.midi == 36 || note.midi == 38 else { continue }
      for i in 0..<min(Int(rate * 0.12), samples.count - a) {
        let env = Float(exp(-Double(i) / (rate * 0.03)))
        samples[a + i] +=
          note.midi == 36
          ? bleed * 2 * env * Float(sin(2 * Double.pi * 52 * Double(i) / rate))
          : bleed * env * hiss()
      }
      continue
    }
    let b = min(samples.count, a + Int(note.length * rate))
    guard a < b else { continue }
    let hz = 440 * exp2((Double(note.midi - 69) + cents / 100) / 12)
    let gain =
      Double(note.velocity) / 100
      * (note.part == .bass ? 0.14 : note.part == .lead ? 0.08 * melody : 0.075)
    let decay = note.part == .keys && note.length > 2 * beat ? 0.6 : 2.0
    for k in 1...8 where hz * Double(k) < rate * 0.45 {
      let amp = gain / pow(Double(k), note.part == .keys ? rolloff : 1.4)
      let step = 2 * Double.pi * hz * Double(k) / rate
      var phase = Double(k)
      // Upper partials die away sooner than the fundamental.
      let fall = exp(-decay * (1 + 0.25 * Double(k - 1)) / rate)
      var env = 1.0
      for i in a..<b {
        let attack = min(1, Double(i - a) / (rate * 0.008))
        let release = min(1, Double(b - i) / (rate * 0.01))
        samples[i] += Float(amp * env * attack * release * sin(phase))
        phase += step
        env *= fall
      }
    }
  }
  for i in samples.indices { samples[i] += 0.004 * hiss() }
  return (score, PCM(rate: rate, left: samples, right: samples))
}
