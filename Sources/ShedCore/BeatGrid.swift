import Foundation

public struct Meter: Codable, Equatable, Hashable, Sendable {
  public let numerator, denominator: Int
  public init(_ numerator: Int, _ denominator: Int) {
    self.numerator = numerator
    self.denominator = denominator
  }
  public static let common = Meter(4, 4)
  public static let choices = (2...12).map { Meter($0, 4) } + [6, 7, 9, 12].map { Meter($0, 8) }

  func pickup(_ distance: Int) -> Int {
    (numerator - distance % numerator) % numerator + 1
  }
}

public struct BeatAnchor: Codable, Equatable, Sendable {
  public fileprivate(set) var sourceFrame: SourceFrame
  public fileprivate(set) var barNumber, beatInBar: Int
  public fileprivate(set) var isUserLocked = false
  /// Set on a barline that doubling the beats added: the octave it came with, so halving
  /// removes it again.
  fileprivate var split: Int?
  /// Set only where detection found no steady pulse, so most projects omit it.
  private var unsteady: Bool?
  /// False where the beat is a guess, too loose to click along to. Bars still
  /// count through it to keep the chart and sections in place.
  public fileprivate(set) var isSteady: Bool {
    get { unsteady != true }
    set { unsteady = newValue ? nil : true }
  }
  public var isDownbeat: Bool { beatInBar == 1 }

  init(sourceFrame: SourceFrame, barNumber: Int, beatInBar: Int, isSteady: Bool = true) {
    self.sourceFrame = sourceFrame
    self.barNumber = barNumber
    self.beatInBar = beatInBar
    self.isSteady = isSteady
  }
}

public struct BeatGrid: Codable, Equatable, Sendable {
  public let generatorID, sourceSHA256: String
  public private(set) var meter: Meter
  public private(set) var meterOverridden = false
  public private(set) var beats: [BeatAnchor]
  /// How many times the player doubled detected beats, or halved them if negative. Detecting
  /// again keeps that choice. Absent otherwise, and in a manual grid.
  fileprivate(set) var octave: Int?

  // 20 to 400 BPM is a little over four.
  private static let octaves = -5...5

  private static func manualInterval(_ project: Project) -> Double {
    project.primarySource.sampleRate * 60 / project.bpm
  }

  // Schema 1's grid is bar one. Extend the click backwards through pickups.
  static func manual(_ project: Project, meter: Meter) -> BeatGrid {
    let source = project.primarySource
    let step = manualInterval(project)
    let first = -Int(floor(Double(project.grid) / step))
    let last = Int(ceil(Double(source.frameCount - project.grid) / step))
    let beats = (first..<last).compactMap { k -> BeatAnchor? in
      let frame = project.grid + Int64((Double(k) * step).rounded())
      guard frame >= 0, frame < source.frameCount else { return nil }
      let beat = (k % meter.numerator + meter.numerator) % meter.numerator
      return BeatAnchor(
        sourceFrame: frame, barNumber: max(0, (k - beat) / meter.numerator + 1),
        beatInBar: beat + 1)
    }
    return BeatGrid(generatorID: "manual", sourceSHA256: source.sha256, meter: meter, beats: beats)
  }

  public static func detected(
    _ frames: [SourceFrame], downbeats: [SourceFrame], unsteady: Set<SourceFrame> = [],
    generator: String, source: AudioSourceRef
  ) throws -> BeatGrid {
    let starts = Set(downbeats)
    guard !frames.isEmpty, starts.isSubset(of: Set(frames)) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let indices = frames.indices.filter { starts.contains(frames[$0]) }
    let meter = commonMeter(barsAt: indices)
    let width = meter.numerator
    let first = indices.first ?? 0
    var bar = 0
    var beat = 0
    let beats = frames.enumerated().map { i, frame in
      if starts.contains(frame) || (starts.isEmpty && i % width == 0) {
        bar += 1
        beat = 0
      }
      beat += 1
      return BeatAnchor(
        sourceFrame: frame, barNumber: bar, beatInBar: i < first ? meter.pickup(first - i) : beat,
        isSteady: !unsteady.contains(frame))
    }
    let result = BeatGrid(
      generatorID: generator, sourceSHA256: source.sha256,
      meter: meter, beats: beats)
    try result.validate(for: source)
    return result
  }

  /// The most common bar length.
  private static func commonMeter(barsAt indices: [Int]) -> Meter {
    let widths = zip(indices, indices.dropFirst()).map { $1 - $0 }.filter { (2...12).contains($0) }
    let counts = Dictionary(grouping: widths, by: { $0 }).mapValues(\.count)
    return Meter(counts.keys.sorted().max { counts[$0]! < counts[$1]! } ?? 4, 4)
  }

