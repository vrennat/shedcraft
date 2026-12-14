/// One band of the parametric equalizer.
public struct EQBand: Codable, Equatable, Sendable, Identifiable {
  public enum Kind: String, Codable, CaseIterable, Sendable {
    case bell, lowShelf, highShelf, lowCut, highCut, notch
    /// Cuts and notches have a corner and a width, but no gain.
    public var hasGain: Bool { self == .bell || self == .lowShelf || self == .highShelf }
  }
  public static let limit = 16
  public static let frequencies = 20.0...20000.0
  public static let gains: ClosedRange<Float> = -15...15
  public static let widths: ClosedRange<Float> = 0.1...18
  /// Stable for the life of the band, so its filter memory never moves to another one.
  public let slot: Int
  public var kind: Kind
  public var frequency: Double
  public var gain: Float
  public var q: Float
  public var isEnabled: Bool
  public var id: Int { slot }
  public init(
    slot: Int, kind: Kind = .bell, frequency: Double, gain: Float = 0, q: Float = 1,
    isEnabled: Bool = true
  ) {
    self.slot = slot
    self.kind = kind
    self.frequency = frequency
    self.gain = gain
    self.q = q
    self.isEnabled = isEnabled
  }
  /// Five flat bells, where a new project starts.
  public static let defaults = [80.0, 250, 1000, 4000, 12000].enumerated().map {
    EQBand(slot: $0.offset, frequency: $0.element)
  }
  var isValid: Bool {
    (0..<Self.limit).contains(slot) && Self.frequencies.contains(frequency)
      && Self.gains.contains(gain) && Self.widths.contains(q)
  }
}

extension Project {
  public var isEqualizerFlat: Bool { bands == EQBand.defaults }

  public mutating func resetEqualizer() { bands = EQBand.defaults }

  /// Adds a band in a free slot and returns that slot, or nil when all are taken.
  @discardableResult
  public mutating func addBand(_ kind: EQBand.Kind, frequency: Double, gain: Float) -> Int? {
    let taken = Set(bands.map(\.slot))
    guard let slot = (0..<EQBand.limit).first(where: { !taken.contains($0) }) else { return nil }
    bands.append(EQBand(slot: slot, kind: kind, frequency: 1000, q: kind.hasGain ? 1 : 0.7))
    changeBand(slot) {
      $0.frequency = frequency
      $0.gain = gain
    }
    return slot
  }

  /// Edits one band, holding every value inside its range.
  public mutating func changeBand(_ slot: Int, _ change: (inout EQBand) -> Void) {
    guard let i = bands.firstIndex(where: { $0.slot == slot }) else { return }
    var band = bands[i]
    change(&band)
    band.frequency = min(
      EQBand.frequencies.upperBound, max(EQBand.frequencies.lowerBound, band.frequency))
    band.gain =
      band.kind.hasGain
      ? min(EQBand.gains.upperBound, max(EQBand.gains.lowerBound, band.gain)) : 0
    band.q = min(EQBand.widths.upperBound, max(EQBand.widths.lowerBound, band.q))
    bands[i] = band
  }

  public mutating func removeBand(_ slot: Int) {
    bands.removeAll { $0.slot == slot }
  }
}
