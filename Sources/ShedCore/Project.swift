import Foundation

public enum SourceAccessError: Error {
  case reselect
}

public struct AudioSourceRef: Codable, Equatable, Sendable {
  public var name: String
  public var bookmark: Data
  public var securityScoped: Bool
  public var sha256: String
  public var sampleRate: Double
  public var frameCount: Int64
  public var detectedTuningCents: Double
  public init(url: URL, hash: String, rate: Double, frames: Int64, tuning: Double) throws {
    try self.init(url: url, hash: hash, rate: rate, frames: frames, tuning: tuning) {
      try url.bookmarkData(options: $0)
    }
  }

  init(
    url: URL, hash: String, rate: Double, frames: Int64, tuning: Double,
    create: (URL.BookmarkCreationOptions) throws -> Data
  ) throws {
    name = url.lastPathComponent
    do {
      bookmark = try create([
        .withSecurityScope, .securityScopeAllowOnlyReadAccess,
      ])
      securityScoped = true
    } catch {
      bookmark = try create(.withoutImplicitSecurityScope)
      securityScoped = false
    }
    sha256 = hash
    sampleRate = rate
    frameCount = frames
    detectedTuningCents = tuning
  }
  public func withSource<T>(_ body: (URL, Bool) async throws -> T) async throws -> T {
    var stale = false
    let options: URL.BookmarkResolutionOptions =
      securityScoped
      ? [.withSecurityScope, .withoutUI, .withoutMounting]
      : [.withoutImplicitStartAccessing, .withoutUI, .withoutMounting]
    guard
      let url = try? URL(
        resolvingBookmarkData: bookmark, options: options,
        relativeTo: nil, bookmarkDataIsStale: &stale), url.isFileURL
    else { throw SourceAccessError.reselect }
    let accessed = securityScoped && url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    guard !securityScoped || accessed, FileManager.default.isReadableFile(atPath: url.path)
    else { throw SourceAccessError.reselect }
    return try await body(url, stale)
  }
}

public struct Marker: Codable, Equatable, Sendable, Identifiable {
  public enum Tier: String, Codable, CaseIterable, Sendable { case section, bar, beat }
  public var id = UUID()
  public var tier: Tier
  public var label: String
  public var sourceFrame: SourceFrame
  public init(_ tier: Tier, _ label: String, _ frame: SourceFrame) {
    self.tier = tier
    self.label = label
    sourceFrame = frame
  }
}

public struct SavedLoop: Codable, Equatable, Sendable, Identifiable {
  public var id = UUID()
  public var name: String
  public var a, b: SourceFrame
  public init(_ name: String, _ a: SourceFrame, _ b: SourceFrame) {
    self.name = name
    self.a = a
    self.b = b
  }
}
public enum ChannelMode: Int, Codable, CaseIterable, Sendable {
  case stereo, mono, left, right, side
  public var title: String {
    ["Stereo", "Mono sum", "Left only", "Right only", "Center cancel"][rawValue]
  }
}
public struct PracticeConfig: Codable, Equatable, Sendable {
  public var target: StemKind?
  public var holdBeats = 1.5
  public var countIn = 2
  public init() {}
}