  public mutating func setMeter(_ value: Meter) {
    guard Meter.choices.contains(value) else { return }
    meter = value
    meterOverridden = true
    let first = beats.firstIndex { $0.barNumber == 1 } ?? 0
    var bar = 0
    var beat = 0
    for i in beats.indices {
      beats[i].split = nil
      if i < first {
        beats[i].beatInBar = value.pickup(first - i)
        continue
      }
      if i == first || beat == value.numerator || beats[i].isUserLocked {
        bar += 1
        beat = 0
      }
      beat += 1
      beats[i].barNumber = bar
      beats[i].beatInBar = beat
    }
  }

  /// Twice as many beats, for a pulse detected at half speed. Barlines stay where they are.
  /// A detected 2/4 becomes 4/4. Any other meter stays, so each bar turns into two.
  func doubled(frameCount: Int64) throws -> BeatGrid {
    var result = self
    if meter == Meter(2, 4) && !meterOverridden { result.meter = .common }
    result.beats = []
    for (i, beat) in beats.enumerated() {
      result.beats.append(beat)
      // The last gap repeats, so the final bar can fill up.
      let next = i + 1 < beats.count ? beats[i + 1] : beat
      let gap = i + 1 < beats.count
        ? next.sourceFrame - beat.sourceFrame
        : i > 0 ? beat.sourceFrame - beats[i - 1].sourceFrame : 0
      let middle = beat.sourceFrame + gap / 2
      guard middle < frameCount else { continue }
      guard gap > 1 else { throw GridEditError.pulse }
      result.beats.append(BeatAnchor(
        sourceFrame: middle, barNumber: beat.barNumber, beatInBar: 0,
        isSteady: beat.isSteady && next.isSteady))
    }
    try result.shiftOctave(by: 1)
    let starts = Set(beats.filter(\.isDownbeat).map(\.sourceFrame))
    result.number(startingBarsAt: starts, limit: result.meter.numerator)
    return result
  }

  /// Half as many beats, for a pulse detected at double speed. After doubling, this puts the
  /// earlier bars and meter back. Otherwise 8/4 becomes 4/4 and 6/4 becomes 3/4 with the
  /// same barlines, and any other meter stays, so two bars turn into one. A short bar ends its
  /// pair, so one odd bar doesn't shift the rest of the song. Locked bars and barlines at `kept`
  /// always start a bar.
  func halved(keeping kept: Set<SourceFrame>) throws -> BeatGrid {
    var result = self
    let level = octave ?? 0
    // Setting the meter forgets which barlines doubling added.
    let undoing = level > 0 && (!meterOverridden || beats.contains { $0.split == level })
    let sameBars = !undoing && (meter == Meter(8, 4) || meter == Meter(6, 4))
    if sameBars { result.meter = Meter(meter.numerator / 2, 4) }
    let first = beats.firstIndex { $0.barNumber == 1 } ?? 0
    var starts = Set<SourceFrame>()
    var bars = 0, count = 0
    result.beats = beats.enumerated().compactMap { i, beat in
      guard i >= first else { return (first - i).isMultiple(of: 2) ? beat : nil }
      if beat.isDownbeat {
        let short = i > first && beats[i - 1].beatInBar < meter.numerator
        let paired = undoing ? beat.split != level : sameBars || bars == 2 || short
        if i == first || paired || beat.isUserLocked || kept.contains(beat.sourceFrame) {
          starts.insert(beat.sourceFrame)
          bars = 0
          count = 0
        }
        bars += 1
      }
      count += 1
      guard !count.isMultiple(of: 2) else { return nil }
      var beat = beat
      if beat.split == level { beat.split = nil }
      return beat
    }
    guard result.beats.count > 1 else { throw GridEditError.pulse }
    try result.shiftOctave(by: -1)
    if undoing && !meterOverridden {
      result.meter = Self.commonMeter(barsAt: result.beats.indices.filter {
        starts.contains(result.beats[$0].sourceFrame)
      })
    }
    result.number(startingBarsAt: starts, limit: .max)
    return result
  }

  private mutating func shiftOctave(by step: Int) throws {
    guard generatorID != "manual" else { return }
    let next = (octave ?? 0) + step
    guard Self.octaves.contains(next) else { throw GridEditError.pulse }
    octave = next == 0 ? nil : next
  }

