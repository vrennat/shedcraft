import AppKit
import ShedAudio
import ShedCore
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

/// A meter drawn with views it only has to move, so new levels redraw nothing.
@MainActor protocol MeterFollower: AnyObject {
  func show(_ meters: Meters)
}

/// Separate from `Session`, so a moving meter redraws only the meters. The
/// drawn meters follow it directly; only the numbers observe it.
@MainActor @Observable final class Meters {
  /// Seconds between updates. The window server draws the frames in between.
  static let interval = 1 / 30.0
  @ObservationIgnored private let followers = NSHashTable<AnyObject>.weakObjects()
  func add(_ follower: any MeterFollower) {
    followers.add(follower)
    follower.show(self)
  }
  private(set) var stems = [LevelMeter](repeating: LevelMeter(), count: StemKind.allCases.count)
  private(set) var output = [LevelMeter](repeating: LevelMeter(), count: 2)
  private(set) var spectrum = [Float]()
  /// Whose sound `spectrum` shows: nil for the output, otherwise that stem after its own equalizer.
  private(set) var spectrumSource: StemKind?
  @ObservationIgnored private lazy var analyzer = Analyzer()

  func update(_ levels: Levels, rate: Double, elapsed: Double) {
    var next = stems
    for i in next.indices {
      let peak = levels.stems.indices.contains(i) ? levels.stems[i] : 0
      next[i].update(peak, elapsed: elapsed)
    }
    if next != stems { stems = next }
    var out = output
    for i in out.indices { out[i].update(levels.output[i], elapsed: elapsed) }
    if out != output { output = out }
    if levels.scope.isEmpty {
      // Reopening the equalizer should start from the current sound.
      if !spectrum.isEmpty { spectrum = [] }
      if spectrumSource != nil { spectrumSource = nil }
    } else {
      updateSpectrum(levels, rate: rate, elapsed: elapsed)
    }
    for case let follower as any MeterFollower in followers.allObjects { follower.show(self) }
  }

  private func updateSpectrum(_ levels: Levels, rate: Double, elapsed: Double) {
    let fresh = analyzer.decibels(levels.scope, rate: rate)
    guard fresh.count == Analyzer.columns else { return }
    let same = levels.scoped == spectrumSource
    if !same { spectrumSource = levels.scoped }
    let old = same && spectrum.count == fresh.count ? spectrum : fresh
    let smoothed = zip(fresh, old).map { max($0, $1 - Float(36 * elapsed), -120) }
    if smoothed != spectrum { spectrum = smoothed }
  }
}

/// Moves a layer-backed view, letting Core Animation draw the way there.
@MainActor func glide(_ view: NSView, to origin: NSPoint) {
  guard view.frame.origin != origin else { return }
  let from = view.layer.map { ($0.presentation() ?? $0).position }
  view.setFrameOrigin(origin)
  guard let layer = view.layer, let from, view.window != nil else { return }
  let animation = CABasicAnimation(keyPath: "position")
  animation.fromValue = NSValue(point: from)
  animation.toValue = NSValue(point: layer.position)
  animation.duration = Meters.interval
  layer.add(animation, forKey: "position")
}

private final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// The lit and unlit track of one level. The gradient stays put behind a window
/// that slides over it.
final class LevelView: NSView, MeterFollower {
  enum Kind: Equatable {
    case output
    /// A stem, on the fader's dB travel.
    case stem(NSColor)
  }
  let kind: Kind
  private let read: (Meters) -> LevelMeter
  private var meter = LevelMeter()
  private let clip = FlippedView()
  private var lit: MarkerView!
  private var marks: MarkerView!
  private var peak: MarkerView!
  private static let knob: CGFloat = 4