public struct Project: Codable, Equatable, Sendable {
  public var schemaVersion = 1
  public var id = UUID()
  public var primarySource: AudioSourceRef
  public var speedRatio = 1.0, cents = 0.0, bpm = 120.0
  public var semitones = 0, countIn = 0
  public var snap = false, metronome = false, loop = false, trainer = false
  public var anchor: SourceFrame = 0, grid: SourceFrame = 0, a: SourceFrame = 0, b: SourceFrame
  public var step = 5, passes = 3, target = 100
  public var engine = StretchEngine.signalsmith
  public var practice: PracticeConfig?
  public var resolvedPractice: PracticeConfig {
    if let practice { return practice }
    var config = PracticeConfig()
    let muted = stems.filter(\.isMuted)
    if muted.count == 1 { config.target = muted[0].kind }
    return config
  }
  public var originalMix: Bool?
  public var stems = [StemTrack]()
  public var mode = ChannelMode.stereo
  public var eq = [Float](repeating: 0, count: 5)
  public var chartOrigin: ChartOrigin?
  public var beatGrid: BeatGrid?
  public var sections = [SongSection]()
  public var chords = [ChordEvent]()
  public var keys = [KeySegment]()
  public var chordDisplayMode = ChordDisplayMode.concert
  public var markers = [Marker]()
  public var savedLoops = [SavedLoop]()
  public var pitch: Double {
    Double(semitones) + (snap ? -primarySource.detectedTuningCents : cents) / 100
  }
  public init(_ source: AudioSourceRef) {
    primarySource = source
    b = source.frameCount
  }
  public var minimumLoopFrames: Int64 {
    Int64(ceil(primarySource.sampleRate / 20))
  }
  public func validLoop(_ a: Int64, _ b: Int64) -> Bool {
    a >= 0 && b > a && b <= primarySource.frameCount && b - a >= minimumLoopFrames
  }
  // Schema 1 predates the 50 ms minimum. Keep diskState unchanged for
  // conflict checks and expand old regions only in the editable copy.
  public mutating func expandLegacyLoops() {
    let n = primarySource.frameCount
    let width = minimumLoopFrames
    if n < width {
      loop = false
      a = 0
      b = n
      return
    }
    if b - a < width {
      a = min(a, n - width)
      b = a + width
    }
    for i in savedLoops.indices where savedLoops[i].b - savedLoops[i].a < width {
      savedLoops[i].a = min(savedLoops[i].a, n - width)
      savedLoops[i].b = savedLoops[i].a + width
    }
  }

  public func validate() throws { try validate(readingLegacy: false) }
  func validate(readingLegacy: Bool) throws {
    let n = primarySource.frameCount
    func valid(_ start: Int64, _ end: Int64) -> Bool { start >= 0 && start < end && end <= n }
    guard schemaVersion == 1, (8000...384000).contains(primarySource.sampleRate),
      n > 0, !primarySource.bookmark.isEmpty, primarySource.sha256.count == 64,
      primarySource.sha256.allSatisfy({ $0.isHexDigit }),
      Set(stems.map(\.kind)).count == stems.count, Set(stems.map(\.id)).count == stems.count,
      stems.allSatisfy({
        (-96...12).contains($0.gainDB) && (-n...n).contains($0.alignmentOffsetFrames)
          && $0.sourceSHA256 == primarySource.sha256 && $0.wavSHA256.count == 64
          && $0.wavSHA256.allSatisfy(\.isHexDigit)
          && (!$0.octaveUpMonitor || $0.kind == .bass)
      }),
      Set(markers.map(\.id)).count == markers.count,
      Set(savedLoops.map(\.id)).count == savedLoops.count,
      (-50...50).contains(primarySource.detectedTuningCents),
      (readingLegacy && valid(a, b)) || validLoop(a, b)
        || (!loop && n < minimumLoopFrames && a == 0 && b == n),
      valid(anchor, n), valid(grid, n),
      (0.25...2).contains(speedRatio), (-12...12).contains(semitones), (-50...50).contains(cents),
      (20...400).contains(bpm), (0...4).contains(countIn), (1...10).contains(step),
      (1...100).contains(passes), (25...200).contains(target),
      eq.count == 5, eq.allSatisfy({ (-15...15).contains($0) }),
      markers.allSatisfy({ valid($0.sourceFrame, n) }),
      savedLoops.allSatisfy({
        (readingLegacy || n < minimumLoopFrames) ? valid($0.a, $0.b) : validLoop($0.a, $0.b)
      })
    else { throw CocoaError(.fileReadCorruptFile) }
    if let practice {
      guard (0.5...4).contains(practice.holdBeats), (1...4).contains(practice.countIn)
      else { throw CocoaError(.fileReadCorruptFile) }
    }
    try validateChart()
  }
}
public struct TapTempo: Sendable {
  private var times = [Double]()
  public init() {}
  public mutating func tap(at t: Double) -> Double? {
    if let last = times.last, t - last > 3 || t <= last { times = [] }
    times = Array((times + [t]).suffix(8))
    guard times.count > 1 else { return nil }
    return min(400, max(20, 60 * Double(times.count - 1) / (t - times[0])))
  }
}