  /// Number the beats again from the same bar one. A bar ends at the next start, or once it
  /// holds `limit` beats.
  private mutating func number(startingBarsAt starts: Set<SourceFrame>, limit: Int) {
    let first = beats.firstIndex { $0.barNumber == 1 } ?? 0
    var bar = 0
    var beat = 0
    for i in beats.indices {
      if i < first {
        beats[i].barNumber = 0
        beats[i].beatInBar = meter.pickup(first - i)
        continue
      }
      let starting = i == first || starts.contains(beats[i].sourceFrame)
      if starting || beat == limit {
        if !starting { beats[i].split = octave }
        bar += 1
        beat = 0
      }
      beat += 1
      beats[i].barNumber = bar
      beats[i].beatInBar = beat
    }
  }

  // Only the spans touching the lock change. On an open side stop at the
  // nearest usable barline to preserve tempo changes elsewhere in the song.
  public mutating func lock(bar: Int, at frame: SourceFrame, frameCount: Int64) throws {
    guard bar > 0, let i = beats.firstIndex(where: { $0.barNumber == bar && $0.isDownbeat }),
      frame >= 0, frame < frameCount
    else { throw CocoaError(.fileReadCorruptFile) }
    let before = beats[..<i]
    let after = beats[(i + 1)...]
    let left =
      before.lastIndex(where: \.isUserLocked)
      ?? before.indices.last {
        beats[$0].isDownbeat && frame - beats[$0].sourceFrame >= Int64(i - $0)
      }
      ?? 0
    let right =
      after.firstIndex(where: \.isUserLocked)
      ?? after.indices.first {
        beats[$0].isDownbeat && beats[$0].sourceFrame - frame >= Int64($0 - i)
      }
      ?? beats.count - 1
    guard i == left || frame - beats[left].sourceFrame >= Int64(i - left),
      i == right || beats[right].sourceFrame - frame >= Int64(right - i)
    else { throw CocoaError(.fileReadCorruptFile) }
    beats[i].sourceFrame = frame
    beats[i].isUserLocked = true
    interpolate(left, i)
    interpolate(i, right)
    // The beats around a lock are where the player put them.
    for j in left...right { beats[j].isSteady = true }
  }

  private mutating func interpolate(_ a: Int, _ b: Int) {
    guard b > a + 1 else { return }
    let start = beats[a].sourceFrame
    let distance = beats[b].sourceFrame - start
    let count = Int64(b - a)
    for j in (a + 1)..<b {
      let k = Int64(j - a)
      beats[j].sourceFrame =
        start + (distance / count) * k + ((distance % count) * k + count / 2) / count
    }
  }

  public func adjacentBar(from frame: SourceFrame, forward: Bool, in project: Project)
    -> SourceFrame
  {
    if project.beatGrid == nil {
      // Schema 1 relative stepping preserves the offset into a beat.
      let width = Self.manualInterval(project) * Double(meter.numerator)
      return frame + Int64(width.rounded()) * (forward ? 1 : -1)
    }
    if forward {
      return beats.first { $0.isDownbeat && $0.sourceFrame > frame }?.sourceFrame
        ?? project.primarySource.frameCount - 1
    }
    return beats.last { $0.isDownbeat && $0.sourceFrame < frame }?.sourceFrame ?? 0
  }

  public func index(at frame: SourceFrame) -> Int? {
    var lo = 0
    var hi = beats.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if beats[mid].sourceFrame <= frame { lo = mid + 1 } else { hi = mid }
    }
    return lo == 0 ? nil : lo - 1
  }

  func validate(for source: AudioSourceRef) throws {
    guard !generatorID.isEmpty, sourceSHA256 == source.sha256, !beats.isEmpty,
      Meter.choices.contains(meter), Self.octaves.contains(octave ?? 0)
    else { throw CocoaError(.fileReadCorruptFile) }
    var frame: Int64 = -1
    var bar = 0
    var beat = 0
    let first = beats.firstIndex { $0.barNumber == 1 } ?? beats.count
    for (i, b) in beats.enumerated() {
      guard b.sourceFrame > frame, b.sourceFrame < source.frameCount, b.beatInBar > 0,
        b.barNumber >= 0,
        b.barNumber != 0 || b.beatInBar == meter.pickup(first - i),
        !(meterOverridden || generatorID == "manual") || b.beatInBar <= meter.numerator,
        !b.isUserLocked || (b.isDownbeat && b.barNumber > 0),
        (bar == 0 && b.barNumber == 0)
          || (b.isDownbeat ? b.barNumber == bar + 1 : b.barNumber == bar && b.beatInBar == beat + 1)
      else { throw CocoaError(.fileReadCorruptFile) }
      frame = b.sourceFrame
      beat = b.beatInBar
      bar = b.barNumber
    }
    guard bar > 0 else { throw CocoaError(.fileReadCorruptFile) }
  }
}

