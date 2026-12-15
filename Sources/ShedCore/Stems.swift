import Foundation

public enum StretchEngine: String, Codable, CaseIterable, Sendable {
  case signalsmith = "Signalsmith"
  case bungee = "Bungee"
  case apple = "AUTimePitch"
}

public enum StemKind: String, Codable, CaseIterable, Sendable {
  case drums, bass, vocals, other
  public var slot: Int { Self.allCases.firstIndex(of: self)! }
}

public struct StemTrack: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let kind: StemKind
  public let generatorID, sourceSHA256, wavSHA256: String
  public let external: AudioSourceRef?
  public var alignmentOffsetFrames: Int64 = 0
  public var gainDB: Double = 0
  public var isMuted = false, isSoloed = false, octaveUpMonitor = false
  /// Nil while flat and not bypassed.
  public var equalizer: Equalization?
  public var followsGlobalPitch: Bool
  public var filename: String { "\(kind.rawValue)-\(id.uuidString).wav" }

  public init(
    kind: StemKind, generator: String, source: String, hash: String, external: AudioSourceRef? = nil
  ) {
    id = UUID()
    self.kind = kind
    self.external = external
    generatorID = generator
    sourceSHA256 = source
    wavSHA256 = hash
    followsGlobalPitch = kind != .drums
  }
}
