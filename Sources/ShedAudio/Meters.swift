import Accelerate
import ShedDSP

/// What the meters draw: linear peaks and the newest equalized samples.
public struct Levels: Sendable {
  public let stems, output, scope: [Float]
  public init(stems: [Float], output: [Float], scope: [Float]) {
    self.stems = stems
    self.output = output
    self.scope = scope
  }
}

public enum EQ {
  /// The fixed band centres in `Graph.cpp`.
  public static let bands: [Double] = [80, 250, 1000, 4000, 12000]

  /// The curve the audio graph applies, in decibels.
  public static func response(gains: [Float], rate: Double, at hz: [Double]) -> [Float] {
    var db = [Float](repeating: 0, count: hz.count)
    guard gains.count == bands.count else { return db }
    shedEqResponse(rate, gains, hz, &db, Int32(hz.count))
    return db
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
