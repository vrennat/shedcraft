import Foundation

public enum StemKind: String, Codable, CaseIterable, Sendable {
  case drums, bass, vocals, other, guitar, piano, horns, strings, organ, synth
  public var slot: Int { Self.allCases.firstIndex(of: self)! }
}

public enum SeparationModel: String, Codable, CaseIterable, Sendable {
  case four = "htdemucs_v4_4stem"
  case six = "htdemucs_v4_6stem"
  case detailed = "bs_roformer_sw_6stem"

  /// Output order in the checkpoint, independent of mixer slots and shortcuts.
  public var sources: [StemKind] {
    switch self {
    case .four: [.drums, .bass, .other, .vocals]
    case .six: [.drums, .bass, .other, .vocals, .guitar, .piano]
    case .detailed: [.bass, .drums, .other, .vocals, .guitar, .piano]
    }
  }

  // Only these two HTDemucs outputs can be blended with Mega.
  public func blendID(for kind: StemKind) -> String? {
    guard self != .detailed, kind == .drums || kind == .bass else { return nil }
    return "auto_blend_v1_" + rawValue
  }

  public var slots: [StemKind] { sources.sorted { $0.slot < $1.slot } }
}

public struct StemTrack: Codable, Equatable, Sendable, Identifiable {
  public static let megaID = "mvsep_mega_v1"
  public static let residualID = "auto_remainder_v1"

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
