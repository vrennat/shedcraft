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
  /// Set on a barline that doubling the beats added: which doubling it was, so that halving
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
  /// What the player did to these beats, so that detecting again can repeat it: halved them this
  /// many times, then doubled them once for each meter here. Halving goes back to the last of
  /// these meters, unless the player has set another since, which leaves nil.
  private(set) var halvings: Int?
  private(set) var doublings: [Meter?]?

  // 20 to 400 BPM is a little over four octaves.
  private static let octaves = 5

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
    doublings = doublings?.map { _ in nil }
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
    result.doublings = (doublings ?? []) + [meter]
    guard result.doublings!.count <= Self.octaves else { throw GridEditError.pulse }
    if meter == Meter(2, 4) && !meterOverridden { result.meter = .common }
    result.beats = []
    if generatorID == "manual" && beats.count > 1 {
      // A manual tempo clicks from the start of the recording.
      let gap = (beats[1].sourceFrame - beats[0].sourceFrame) / 2
      if gap > 0 && beats[0].sourceFrame >= gap {
        result.beats.append(BeatAnchor(
          sourceFrame: beats[0].sourceFrame - gap, barNumber: 0, beatInBar: 0))
      }
    }
    for (i, beat) in beats.enumerated() {
      result.beats.append(beat)
      // The last gap repeats, so the final bar can fill up.
      let next = i + 1 < beats.count ? beats[i + 1] : beat
      let gap = i + 1 < beats.count
        ? next.sourceFrame - beat.sourceFrame
        : i > 0 ? beat.sourceFrame - beats[i - 1].sourceFrame : 0
      guard gap / 2 < frameCount - beat.sourceFrame else { continue }
      guard gap > 1 else { throw GridEditError.pulse }
      result.beats.append(BeatAnchor(
        sourceFrame: beat.sourceFrame + gap / 2, barNumber: beat.barNumber, beatInBar: 0,
        isSteady: beat.isSteady && next.isSteady))
    }
    result.number(
      from: barOne, startingBarsAt: Set(beats.filter(\.isDownbeat).map(\.sourceFrame)),
      limit: result.meter.numerator)
    return result
  }

  /// Half as many beats, for a pulse detected at double speed. After doubling, this puts the
  /// earlier bars and meter back. Otherwise two bars turn into one, except that a detected 8/4
  /// becomes 4/4 and 6/4 becomes 3/4 with the same barlines. A short bar ends its pair, so one
  /// odd bar doesn't shift the rest of the song, and a barline at `sections` starts a new one.
  /// Locked bars always stay.
  func halved(sections: Set<SourceFrame>) throws -> BeatGrid {
    var result = self
    let level = doublings?.count ?? 0
    let earlier = doublings?.last ?? nil
    let undoing = earlier != nil
    let kept = undoing ? [] : sections
    let sameBars = !undoing && !meterOverridden && (meter == Meter(8, 4) || meter == Meter(6, 4))
    if let earlier { result.meter = earlier }
    if sameBars { result.meter = Meter(meter.numerator / 2, 4) }
    if level > 0 {
      result.doublings = level > 1 ? doublings?.dropLast() : nil
    } else {
      result.halvings = (halvings ?? 0) + 1
      guard result.halvings! <= Self.octaves else { throw GridEditError.pulse }
    }
    // A section can start on a barline of the pickup. If that would no longer be one, the song's
    // bars are counted from there.
    let one = beats.firstIndex { $0.barNumber == 1 } ?? 0
    let early = beats[..<one].indices.filter {
      beats[$0].isDownbeat && kept.contains(beats[$0].sourceFrame)
    }
    let fits = early.allSatisfy { (one - $0).isMultiple(of: 2 * result.meter.numerator) }
    let first = fits ? one : early[0]
    var starts = Set<SourceFrame>()
    var bars = 0, count = 0
    result.beats = beats.enumerated().compactMap { i, beat in
      guard i >= first else { return (first - i).isMultiple(of: 2) ? beat : nil }
      if beat.isDownbeat {
        let short = i > first && beats[i - 1].beatInBar < meter.numerator
        let paired = undoing ? beat.split != level : sameBars || bars == 2 || short
        if i == first || i == one || paired || beat.isUserLocked || kept.contains(beat.sourceFrame) {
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
    result.number(from: beats[first].sourceFrame, startingBarsAt: starts, limit: .max)
    return result
  }

  /// Double and halve this new prediction the way the player did with `old`.
  func scaled(like old: BeatGrid, frameCount: Int64) throws -> BeatGrid {
    var result = self
    // The same bars start a pair again: the ones nearest to those the player has now.
    let bars = beats.filter(\.isDownbeat).map(\.sourceFrame)
    var kept = Set<SourceFrame>()
    var i = 0
    for beat in old.beats where beat.isDownbeat && beat.barNumber > 0 && beat.split == nil {
      while i + 1 < bars.count
        && abs(bars[i + 1] - beat.sourceFrame) <= abs(bars[i] - beat.sourceFrame) { i += 1 }
      if i < bars.count { kept.insert(bars[i]) }
    }
    // Halving and doubling cancel out once a meter chosen later has replaced their bars.
    let halvings = old.halvings ?? 0, doublings = old.doublings ?? []
    let replaced = doublings.filter { $0 == nil }.count
    let cancelled = min(halvings, replaced)
    for _ in cancelled..<halvings { result = try result.halved(sections: kept) }
    for i in cancelled..<doublings.count {
      result = try result.doubled(frameCount: frameCount)
      if i < replaced { result.setMeter(old.meter) }
    }
    return result
  }

  /// The bar that starts within a quarter of a beat of this frame.
  func bar(near frame: SourceFrame) -> Int? {
    let i = index(at: frame) ?? 0
    guard i + 1 < beats.count else { return nil }
    let gap = beats[i + 1].sourceFrame - beats[i].sourceFrame
    return beats[i...(i + 1)].first {
      $0.isDownbeat && $0.barNumber > 0 && abs($0.sourceFrame - frame) <= gap / 4
    }?.barNumber
  }

  private var barOne: SourceFrame {
    (beats.first { $0.barNumber == 1 } ?? beats[0]).sourceFrame
  }

  /// Number the beats again, with bar one at `one`. A bar ends at the next start, or once it
  /// holds `limit` beats.
  private mutating func number(
    from one: SourceFrame, startingBarsAt starts: Set<SourceFrame>, limit: Int
  ) {
    let first = beats.firstIndex { $0.sourceFrame == one } ?? 0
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
        if !starting { beats[i].split = doublings?.count }
        bar += 1
        beat = 0
      }
      beat += 1
      beats[i].barNumber = bar
      beats[i].beatInBar = beat
    }
  }

  /// The mean of the beat gaps near the median. The median alone snaps to the
  /// beat model's 20 ms steps, and the plain mean follows missed or extra beats.
  public func typicalBPM(rate: Double) -> Double? {
    guard beats.count > 1 else { return nil }
    let gaps = zip(beats, beats.dropFirst()).map { $1.sourceFrame - $0.sourceFrame }.sorted()
    let median = Double(gaps[gaps.count / 2])
    let steady = gaps.filter { abs(Double($0) - median) <= 0.15 * median }
    let mean = Double(steady.reduce(0, +)) / Double(max(1, steady.count))
    return mean > 0 ? 60 * rate / mean : nil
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
      Meter.choices.contains(meter), (0...Self.octaves).contains(halvings ?? 0),
      (doublings ?? []).count <= Self.octaves,
      (doublings ?? []).allSatisfy({ $0.map(Meter.choices.contains) ?? true })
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
        b.split.map({ b.isDownbeat && $0 > 0 && $0 <= doublings?.count ?? 0 }) ?? true,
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

  /// The range that a manual tempo can have.
  private func checkTempo(of grid: BeatGrid) throws {
    guard let tempo = grid.typicalBPM(rate: primarySource.sampleRate) else { return }
    guard (20...400).contains(tempo) else { throw GridEditError.pulse }
  }

  // Apply to the live project after analysis. Fail atomically if the new
  // prediction cannot represent a locked bar. Never discard a user's lock.
  public mutating func replaceGrid(_ prediction: BeatGrid) throws {
    var result = prediction
    try result.validate(for: primarySource)
    if let old = beatGrid {
      if old.meterOverridden { result.setMeter(old.meter) }
      // A manual tempo says nothing about the beats that detection finds.
      let scaled = result.generatorID != "manual" && old.generatorID != "manual"
        && (old.halvings != nil || old.doublings != nil)
      if scaled { result = try result.scaled(like: old, frameCount: primarySource.frameCount) }
      let locks = old.beats.filter(\.isUserLocked)
      for lock in locks {
        // A locked bar can split a pair, so later bars may have had other numbers.
        let bar = scaled ? result.bar(near: lock.sourceFrame) : nil
        try result.lock(
          bar: bar ?? lock.barNumber, at: lock.sourceFrame, frameCount: primarySource.frameCount)
      }
      // Two locks can come out at the same bar.
      guard result.beats.filter(\.isUserLocked).map(\.sourceFrame) == locks.map(\.sourceFrame)
      else { throw CocoaError(.fileReadCorruptFile) }
      if scaled { try checkTempo(of: result) }
    }
    try snapSections(to: result)
    beatGrid = result
  }

  /// Double or halve the beats when the pulse is at the wrong speed for the song. Sections and
  /// locked bars stay where they are.
  public mutating func scaleBeats(doubling: Bool) throws {
    var next = self
    if resolvedGrid.generatorID == "manual" {
      next.bpm = doubling ? bpm * 2 : bpm / 2
      guard (20...400).contains(next.bpm) else { throw GridEditError.pulse }
    }
    if let old = beatGrid {
      let grid = try doubling
        ? old.doubled(frameCount: primarySource.frameCount)
        : old.halved(sections: Set(sections.dropFirst().map(\.startFrame)))
      try checkTempo(of: grid)
      try grid.validate(for: primarySource)
      next.beatGrid = grid
    }
    self = next
  }

  /// Trying is the only way to tell: the typical tempo of uneven beats doesn't exactly double.
  public func canScaleBeats(doubling: Bool) -> Bool {
    var copy = self
    return (try? copy.scaleBeats(doubling: doubling)) != nil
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
