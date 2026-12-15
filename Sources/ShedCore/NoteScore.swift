/// Pitches use diatonic steps from middle C. Alter is absolute, accidental
/// is what needs printing after the signature and earlier notes in the bar.
public struct StaffPitch: Sendable {
  public let key, step, alter: Int
  public let accidental: Int?
  public let tieIn, tieOut: Bool

  public static func fifths(_ segment: KeySegment?) -> Int {
    guard let segment else { return 0 }
    let major = (segment.tonicPitchClass + (segment.isMinor ? 3 : 0)) % 12
    return [0, -5, 2, -3, 4, -1, -6, 1, -4, 3, -2, 5][major]
  }

  static func signature(_ degree: Int, _ fifths: Int) -> Int {
    let order = [3, 0, 4, 1, 5, 2, 6]
    let index = order.firstIndex(of: degree)!
    if fifths > index { return 1 }
    if fifths < index - 6 { return -1 }
    return 0
  }

  init(_ key: Int, fifths: Int, memory: inout [Int: Int], tieIn: Bool, tieOut: Bool) {
    self.key = key
    self.tieIn = tieIn
    self.tieOut = tieOut
    let pc = key % 12
    let degree =
      fifths < 0
      ? [0, 1, 1, 2, 2, 3, 4, 4, 5, 5, 6, 6][pc]
      : [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6][pc]
    // In G flat the fourth degree is C flat, spelled in the next octave.
    let cb = fifths == -6 && pc == 11
    step = (key / 12 - 5) * 7 + (cb ? 7 : degree)
    alter = cb ? -1 : pc - [0, 2, 4, 5, 7, 9, 11][degree]
    let previous = memory[step] ?? Self.signature(cb ? 0 : degree, fifths)
    accidental = tieIn || previous == alter ? nil : alter
    if !tieIn { memory[step] = alter }
  }
}

public struct NoteScore: Sendable {
  public struct Group: Sendable {
    public let slots: Range<Int>
    public let pitches: [StaffPitch]
    public let key: KeySegment?
    public let chord: ChordEvent?
    public fileprivate(set) var stemUp: Bool
    public fileprivate(set) var beam: Range<Int>?
    public var flags: Int { slots.count == 1 ? 2 : slots.count <= 3 ? 1 : 0 }
    public var dotted: Bool { [3, 6, 12].contains(slots.count) }
  }
  public struct Bar: Sendable {
    public let number: Int
    public let slots: Range<Int>
    public let groups: [Group]
  }

  public let grid: NoteGrid
  public let meter: Meter
  public let bars: [Bar]

  /// Sweep attacks and releases together so polyphonic parts use a single
  /// rhythm. A sustained pitch ties through changes of the other voices.
  public init(_ project: Project, notes: [PitchNote], range: Range<Int64>? = nil) {
    let timing = project.resolvedGrid
    let grid = NoteGrid(project)
    self.grid = grid
    meter = timing.meter
    let range = range ?? 0..<project.primarySource.frameCount
    let first = min(grid.nearest(range.lowerBound), grid.last - 1)
    let limit = max(first + 1, grid.nearest(range.upperBound))
    var starts = [Int: [Int: Int]]()
    var cuts: Set<Int> = [first, limit]
    for note in notes where note.end > range.lowerBound && note.start < range.upperBound {
      let span = grid.slots(note)
      let a = min(limit - 1, max(first, span.lowerBound))
      let b = min(limit, max(a + 1, span.upperBound))
      starts[a, default: [:]][note.key] = max(b, starts[a]?[note.key] ?? 0)
      cuts.insert(a)
      cuts.insert(b)
    }
    var numbers = [Int: Int]()
    for beat in timing.beats where beat.isDownbeat {
      let i = grid.nearest(beat.sourceFrame)
      if i >= first && i < limit {
        numbers[i] = beat.barNumber
        cuts.insert(i)
      }
    }
    var harmonies = [Int: ChordEvent]()
    for chord in project.chords
    where chord.startFrame < range.upperBound && chord.endFrame > range.lowerBound {
      let i = max(first, grid.nearest(chord.startFrame))
      harmonies[i] = chord
      cuts.insert(i)
    }
    var keys = [Int: KeySegment?]()
    for segment in project.keys {
      keys[grid.nearest(segment.startFrame)] = segment
      keys[grid.nearest(segment.endFrame)] = .some(nil)
    }
    cuts.formUnion(keys.keys.filter { $0 > first && $0 < limit })
    let stops = cuts.sorted()
    var active = [Int: Int]()
    var onsetFifths = [Int: Int]()
    var key = project.key(at: range.lowerBound)
    var memory = [Int: Int]()
    var groups = [Group]()
    var result = [Bar]()
    var barStart = first
    var number = timing.index(at: range.lowerBound).map { timing.beats[$0].barNumber } ?? 0
    for (start, end) in zip(stops, stops.dropFirst()) {
      if let n = numbers[start] {
        number = n
        memory.removeAll()
      }
      if let change = keys[start] {
        key = change
        memory.removeAll()
      }
      let attacks = starts[start] ?? [:]
      active = active.filter { $0.value > start }
      for (pitch, release) in attacks {
        active[pitch] = max(active[pitch] ?? 0, release)
        // A tie continues the same written pitch through a change of key.
        onsetFifths[pitch] = StaffPitch.fifths(key)
      }
      var i = start
      while i < end {
        let value = [16, 12, 8, 6, 4, 3, 2, 1].first { $0 <= end - i }!
        let next = i + value
        let pitches = active.keys.sorted().map { pitch in
          StaffPitch(
            pitch, fifths: onsetFifths[pitch]!, memory: &memory,
            tieIn: i != start || attacks[pitch] == nil,
            tieOut: active[pitch]! > next && starts[next]?[pitch] == nil)
        }
        let center = (pitches.first?.step ?? 0) + (pitches.last?.step ?? 0)
        groups.append(
          Group(
            slots: i..<next, pitches: pitches, key: key, chord: harmonies[i],
            stemUp: center < 12))
        i = next
      }
      if numbers[end] != nil || end == limit {
        Self.beam(&groups, grid: grid, timing: timing)
        result.append(Bar(number: number, slots: barStart..<end, groups: groups))
        barStart = end
        groups = []
      }
    }
    bars = result
  }

  private static func beam(_ groups: inout [Group], grid: NoteGrid, timing: BeatGrid) {
    func pulse(_ group: Group) -> Int? {
      let i = timing.index(at: grid.frames[group.slots.lowerBound])
      if timing.meter.denominator == 8 && timing.meter.numerator.isMultiple(of: 3),
        let i
      {
        return (timing.beats[i].beatInBar - 1) / 3
      }
      return i
    }
    var i = 0
    while i < groups.count {
      let first = groups[i]
      defer { i += 1 }
      guard first.flags > 0 && !first.pitches.isEmpty else { continue }
      let start = i
      while i + 1 < groups.count {
        let next = groups[i + 1]
        guard next.flags > 0, !next.pitches.isEmpty, pulse(first) == pulse(next),
          next.key == first.key
        else { break }
        i += 1
      }
      if i == start { continue }
      let span = start..<(i + 1)
      let steps = groups[span].flatMap { $0.pitches.map(\.step) }
      let up = steps.min()! + steps.max()! < 12
      for j in span {
        groups[j].stemUp = up
        groups[j].beam = span
      }
    }
  }
}
