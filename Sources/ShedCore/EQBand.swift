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
  /// How steeply a cut falls, in decibels per octave. Other shapes ignore it.
  public var slope: Int
  public static let slopes = [12, 24, 36, 48]
  public var id: Int { slot }
  public init(
    slot: Int, kind: Kind = .bell, frequency: Double, gain: Float = 0, q: Float = 1,
    isEnabled: Bool = true, slope: Int = 12
  ) {
    self.slot = slot
    self.kind = kind
    self.frequency = frequency
    self.gain = gain
    self.q = q
    self.isEnabled = isEnabled
    self.slope = slope
  }
  /// Five flat bells, where a new project starts.
  public static let defaults = [80.0, 250, 1000, 4000, 12000].enumerated().map {
    EQBand(slot: $0.offset, frequency: $0.element)
  }
  var isValid: Bool {
    (0..<Self.limit).contains(slot) && Self.frequencies.contains(frequency)
      && Self.gains.contains(gain) && Self.widths.contains(q) && Self.slopes.contains(slope)
  }
}

/// Bands and a bypass. The whole mix has one, and each stem can have its own.
public struct Equalization: Codable, Equatable, Sendable {
  public var bands = EQBand.defaults
  public var bypassed = false
  public init(bands: [EQBand] = EQBand.defaults, bypassed: Bool = false) {
    self.bands = bands
    self.bypassed = bypassed
  }

  public var isFlat: Bool { bands == EQBand.defaults }
  /// Some band changes the sound, whether or not the whole is bypassed.
  public var shapesSound: Bool {
    bands.contains { $0.isEnabled && (!$0.kind.hasGain || $0.gain != 0) }
  }
  /// The bands the audio graph applies.
  public var applied: [EQBand] { bypassed ? [] : bands }
  var isValid: Bool {
    bands.allSatisfy(\.isValid) && Set(bands.map(\.slot)).count == bands.count
  }

  public mutating func reset() { bands = EQBand.defaults }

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
    if !EQBand.slopes.contains(band.slope) { band.slope = 12 }
    bands[i] = band
  }

  public mutating func removeBand(_ slot: Int) {
    bands.removeAll { $0.slot == slot }
  }
}

extension Project {
  /// The whole mix's equalizer for nil, otherwise that stem's. A stem without
  /// stems loaded has nothing to keep, so setting it does nothing.
  public subscript(equalizer stem: StemKind?) -> Equalization {
    get {
      guard let stem else { return Equalization(bands: bands, bypassed: equalizerBypassed) }
      return stems.first { $0.kind == stem }?.equalizer ?? Equalization()
    }
    set {
      guard let stem else {
        bands = newValue.bands
        equalizerBypassed = newValue.bypassed
        return
      }
      guard let i = stems.firstIndex(where: { $0.kind == stem }) else { return }
      // Absent until set, so a song without stem equalizers saves as before.
      stems[i].equalizer = newValue == Equalization() ? nil : newValue
    }
  }

  public func isEqualizerFlat(_ stem: StemKind? = nil) -> Bool { self[equalizer: stem].isFlat }

  public mutating func resetEqualizer(_ stem: StemKind? = nil) { self[equalizer: stem].reset() }

  @discardableResult
  public mutating func addBand(
    _ kind: EQBand.Kind, frequency: Double, gain: Float, stem: StemKind? = nil
  ) -> Int? {
    self[equalizer: stem].addBand(kind, frequency: frequency, gain: gain)
  }

  public mutating func changeBand(
    _ slot: Int, stem: StemKind? = nil, _ change: (inout EQBand) -> Void
  ) {
    self[equalizer: stem].changeBand(slot, change)
  }

  public mutating func removeBand(_ slot: Int, stem: StemKind? = nil) {
    self[equalizer: stem].removeBand(slot)
  }
}
