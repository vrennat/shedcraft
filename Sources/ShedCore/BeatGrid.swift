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
    let widths = zip(indices, indices.dropFirst()).map { $1 - $0 }.filter { (2...12).contains($0) }
    let counts = Dictionary(grouping: widths, by: { $0 }).mapValues(\.count)
    let width = counts.keys.sorted().max { counts[$0]! < counts[$1]! } ?? 4
    let meter = Meter(width, 4)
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

  public mutating func setMeter(_ value: Meter) {
    guard Meter.choices.contains(value) else { return }
    meter = value
    meterOverridden = true
    let first = beats.firstIndex { $0.barNumber == 1 } ?? 0
    var bar = 0
    var beat = 0
    for i in beats.indices {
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
      Meter.choices.contains(meter)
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
  case insufficientDownbeats

  public var errorDescription: String? {
    "The new grid cannot fit every section. Kept the previous grid."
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
      if old.meterOverridden { result.setMeter(old.meter) }
      for lock in old.beats where lock.isUserLocked {
        try result.lock(
          bar: lock.barNumber, at: lock.sourceFrame, frameCount: primarySource.frameCount)
      }
    }
    try snapSections(to: result)
    beatGrid = result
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
