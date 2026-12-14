import ShedAudio
import SwiftUI

/// One level with mixing-desk ballistics: instant rise, steady fall, held peak.
struct LevelMeter: Equatable {
  static let floor: Float = -60, ceiling: Float = 6
  private static let fall: Float = 26
  private(set) var level = floor
  private(set) var peak = floor
  private(set) var clipped = false
  private var age = 0.0

  mutating func update(_ linear: Float, elapsed: Double) {
    let db = max(Self.floor, 20 * log10(max(linear, 1e-7)))
    let drop = Self.fall * Float(elapsed)
    level = max(db, level - drop, Self.floor)
    age += elapsed
    if db >= peak {
      peak = db
      age = 0
    } else if age > 1.2 {
      peak = max(level, peak - drop)
    }
    // Stays lit for as long as the peak is held.
    clipped = linear >= 1 || (clipped && age <= 1.2)
  }

  static func fraction(_ db: Float) -> CGFloat {
    CGFloat((min(ceiling, max(floor, db)) - floor) / (ceiling - floor))
  }
}

/// Separate from `Session`, so a moving meter redraws only the meters.
@MainActor @Observable final class Meters {
  private(set) var stems = [LevelMeter](repeating: LevelMeter(), count: 4)
  private(set) var output = [LevelMeter](repeating: LevelMeter(), count: 2)
  private(set) var spectrum = [Float]()
  @ObservationIgnored private let analyzer = Analyzer()

  func update(_ levels: Levels, rate: Double, elapsed: Double) {
    var next = stems
    for i in next.indices { next[i].update(levels.stems[i], elapsed: elapsed) }
    if next != stems { stems = next }
    var out = output
    for i in out.indices { out[i].update(levels.output[i], elapsed: elapsed) }
    if out != output { output = out }
    let fresh = analyzer.decibels(levels.scope, rate: rate)
    guard fresh.count == Analyzer.columns else { return }
    let old = spectrum.count == fresh.count ? spectrum : fresh
    let smoothed = zip(fresh, old).map { max($0, $1 - Float(36 * elapsed), -120) }
    if smoothed != spectrum { spectrum = smoothed }
  }
}

/// A horizontal track meter.
struct LevelBar: View {
  let meter: LevelMeter
  var height: CGFloat = 5

  var body: some View {
    Canvas { context, size in
      let whole = CGRect(origin: .zero, size: size)
      context.fill(Path(whole), with: .color(.primary.opacity(0.1)))
      let zero = LevelMeter.fraction(0), warm = LevelMeter.fraction(-12)
      let gradient = Gradient(stops: [
        .init(color: .green, location: 0), .init(color: .green, location: warm - 0.02),
        .init(color: .yellow, location: warm), .init(color: .yellow, location: zero - 0.02),
        .init(color: .red, location: zero),
      ])
      let shading = GraphicsContext.Shading.linearGradient(
        gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
      let filled = size.width * LevelMeter.fraction(meter.level)
      context.fill(Path(CGRect(x: 0, y: 0, width: filled, height: size.height)), with: shading)
      if meter.peak > LevelMeter.floor {
        let x = min(size.width - 2, size.width * LevelMeter.fraction(meter.peak))
        context.fill(
          Path(CGRect(x: x, y: 0, width: 2, height: size.height)),
          with: meter.clipped ? .color(.red) : .color(.primary.opacity(0.8)))
      }
      context.fill(
        Path(CGRect(x: size.width * zero, y: 0, width: 1, height: size.height)),
        with: .color(.primary.opacity(0.35)))
    }
    .frame(height: height).clipShape(.capsule).accessibilityHidden(true)
  }
}

/// Meter and held peak, lined up under a fader.
struct StemMeter: View {
  let meters: Meters
  let slot: Int
  var body: some View {
    let meter = meters.stems[slot]
    HStack(spacing: 6) {
      LevelBar(meter: meter).padding(.horizontal, 2)
      Text(meter.peak <= LevelMeter.floor ? "–∞" : String(format: "%.0f", meter.peak))
        .font(.caption2.monospacedDigit())
        .foregroundStyle(meter.clipped ? .red : .secondary)
        .frame(width: 34, alignment: .trailing)
    }
  }
}

struct OutputMeter: View {
  let meters: Meters
  var body: some View {
    let peak = meters.output.map(\.peak).max() ?? LevelMeter.floor
    HStack(spacing: 6) {
      Text("Out").font(.caption).foregroundStyle(.secondary)
      VStack(spacing: 2) {
        ForEach(meters.output.indices, id: \.self) { LevelBar(meter: meters.output[$0]) }
      }
      Text(peak <= LevelMeter.floor ? "–∞" : String(format: "%.0f", peak))
        .font(.caption2.monospacedDigit())
        .foregroundStyle(meters.output.contains(where: \.clipped) ? .red : .secondary)
        .frame(width: 34, alignment: .trailing)
    }.help("Output level in dBFS")
  }
}