public enum GridEditError: LocalizedError {
  case insufficientDownbeats, pulse

  public var errorDescription: String? {
    switch self {
    case .insufficientDownbeats: "The new grid cannot fit every section. Kept the previous grid."
    case .pulse: "The beats can’t be changed any further."
    }
  }
}

extension Project {
  public var resolvedGrid: BeatGrid { beatGrid ?? .manual(self, meter: .common) }

  // Reserve enough loopable spans for later sections before choosing the
  // nearest downbeat for each shared edge. Fail before changing the project.
  private mutating func snapSections(to grid: BeatGrid, following old: BeatGrid? = nil) throws {
    guard sections.count > 1, manualSectionLayout != true else { return }
    let before = self
    let cuts = grid.beats.filter(\.isDownbeat).map(\.sourceFrame)
    let minimum = minimumLoopFrames
    var latest = [Int]()
    var limit = primarySource.frameCount
    var index = cuts.count
    for _ in sections.dropFirst() {
      while index > 0 && limit - cuts[index - 1] < minimum { index -= 1 }
      guard index > 0, cuts[index - 1] >= minimum else {
        throw GridEditError.insufficientDownbeats
      }
      index -= 1
      latest.append(index)
      limit = cuts[index]
    }

    index = 0
    for (i, last) in zip(sections.indices.dropFirst(), latest.reversed()) {
      var target = sections[i].startFrame
      // Dragging a lock moves the same beats, including interpolated ones.
      if let old, let j = old.index(at: target), old.beats[j].sourceFrame == target {
        target = grid.beats[j].sourceFrame
      }
      let earliest = sections[i - 1].startFrame + minimum
      while index < last && cuts[index] < earliest { index += 1 }
      while index < last && abs(cuts[index + 1] - target) < abs(cuts[index] - target) {
        index += 1
      }
      sections[i - 1].endFrame = cuts[index]
      sections[i].startFrame = cuts[index]
      index += 1
    }
    followSectionLoops(from: before)
  }

  public mutating func setMeter(_ meter: Meter) throws {
    var next = resolvedGrid
    next.setMeter(meter)
    try snapSections(to: next)
    beatGrid = next
  }

  public mutating func lockBar(_ bar: Int, at frame: SourceFrame) throws {
    let old = resolvedGrid
    var next = old
    try next.lock(bar: bar, at: frame, frameCount: primarySource.frameCount)
    try snapSections(to: next, following: old)
    beatGrid = next
  }

  // Apply to the live project after analysis. Fail atomically if the new
  // prediction cannot represent a locked bar. Never discard a user's lock.
  public mutating func replaceGrid(_ prediction: BeatGrid) throws {
    var result = prediction
    try result.validate(for: primarySource)
    if let old = beatGrid {
      if result.generatorID != "manual" {
        let octave = old.octave ?? 0
        for _ in 0..<abs(octave) { result = try scaled(result, doubling: octave > 0) }
      }
      if old.meterOverridden { result.setMeter(old.meter) }
      for lock in old.beats where lock.isUserLocked {
        try result.lock(
          bar: lock.barNumber, at: lock.sourceFrame, frameCount: primarySource.frameCount)
      }
    }
    try snapSections(to: result)
    beatGrid = result
  }

  private func scaled(_ grid: BeatGrid, doubling: Bool) throws -> BeatGrid {
    try doubling
      ? grid.doubled(frameCount: primarySource.frameCount)
      : grid.halved(keeping: Set(sections.map(\.startFrame)))
  }

  /// Double or halve the beats when the pulse is at the wrong speed for the song. Sections and
  /// locked bars stay where they are.
  public mutating func scaleBeats(doubling: Bool) throws {
    var next = self
    let grid = try scaled(resolvedGrid, doubling: doubling)
    if grid.generatorID == "manual" {
      next.bpm = doubling ? bpm * 2 : bpm / 2
      guard (20...400).contains(next.bpm) else { throw GridEditError.pulse }
    }
    try grid.validate(for: primarySource)
    try next.snapSections(to: grid)
    next.beatGrid = grid
    self = next
  }

  public mutating func useManualTempo(_ tempo: Double, barOne: SourceFrame) throws {
    guard (20...400).contains(tempo), barOne >= 0, barOne < primarySource.frameCount
    else { throw CocoaError(.fileReadCorruptFile) }
    var next = self
    next.bpm = tempo
    next.grid = barOne
    if let old = beatGrid {
      try next.replaceGrid(.manual(next, meter: old.meter))
    } else if next.sections.count > 1 {
      try next.snapSections(to: next.resolvedGrid)
    }
    self = next
  }
}
