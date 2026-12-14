import Foundation

public struct ChartOrigin: Codable, Equatable, Sendable {
  public let generatorID, sourceSHA256: String
  public init(generatorID: String, sourceSHA256: String) {
    self.generatorID = generatorID
    self.sourceSHA256 = sourceSHA256
  }
}

public enum ChordDisplayMode: String, Codable, Sendable, CaseIterable {
  case concert, roman, nashville
}

// Ranges are half-open. Derive bar and beat labels from the current grid
// so that moving a barline never leaves a second, stale position on disk.
public struct SongSection: Codable, Equatable, Sendable, Identifiable {
  public var id = UUID()
  public var startFrame, endFrame: SourceFrame
  public var label: String
  public var isUserEdited = false

  public init(startFrame: SourceFrame, endFrame: SourceFrame, label: String) {
    self.startFrame = startFrame
    self.endFrame = endFrame
    self.label = label
  }
}

public struct ChordEvent: Codable, Equatable, Sendable, Identifiable {
  public var id = UUID()
  public var startFrame, endFrame: SourceFrame
  // Concert pitch. A nil root with empty quality and no bass denotes no chord.
  public var rootPitchClass, bassPitchClass: Int?
  public var quality: String
  public var isUserEdited = false

  public init(
    startFrame: SourceFrame, endFrame: SourceFrame, rootPitchClass: Int?,
    quality: String, bassPitchClass: Int? = nil
  ) {
    self.startFrame = startFrame
    self.endFrame = endFrame
    self.rootPitchClass = rootPitchClass
    self.quality = quality
    self.bassPitchClass = bassPitchClass
  }
}

public struct KeySegment: Codable, Equatable, Sendable, Identifiable {
  public var id = UUID()
  public var startFrame, endFrame: SourceFrame
  public var tonicPitchClass: Int
  public var isMinor: Bool
  public var isUserEdited = false

  public init(startFrame: SourceFrame, endFrame: SourceFrame, tonicPitchClass: Int, isMinor: Bool) {
    self.startFrame = startFrame
    self.endFrame = endFrame
    self.tonicPitchClass = tonicPitchClass
    self.isMinor = isMinor
  }
}

extension Project {
  func validateChart() throws {
    let n = primarySource.frameCount
    func valid<T: Identifiable>(
      _ events: [T], tile: Bool = false,
      range: (T) -> (SourceFrame, SourceFrame)
    ) -> Bool {
      var end: Int64 = 0
      var ids = Set<T.ID>()
      for event in events {
        let (a, b) = range(event)
        guard ids.insert(event.id).inserted, a >= end, a < b, b <= n, !tile || a == end
        else { return false }
        end = b
      }
      return !tile || events.isEmpty || end == n
    }
    let pitch = 0...11
    guard valid(sections, tile: true, range: { ($0.startFrame, $0.endFrame) }),
      sections.allSatisfy({ !$0.label.isEmpty }),
      valid(keys, range: { ($0.startFrame, $0.endFrame) }),
      keys.allSatisfy({ pitch.contains($0.tonicPitchClass) }),
      valid(chords, range: { ($0.startFrame, $0.endFrame) }),
      chords.allSatisfy({ chord in
        guard let root = chord.rootPitchClass else {
          return chord.quality.isEmpty && chord.bassPitchClass == nil
        }
        return pitch.contains(root) && !chord.quality.isEmpty
          && pitch.contains(chord.bassPitchClass ?? root)
      })
    else { throw CocoaError(.fileReadCorruptFile) }
    if let chartOrigin {
      guard chartOrigin.sourceSHA256 == primarySource.sha256, !chartOrigin.generatorID.isEmpty
      else { throw CocoaError(.fileReadCorruptFile) }
    }
    try beatGrid?.validate(for: primarySource)
  }
}

extension KeyedDecodingContainer {
  func decode(_ type: [SongSection].Type, forKey key: Key) throws -> [SongSection] {
    try decodeIfPresent(type, forKey: key) ?? []
  }
  func decode(_ type: [ChordEvent].Type, forKey key: Key) throws -> [ChordEvent] {
    try decodeIfPresent(type, forKey: key) ?? []
  }
  func decode(_ type: [KeySegment].Type, forKey key: Key) throws -> [KeySegment] {
    try decodeIfPresent(type, forKey: key) ?? []
  }
  func decode(_ type: ChordDisplayMode.Type, forKey key: Key) throws -> ChordDisplayMode {
    try decodeIfPresent(type, forKey: key) ?? .concert
  }
}
