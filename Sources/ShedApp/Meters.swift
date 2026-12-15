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

/// Reuse the horizontal drawing coordinates for vertical console strips.
private func oriented(_ context: inout GraphicsContext, _ size: CGSize, vertical: Bool) -> CGSize {
  guard vertical else { return size }
  context.translateBy(x: 0, y: size.height)
  context.rotate(by: .degrees(-90))
  return CGSize(width: size.height, height: size.width)
}
struct LevelBar: View {
  let meter: LevelMeter
  var vertical = false

  var body: some View {
    Canvas { context, bounds in
      let size = oriented(&context, bounds, vertical: vertical)
      let whole = CGRect(origin: .zero, size: size)
      context.fill(Path(whole), with: .color(.primary.opacity(0.1)))
      let zero = LevelMeter.fraction(0)
      let warm = LevelMeter.fraction(-12)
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
    .frame(width: vertical ? 7 : nil, height: vertical ? nil : 5).clipShape(.capsule)
    .accessibilityHidden(true)
  }
}

/// A stem's volume fader and level meter in one bar. Both use the fader's dB travel,
/// so the handle reads directly against the signal.
struct MeterFader: View {
  let meters: Meters
  let slot: Int
  @Binding var position: Double
  let color: Color
  var vertical = false
  @Environment(\.isEnabled) private var enabled
  private let knob: CGFloat = 7

  var body: some View {
    let meter = meters.stems[slot]
    GeometryReader { geo in
      Canvas { context, bounds in
        let size = oriented(&context, bounds, vertical: vertical)
        draw(meter, in: context, size: size)
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { value in
          let length = vertical ? geo.size.height : geo.size.width
          let offset = vertical ? length - value.location.y : value.location.x
          let fraction = (offset - knob / 2) / max(1, length - knob)
          position = min(1, max(0, Double(fraction)))
        }
      )
      .simultaneousGesture(
        TapGesture(count: 2).onEnded { position = GainTaper.position(of: 0) })
    }
    .frame(width: vertical ? 25 : nil, height: vertical ? nil : 18)
    .opacity(enabled ? 1 : 0.4)
    .focusable(enabled, interactions: .activate)
    .onMoveCommand { move in
      if move == .up || move == .right { position = min(1, position + 0.02) }
      if move == .down || move == .left { position = max(0, position - 0.02) }
    }
    .accessibilityAdjustableAction {
      position = min(1, max(0, position + ($0 == .increment ? 0.02 : -0.02)))
    }
  }

  private func draw(_ meter: LevelMeter, in context: GraphicsContext, size: CGSize) {
    let travel = max(1, size.width - knob)
    func x(_ p: Double) -> CGFloat { knob / 2 + CGFloat(p) * travel }
    func at(_ db: Float) -> CGFloat { x(GainTaper.position(of: Double(db))) }
    let track = CGRect(x: 0, y: 3, width: size.width, height: size.height - 6)
    var clipped = context
    clipped.clip(to: Path(roundedRect: track, cornerRadius: 2))
    clipped.fill(Path(track), with: .color(.primary.opacity(0.1)))
    if meter.level > LevelMeter.floor {
      let warm = at(-12) / size.width
      let hot = at(0) / size.width
      let gradient = Gradient(stops: [
        .init(color: color.opacity(0.55), location: 0), .init(color: color, location: warm),
        .init(color: color, location: hot - 0.01),
        .init(color: .red, location: hot),
      ])
      clipped.fill(
        Path(CGRect(x: 0, y: track.minY, width: at(meter.level), height: track.height)),
        with: .linearGradient(
          gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
    }
    for db: Float in [-48, -24, -18, -12, -6, 0, 6] {
      let notch = CGRect(x: at(db), y: track.minY, width: 1, height: 4)
      clipped.fill(Path(notch), with: .color(.primary.opacity(0.4)))
    }
    if meter.peak > LevelMeter.floor {
      clipped.fill(
        Path(CGRect(x: at(meter.peak) - 1, y: track.minY, width: 2, height: track.height)),
        with: .color(meter.clipped ? .red : .primary.opacity(0.7)))
    }
    // How far the fader sits from unity, in the stem's colour.
    let unity = at(0)
    let handle = x(position)
    clipped.fill(
      Path(
        CGRect(x: min(unity, handle), y: track.maxY - 3, width: abs(handle - unity), height: 3)),
      with: .color(color))
    context.fill(
      Path(CGRect(x: unity - 0.5, y: track.minY, width: 1, height: track.height)),
      with: .color(.primary.opacity(0.35)))
    var shadowed = context
    shadowed.addFilter(.shadow(color: .black.opacity(0.5), radius: 1.5))
    shadowed.fill(
      Path(
        roundedRect: CGRect(x: handle - knob / 2, y: 0, width: knob, height: size.height),
        cornerRadius: 2.5), with: .color(.white))
  }
}

/// Live readout for a stem's tooltip.
struct StemReadout: View {
  let meters: Meters
  let slot: Int
  let gain: Double
  var body: some View {
    let meter = meters.stems[slot]
    let text = { (db: Float) in db <= LevelMeter.floor ? "–∞" : String(format: "%.1f", db) }
    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
      GridRow {
        Text("Fader").foregroundStyle(.secondary)
        Text(gain <= -96 ? "Off" : String(format: "%+.1f dB", gain))
      }
      GridRow {
        Text("Level").foregroundStyle(.secondary)
        Text(text(meter.level) + " dBFS")
      }
      GridRow {
        Text("Peak").foregroundStyle(.secondary)
        Text(text(meter.peak) + " dBFS").foregroundStyle(meter.clipped ? .red : .primary)
      }
    }
    .font(.caption.monospacedDigit()).frame(width: 150, alignment: .leading)
  }
}

struct OutputMeter: View {
  let meters: Meters
  var vertical = false
  var body: some View {
    let peak = meters.output.map(\.peak).max() ?? LevelMeter.floor
    let value = peak <= LevelMeter.floor ? "–∞" : String(format: "%.0f", peak)
    let bars = vertical ? AnyLayout(HStackLayout(spacing: 3)) : AnyLayout(VStackLayout(spacing: 2))
    VStack(spacing: 4) {
      HStack(spacing: 4) {
        Text("Out").fontWeight(.semibold)
        if !vertical {
          Spacer(minLength: 0)
          readout(value)
        }
      }
      bars {
        ForEach(meters.output.indices, id: \.self) {
          LevelBar(meter: meters.output[$0], vertical: vertical)
        }
      }
      if vertical { readout(value) }
    }.font(.caption.monospacedDigit())
      .accessibilityElement(children: .ignore).accessibilityLabel("Output peak")
      .accessibilityValue("\(value) dBFS")
      .tip("Output", "What you hear after the equalizer, left and right, in dBFS.")
  }

  private func readout(_ value: String) -> some View {
    Text(value).foregroundStyle(meters.output.contains(where: \.clipped) ? Color.red : .ink)
  }
}