  init(_ kind: Kind, read: @escaping (Meters) -> LevelMeter) {
    self.kind = kind
    self.read = read
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = true
    lit = MarkerView { [unowned self] _ in paintGradient() }
    marks = MarkerView { [unowned self] _ in paintMarks() }
    peak = MarkerView { [unowned self] bounds in
      let color: NSColor = meter.clipped ? .systemRed : .textColor.withAlphaComponent(0.75)
      color.setFill()
      bounds.fill()
    }
    clip.wantsLayer = true
    clip.clipsToBounds = true
    clip.addSubview(lit)
    for view in [clip, marks!, peak!] { addSubview(view) }
  }
  required init?(coder: NSCoder) { nil }
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.textColor.withAlphaComponent(0.1).setFill()
    bounds.fill()
  }

  private var length: CGFloat { bounds.width }
  private var thickness: CGFloat { bounds.height }
  /// Where a level sits, measured from the quiet end.
  private func along(_ db: Float) -> CGFloat {
    switch kind {
    case .output: length * LevelMeter.fraction(db)
    case .stem:
      Self.knob / 2 + CGFloat(GainTaper.position(of: Double(db))) * max(1, length - Self.knob)
    }
  }
  private func rect(_ start: CGFloat, _ span: CGFloat, across: CGFloat? = nil) -> NSRect {
    NSRect(x: start, y: 0, width: span, height: across ?? thickness)
  }
  private func paintGradient() {
    guard length > 0 else { return }
    let stops: [(NSColor, CGFloat)]
    switch kind {
    case .output:
      let zero = LevelMeter.fraction(0), warm = LevelMeter.fraction(-12)
      stops = [
        (.systemGreen, 0), (.systemGreen, warm - 0.02), (.systemYellow, warm),
        (.systemYellow, zero - 0.02), (.systemRed, zero),
      ]
    case .stem(let color):
      let warm = along(-12) / length, hot = along(0) / length
      stops = [(color.withAlphaComponent(0.55), 0), (color, warm), (color, hot - 0.01),
        (.systemRed, hot)]
    }
    var locations = stops.map(\.1)
    NSGradient(colors: stops.map(\.0), atLocations: &locations, colorSpace: .sRGB)?.draw(
      from: .zero, to: NSPoint(x: length, y: 0),
      options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
  }

  private func paintMarks() {
    switch kind {
    case .output:
      NSColor.textColor.withAlphaComponent(0.35).setFill()
      rect(along(0), 1).fill(using: .sourceOver)
    case .stem:
      NSColor.textColor.withAlphaComponent(0.4).setFill()
      for db: Float in [-48, -24, -18, -12, -6, 0, 6] {
        rect(along(db), 1, across: 4).fill(using: .sourceOver)
      }
    }
  }

  func show(_ meters: Meters) {
    let next = read(meters)
    let recolor = next.clipped != meter.clipped
    meter = next
    if recolor { peak.needsDisplay = true }
    place(animated: true)
  }

  private func place(animated: Bool) {
    let filled = meter.level > LevelMeter.floor ? along(meter.level) : 0
    let hidden = meter.peak <= LevelMeter.floor
    if peak.isHidden != hidden { peak.isHidden = hidden }
    let mark = kind == .output ? min(length - 2, along(meter.peak)) : along(meter.peak) - 1
    let shift = filled - length
    let moves: [(NSView, NSPoint)] = [
      (clip, NSPoint(x: shift, y: 0)), (lit!, NSPoint(x: -shift, y: 0)),
      (peak!, rect(mark, 2).origin),
    ]
    for (view, origin) in moves {
      if animated { glide(view, to: origin) } else { view.setFrameOrigin(origin) }
    }
  }

  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    clip.setFrameSize(size)
    lit.setFrameSize(size)
    marks.setFrameSize(size)
    peak.setFrameSize(rect(0, 2).size)
    for view in [lit!, marks!, peak!] { view.needsDisplay = true }
    place(animated: false)
  }
}

private struct Level: NSViewRepresentable {
  let meters: Meters
  let kind: LevelView.Kind
  var radius: CGFloat
  let read: (Meters) -> LevelMeter

  func makeNSView(context: Context) -> LevelView {
    let view = LevelView(kind, read: read)
    view.layer?.cornerRadius = radius
    meters.add(view)
    return view
  }
  func updateNSView(_ view: LevelView, context: Context) {}
}

struct LevelBar: View {
  let meters: Meters
  let channel: Int

  var body: some View {
    Level(meters: meters, kind: .output, radius: 2.5) { $0.output[channel] }
      .frame(height: 5)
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
  @Environment(\.isEnabled) private var enabled
  private let knob: CGFloat = 4

  var body: some View {
    GeometryReader { geo in
      ZStack {
        Level(meters: meters, kind: .stem(NSColor(color)), radius: 5) { $0.stems[slot] }
          .padding(.vertical, 1)
        Canvas { context, size in
          draw(in: context, size: size)
        }
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { value in
          let fraction = (value.location.x - knob / 2) / max(1, geo.size.width - knob)
          position = min(1, max(0, Double(fraction)))
        }
      )
      .simultaneousGesture(
        TapGesture(count: 2).onEnded { position = GainTaper.position(of: 0) })
    }
    .frame(height: 28)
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

  /// The fader over the level: how far it sits from unity, and its handle.
  private func draw(in context: GraphicsContext, size: CGSize) {
    let travel = max(1, size.width - knob)
    func x(_ p: Double) -> CGFloat { knob / 2 + CGFloat(p) * travel }
    let track = CGRect(x: 0, y: 1, width: size.width, height: size.height - 2)
    let unity = x(GainTaper.position(of: 0))
    let handle = x(position)
    var context = context
    // Dense Auto mixes put the name across most of the fader. Leave the
    // center open and show the handle and unity mark along both edges.
    if size.width < 96 {
      var edges = Path(CGRect(x: 0, y: 0, width: size.width, height: 6))
      edges.addRect(CGRect(x: 0, y: size.height - 6, width: size.width, height: 6))
      context.clip(to: edges)
    }
    context.fill(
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
  var body: some View {
    VStack(spacing: 2) {
      HStack(spacing: 4) {
        Text("Out").fontWeight(.semibold)
        Spacer(minLength: 0)
        OutputPeak(meters: meters)
      }
      ForEach(0..<2, id: \.self) { LevelBar(meters: meters, channel: $0) }
    }.font(.caption.monospacedDigit())
      .tip("Output", "What you hear after the equalizer, left and right, in dBFS.")
  }
}

private struct OutputPeak: View {
  let meters: Meters
  var body: some View {
    let peak = meters.output.map(\.peak).max() ?? LevelMeter.floor
    let value = peak <= LevelMeter.floor ? "–∞" : String(format: "%.0f", peak)
    Text(value).foregroundStyle(meters.output.contains(where: \.clipped) ? Color.red : .ink)
      .accessibilityLabel("Output peak").accessibilityValue("\(value) dBFS")
  }
}
