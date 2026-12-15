import Accelerate
import ShedCore
import ShedDSP

/// What the meters draw: linear peaks and the newest equalized samples.
public struct Levels: Sendable {
  public let stems, output, scope: [Float]
  /// Whose samples `scope` holds: nil for the output, otherwise that stem after its own equalizer.
  public let scoped: StemKind?
  public init(stems: [Float], output: [Float], scope: [Float], scoped: StemKind? = nil) {
    self.stems = stems
    self.output = output
    self.scope = scope
    self.scoped = scoped
  }
}

public enum EQ {
  /// The curve the audio graph applies, in decibels.
  public static func response(of bands: [EQBand], rate: Double, at hz: [Double]) -> [Float] {
    var db = [Float](repeating: 0, count: hz.count)
    let list = bands.filter(\.isEnabled).map(native)
    shedEqResponse(rate, list, Int32(list.count), hz, &db, Int32(hz.count))
    return db
  }

  private static func native(_ band: EQBand) -> ShedBand {
    let kind =
      switch band.kind {
      case .bell: ShedBandBell
      case .lowShelf: ShedBandLowShelf
      case .highShelf: ShedBandHighShelf
      case .lowCut: ShedBandLowCut
      case .highCut: ShedBandHighCut
      case .notch: ShedBandNotch
      }
    return ShedBand(
      kind: Int32(kind), frequency: Float(band.frequency), gain: band.gain, q: band.q,
      stages: Int32(band.slope / 12))
  }

  /// The bands the graph should apply to the whole mix.
  public static func applied(_ project: Project) -> [EQBand] { project[equalizer: nil].applied }
  public static func isActive(_ project: Project) -> Bool { !applied(project).isEmpty }

  /// Places each enabled band at its slot in row `row` of the graph's fixed table.
  static func write<T>(_ bands: [EQBand], to table: inout T, row: Int = 0) {
    withUnsafeMutableBytes(of: &table) { raw in
      let slots = raw.bindMemory(to: ShedBand.self)
      for band in bands where band.isEnabled && (0..<EQBand.limit).contains(band.slot) {
        slots[row * EQBand.limit + band.slot] = native(band)
      }
    }
  }
}

/// Turns a block of samples into log-spaced columns from 20 Hz to 20 kHz.
public struct Analyzer {
  public static let columns = 96
  public static let low = 20.0, high = 20000.0
  private static let size = 4096
  private let window = vDSP.window(
    ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
  private let transform = try? vDSP.DiscreteFourierTransform(
    count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self)

  public init() {}

  public static func frequency(column: Double) -> Double {
    low * pow(high / low, column / Double(columns))
  }

  /// Decibels relative to a full scale sine, tilted 3 dB per octave around
  /// 1 kHz so that music reads roughly level.
  public func decibels(_ samples: [Float], rate: Double) -> [Float] {
    let size = Self.size
    guard samples.count >= size, rate > 0, let transform else { return [] }
    let real = vDSP.multiply(samples.suffix(size), window)
    let (re, im) = transform.transform(real: real, imaginary: [Float](repeating: 0, count: size))
    let magnitude = (0..<size / 2).map { hypot(re[$0], im[$0]) * 4 / Float(size) }
    let width = rate / Double(size)
    return (0..<Self.columns).map { column in
      let from = Self.frequency(column: Double(column)) / width
      let to = Self.frequency(column: Double(column + 1)) / width
      let first = Int(from.rounded(.up))
      let last = min(magnitude.count - 1, Int(to.rounded(.down)))
      var value: Float = 0
      if first <= last {
        value = magnitude[first...last].max()!
      } else {
        // Low columns are narrower than one bin.
        let middle = (from + to) / 2
        let i = Int(middle)
        if i + 1 < magnitude.count {
          let t = Float(middle - Double(i))
          value = magnitude[i] + t * (magnitude[i + 1] - magnitude[i])
        }
      }
      let tilt = 3 * log2(Self.frequency(column: Double(column) + 0.5) / 1000)
      return 20 * log10(max(value, 1e-7)) + Float(tilt)
    }
  }
}
