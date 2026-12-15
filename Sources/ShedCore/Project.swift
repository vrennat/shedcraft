import Foundation

public enum SourceAccessError: LocalizedError {
  case reselect
  public var errorDescription: String? { "Select the original, unmodified recording." }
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
  public enum Tier: String, Codable, Sendable { case section, bar, beat }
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
  /// A custom riff can have the exact same endpoints as a section.
  public internal(set) var fixedRange: Bool?
  public init(_ name: String, _ a: SourceFrame, _ b: SourceFrame, fixedRange: Bool? = nil) {
    self.fixedRange = fixedRange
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
  /// Independent of the app version. Add a reader to ProjectDocument for each breaking change.
  public static let currentSchemaVersion = 3
  public internal(set) var schemaVersion = Self.currentSchemaVersion
  public var id = UUID()
  public var primarySource: AudioSourceRef
  public static let defaultBPM = 120.0
  public var speedRatio = 1.0, cents = 0.0, bpm = defaultBPM
  public var semitones = 0, countIn = 0
  public var snap = false, metronome = false, loop = false, trainer = false
  public var anchor: SourceFrame = 0, grid: SourceFrame = 0, a: SourceFrame = 0, b: SourceFrame
  /// Manually selected A–B points stay put. Legacy loops can follow a matching section.
  public var fixedLoopRange: Bool?
  public var step = 5, passes = 3, target = 100
  public var practice: PracticeConfig?
  public var resolvedPractice: PracticeConfig {
    if let practice { return practice }
    var config = PracticeConfig()
    let muted = stems.filter(\.isMuted)
    if muted.count == 1 { config.target = muted[0].kind }
    return config
  }
  /// Switch to the original to bypass all stem controls.
  public var originalMix = false
  public var separationModel = SeparationModel.six
  /// Exact layout of a completed Auto split. A missing entry means fixed-model or imported.
  public var automaticParts: [StemKind]?
  public var stems = [StemTrack]()
  public var mode = ChannelMode.stereo
  public var bands = EQBand.defaults
  public var equalizerBypassed = false
  public var chartOrigin: ChartOrigin?
  public var beatGrid: BeatGrid?
  public var sections = [SongSection]()
  /// Structural edits pin the form to the recording. Older projects omit this flag.
  public internal(set) var manualSectionLayout: Bool?
  public var chords = [ChordEvent]()
  /// Edited parts in source frames. A missing part uses detection, an empty one is silent.
  public var noteParts = [StemKind?: [PitchNote]]()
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
  public mutating func clearMissingTarget() {
    if let target = practice?.target, !stems.contains(where: { $0.kind == target }) {
      practice?.target = nil
    }
  }

  public func validate() throws {
    let n = primarySource.frameCount
    func valid(_ start: Int64, _ end: Int64) -> Bool { start >= 0 && start < end && end <= n }
    let kinds = Set(stems.map(\.kind))
    if let layout = automaticParts {
      // An incomplete adaptive set cannot reconstruct the mix. Imported replacements
      // keep their place in the layout, but must have a real source.
      guard layout == stems.map(\.kind), layout.count >= 2, kinds.contains(.other),
        layout == layout.sorted(by: { $0.slot < $1.slot }),
        stems.allSatisfy({ part in
          if part.external != nil { return part.generatorID == "external" }
          if part.kind == .other {
            return part.generatorID == StemTrack.residualID
          }
          return part.generatorID == StemTrack.megaID
            || SeparationModel(rawValue: part.generatorID)?.sources.contains(part.kind) == true
            || SeparationModel.allCases.contains { $0.blendID(for: part.kind) == part.generatorID }
        }) else { throw CocoaError(.fileReadCorruptFile) }
    } else {
      let generated = stems.filter { SeparationModel(rawValue: $0.generatorID) != nil }
      guard kinds.isSubset(of: separationModel.sources),
        stems.allSatisfy({
          $0.generatorID != StemTrack.megaID && $0.generatorID != StemTrack.residualID
            && !$0.generatorID.hasPrefix("auto_blend_")
        }),
        generated.isEmpty || (kinds == Set(separationModel.sources)
          && generated.allSatisfy { $0.generatorID == separationModel.rawValue && $0.external == nil })
      else { throw CocoaError(.fileReadCorruptFile) }
    }
    guard schemaVersion == Self.currentSchemaVersion,
      practice?.target.map(kinds.contains) != false,
      (8000...384000).contains(primarySource.sampleRate),
      n > 0, !primarySource.bookmark.isEmpty, primarySource.sha256.count == 64,
      primarySource.sha256.allSatisfy({ $0.isHexDigit }),
      kinds.count == stems.count, Set(stems.map(\.id)).count == stems.count,
      stems.allSatisfy({
        (-96...12).contains($0.gainDB) && (-n...n).contains($0.alignmentOffsetFrames)
          && $0.sourceSHA256 == primarySource.sha256 && $0.wavSHA256.count == 64
          && $0.wavSHA256.allSatisfy(\.isHexDigit)
          && (!$0.octaveUpMonitor || $0.kind == .bass) && $0.equalizer?.isValid != false
      }),
      Set(markers.map(\.id)).count == markers.count,
      Set(savedLoops.map(\.id)).count == savedLoops.count,
      (-50...50).contains(primarySource.detectedTuningCents),
      validLoop(a, b)
        || (!loop && n < minimumLoopFrames && a == 0 && b == n),
      valid(anchor, n), valid(grid, n),
      (0.25...2).contains(speedRatio), (-12...12).contains(semitones), (-50...50).contains(cents),
      (20...400).contains(bpm), (0...4).contains(countIn), (1...10).contains(step),
      (1...100).contains(passes), (25...200).contains(target),
      self[equalizer: nil].isValid,
      markers.allSatisfy({ valid($0.sourceFrame, n) }),
      savedLoops.allSatisfy({
        n < minimumLoopFrames ? valid($0.a, $0.b) : validLoop($0.a, $0.b)
      })
    else { throw CocoaError(.fileReadCorruptFile) }
    if let practice {
      guard (0.5...4).contains(practice.holdBeats), (1...4).contains(practice.countIn)
      else { throw CocoaError(.fileReadCorruptFile) }
    }
    for notes in noteParts.values {
      guard notes.allSatisfy({ (21...108).contains($0.key) && valid($0.start, $0.end)
        && $0.strength.isFinite }) else { throw CocoaError(.fileReadCorruptFile) }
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
