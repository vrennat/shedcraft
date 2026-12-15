import ShedAudio
import ShedCore
import SwiftUI

/// A parametric equalizer over a live spectrum, for the whole mix or one stem.
struct Equalizer: View {
  let s: Session
  @State private var selected: Int? = 2

  var body: some View {
    // The curve takes the drawer's full height; band controls sit in a card beside it.
    HStack(spacing: 8) {
      VStack(spacing: 5) {
        HStack(spacing: 8) {
          EQTargets(s: s)
          EQCaption(s: s)
        }
        EQGraph(s: s, selected: $selected)
      }
      VStack(alignment: .leading, spacing: 5) {
        EQInspector(s: s, selected: $selected)
        Spacer(minLength: 2)
        Divider().opacity(0.45)
        HStack(spacing: 6) { EQActions(s: s, selected: $selected) }
      }
      .padding(.horizontal, 8).padding(.vertical, 6)
      .frame(width: 244)
      .background(.primary.opacity(0.04), in: .rect(cornerRadius: 7))
    }
    .onChange(of: s.eqTarget) { selected = nil }
  }
}

/// Bypass and Flat, for the equalizer being edited.
private struct EQActions: View {
  let s: Session
  @Binding var selected: Int?
  var body: some View {
    let equalizer = s.mix[equalizer: s.eqTarget]
    Chip(
      title: "Bypass",
      isOn: Binding(get: { equalizer.bypassed }, set: { on in s.equalize { $0.bypassed = on } })
    ).tip("Bypass", "Hear the sound without this equalizer. Your bands stay as they are.")
    Spacer(minLength: 0)
    Button("Flat") {
      selected = nil
      s.equalize { $0.reset() }
    }
    .controlSize(.small).disabled(equalizer.isFlat)
    .tip("Flat", "Goes back to five flat bands.")
  }
}

/// Which equalizer is being edited: the whole mix, or one stem before the stems are summed.
private struct EQTargets: View {
  let s: Session
  var body: some View {
    let stems = s.missingStems ? [] : s.mix.stems
    HStack(spacing: 2) {
      EQTarget(s: s, stem: nil, equalizer: s.mix[equalizer: nil])
      ForEach(stems) { EQTarget(s: s, stem: $0.kind, equalizer: $0.equalizer) }
    }
    .fixedSize()
  }
}

private struct EQTarget: View {
  let s: Session
  let stem: StemKind?
  let equalizer: Equalization?
  private var title: String { stem?.rawValue.capitalized ?? "All" }
  private var chosen: Bool { s.eqTarget == stem }
  private var shaped: Bool { equalizer?.shapesSound == true }

  var body: some View {
    Button {
      s.eqStem = stem
    } label: {
      HStack(spacing: 4) {
        if shaped {
          Circle().fill(chosen ? Color.black : stem?.color ?? Color.signal).frame(width: 6, height: 6)
            .opacity(equalizer?.bypassed == true ? 0.35 : 1)
        }
        Text(title).font(.system(size: 11, weight: .semibold))
      }
      .foregroundStyle(chosen ? Color.black : .ink)
      .padding(.horizontal, 7).frame(height: 20)
      .background(
        chosen ? AnyShapeStyle(stem?.color ?? Color.signal) : AnyShapeStyle(.primary.opacity(0.08)),
        in: RoundedRectangle(cornerRadius: 5)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(stem.map { "\($0.rawValue.capitalized) equalizer" } ?? "Whole mix equalizer")
    .accessibilityValue(shaped ? "Shaped" : "Flat")
    .accessibilityAddTraits(chosen ? .isSelected : [])
    .tip(
      stem.map { "\($0.rawValue.capitalized) equalizer" } ?? "Whole mix equalizer",
      stem == nil
        ? "Shapes everything you hear, after the stems are summed."
        : "Shapes this stem alone, before the stems are summed. A dot means its bands change the sound."
    )
  }
}

/// Says so when a stem is being edited while the original plays.
private struct EQCaption: View {
  let s: Session
  var body: some View {
    let waiting = s.eqTarget != nil && s.p.originalMix
    Text(waiting ? "Playing the original. Changing a band switches to the stems." : "")
      .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

private struct EQGraph: View {
  let s: Session
  @Binding var selected: Int?
  var body: some View {
    ZStack {
      SpectrumView(meters: s.meters, tint: s.meters.spectrumSource?.color ?? .drums)
      EqualizerCurve(s: s, selected: $selected)
    }
    .background(Color(red: 0.10, green: 0.11, blue: 0.13))
    .environment(\.colorScheme, .dark)
    .clipShape(.rect(cornerRadius: 7))
  }
}

/// Exact settings for the selected band.
private struct EQInspector: View {
  let s: Session
  @Binding var selected: Int?
  var body: some View {
    let bands = s.mix[equalizer: s.eqTarget].bands
    if let band = bands.first(where: { $0.slot == selected }) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 6) {
          Circle().fill(color(band.slot)).frame(width: 8, height: 8)
          Text(band.kind.title).font(.caption.weight(.semibold)).fixedSize()
          Spacer(minLength: 0)
          Chip(
            title: "On",
            isOn: Binding(
              get: { band.isEnabled }, set: { on in change(band) { $0.isEnabled = on } })
          ).tip("Band on", "Turn off to compare without losing the setting.")
          Button {
            selected = nil
            s.equalize { $0.removeBand(band.slot) }
          } label: {
            Image(systemName: "trash")
          }
          .buttonStyle(.borderless).accessibilityLabel("Remove band")
          .tip("Remove band", "Option-click a point does the same.")
        }
        HStack(spacing: 3) {
          ForEach(EQBand.Kind.allCases, id: \.self) { kind in
            ShapeButton(kind: kind, selected: band.kind == kind, tint: color(band.slot)) {
              change(band) { $0.kind = kind }
            }
          }
        }
        values(band)
      }
      .controlSize(.small)
    } else {
      Text(
        bands.count < EQBand.limit
          ? "Double-click to add a band. Drag to shape it."
          : "All \(EQBand.limit) bands are in use."
      )
      .font(.caption).foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
  private func values(_ band: EQBand) -> some View {
    HStack(spacing: 4) {
      ScrubValue(
        label: "Frequency", text: EQAxis.text(band.frequency), position: log2(band.frequency),
        perPoint: 1.0 / 60, step: 1.0 / 6,
        move: { to in change(band) { $0.frequency = pow(2, to) } },
        type: { text in
          if let hz = ScrubValue.number(text) { change(band) { $0.frequency = hz } }
        },
        reset: { change(band) { $0.frequency = Self.home(band.slot) } })
      if band.kind.hasGain {
        ScrubValue(
          label: "Gain", text: String(format: "%+.1f dB", band.gain), position: Double(band.gain),
          perPoint: 0.1, step: 0.5,
          move: { to in change(band) { $0.gain = Float((to * 10).rounded() / 10) } },
          type: { text in
            if let db = ScrubValue.number(text) { change(band) { $0.gain = Float(db) } }
          },
          reset: { change(band) { $0.gain = 0 } })
      }
      ScrubValue(
        label: "Width (Q)", text: String(format: "Q %.2f", band.q), position: log2(Double(band.q)),
        perPoint: 1.0 / 40, step: 0.25,
        move: { to in change(band) { $0.q = Float(pow(2, to)) } },
        type: { text in
          if let q = ScrubValue.number(text) { change(band) { $0.q = Float(q) } }
        },
        reset: { change(band) { $0.q = band.kind.hasGain ? 1 : 0.7 } })
      if band.kind == .lowCut || band.kind == .highCut {
        Picker(
          "Slope",
          selection: Binding(get: { band.slope }, set: { to in change(band) { $0.slope = to } })
        ) {
          ForEach(EQBand.slopes, id: \.self) { Text("\($0)").tag($0) }
        }
        .labelsHidden().frame(width: 56)
        .tip("Slope", "How fast the cut falls, in decibels per octave.")
      }
    }
  }
  private static func home(_ slot: Int) -> Double {
    EQBand.defaults.first { $0.slot == slot }?.frequency ?? 1000
  }
  private func change(_ band: EQBand, _ edit: (inout EQBand) -> Void) {
    s.equalize { $0.changeBand(band.slot, edit) }
  }
}

/// Shared axes: frequency is logarithmic, gain covers a little past ±15 dB.
private enum EQAxis {
  static let range: CGFloat = 18
  static func x(_ hz: Double, _ width: CGFloat) -> CGFloat {
    width * CGFloat(log(hz / Analyzer.low) / log(Analyzer.high / Analyzer.low))
  }
  static func y(_ gain: Float, _ height: CGFloat) -> CGFloat {
    height / 2 - CGFloat(gain) / range * height / 2
  }
  static func frequency(x: CGFloat, _ width: CGFloat) -> Double {
    Analyzer.low * pow(Analyzer.high / Analyzer.low, Double(x / max(1, width)))
  }
  static func gain(y: CGFloat, _ height: CGFloat) -> Float {
    Float((height / 2 - y) / max(1, height / 2) * range)
  }
  static func text(_ hz: Double) -> String {
    hz < 1000 ? "\(Int(hz.rounded())) Hz" : String(format: "%.2f kHz", hz / 1000)
  }
}

/// One filter shape, drawn as the curve it makes.
private struct ShapeButton: View {
  let kind: EQBand.Kind
  let selected: Bool
  let tint: Color
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ShapeGlyph(kind: kind)
        .stroke(
          selected ? Color.black : .primary.opacity(0.7),
          style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
        )
        .frame(width: 20, height: 12)
        .frame(maxWidth: .infinity, minHeight: 24)
        .background(selected ? tint : .primary.opacity(0.07), in: .rect(cornerRadius: 5))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(kind.title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .tip(kind.title)
  }
}

private struct ShapeGlyph: Shape {
  let kind: EQBand.Kind

  func path(in rect: CGRect) -> Path {
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
    }
    var path = Path()
    switch kind {
    case .bell:
      path.move(to: at(0, 0.8))
      path.addCurve(to: at(0.5, 0.1), control1: at(0.3, 0.8), control2: at(0.3, 0.1))
      path.addCurve(to: at(1, 0.8), control1: at(0.7, 0.1), control2: at(0.7, 0.8))
    case .lowShelf:
      path.move(to: at(0, 0.2))
      path.addLine(to: at(0.25, 0.2))
      path.addCurve(to: at(0.75, 0.7), control1: at(0.5, 0.2), control2: at(0.5, 0.7))
      path.addLine(to: at(1, 0.7))
    case .highShelf:
      path.move(to: at(0, 0.7))
      path.addLine(to: at(0.25, 0.7))
      path.addCurve(to: at(0.75, 0.2), control1: at(0.5, 0.7), control2: at(0.5, 0.2))
      path.addLine(to: at(1, 0.2))
    case .lowCut:
      path.move(to: at(0.05, 1))
      path.addCurve(to: at(0.6, 0.3), control1: at(0.2, 0.45), control2: at(0.35, 0.3))
      path.addLine(to: at(1, 0.3))
    case .highCut:
      path.move(to: at(0, 0.3))
      path.addLine(to: at(0.4, 0.3))
      path.addCurve(to: at(0.95, 1), control1: at(0.65, 0.3), control2: at(0.8, 0.45))
    case .notch:
      path.move(to: at(0, 0.25))
      path.addLine(to: at(0.32, 0.25))
      path.addQuadCurve(to: at(0.5, 1), control: at(0.48, 0.3))
      path.addQuadCurve(to: at(0.68, 0.25), control: at(0.52, 0.3))
      path.addLine(to: at(1, 0.25))
    }
    return path
  }
}

extension EQBand.Kind {
  var title: String {
    switch self {
    case .bell: "Bell"
    case .lowShelf: "Low shelf"
    case .highShelf: "High shelf"
    case .lowCut: "Low cut"
    case .highCut: "High cut"
    case .notch: "Notch"
    }
  }
}

private func color(_ slot: Int) -> Color {
  Color(
    hue: (0.07 + Double(slot) * 0.618).truncatingRemainder(dividingBy: 1),
    saturation: 0.7, brightness: 0.95)
}

private struct SpectrumView: View {
  let meters: Meters
  let tint: Color
  var body: some View {
    ZStack {
      Canvas { context, size in
        for hz in [100.0, 1000, 10000] {
          let x = EQAxis.x(hz, size.width)
          context.fill(
            Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
            with: .color(.primary.opacity(0.08)))
        }
        for gain: Float in [-12, -6, 0, 6, 12] {
          context.fill(
            Path(CGRect(x: 0, y: EQAxis.y(gain, size.height), width: size.width, height: 1)),
            with: .color(.primary.opacity(gain == 0 ? 0.18 : 0.06)))
        }
      }
      SpectrumTrace(meters: meters, tint: tint)
    }
    .accessibilityHidden(true)
  }
}

private struct SpectrumTrace: NSViewRepresentable {
  let meters: Meters
  let tint: Color
  func makeNSView(context: Context) -> SpectrumTraceView {
    let view = SpectrumTraceView()
    view.tint = NSColor(tint)
    meters.add(view)
    return view
  }
  func updateNSView(_ view: SpectrumTraceView, context: Context) { view.tint = NSColor(tint) }
}

/// The spectrum as one shape, which Core Animation morphs between updates.
final class SpectrumTraceView: NSView, MeterFollower {
  private let area = CAShapeLayer()
  private let line = CAShapeLayer()
  private var spectrum = [Float]()
  var tint = NSColor(Color.drums) {
    didSet { if tint != oldValue { paint() } }
  }

  init() {
    super.init(frame: .zero)
    layer = CALayer()
    wantsLayer = true
    line.fillColor = nil
    line.lineWidth = 1
    layer?.addSublayer(area)
    layer?.addSublayer(line)
    paint()
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func paint() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let color = tint
      area.fillColor = color.withAlphaComponent(0.25).cgColor
      line.strokeColor = color.withAlphaComponent(0.7).cgColor
    }
  }
  override func viewDidChangeEffectiveAppearance() { paint() }

  func show(_ meters: Meters) {
    spectrum = meters.spectrum
    place(animated: window != nil)
  }
  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    place(animated: false)
  }

  /// A Catmull-Rom curve through `points`, so the trace flows instead of zigzagging.
  static func smooth(_ points: [CGPoint], edge: CGFloat) -> CGMutablePath {
    let path = CGMutablePath()
    guard let first = points.first, let last = points.last else { return path }
    path.move(to: CGPoint(x: 0, y: first.y))
    path.addLine(to: first)
    for i in 0..<points.count - 1 {
      let p0 = points[max(0, i - 1)], p1 = points[i], p2 = points[i + 1]
      let p3 = points[min(points.count - 1, i + 2)]
      path.addCurve(
        to: p2,
        control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
        control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
    }
    path.addLine(to: CGPoint(x: edge, y: last.y))
    return path
  }

  private func place(animated: Bool) {
    guard !spectrum.isEmpty else { return }
    let size = bounds.size
    // -72 to 0 dB fills the graph from bottom to top.
    let points = spectrum.enumerated().map { i, db in
      CGPoint(
        x: size.width * (CGFloat(i) + 0.5) / CGFloat(spectrum.count),
        y: size.height * (1 - CGFloat(min(1, max(0, -db / 72)))))
    }
    let trace = Self.smooth(points, edge: size.width)
    let closed = trace.mutableCopy() ?? CGMutablePath()
    closed.addLine(to: CGPoint(x: size.width, y: 0))
    closed.addLine(to: .zero)
    closed.closeSubpath()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (shape, path) in [(line, trace), (area, closed)] {
      let from = shape.presentation()?.path ?? shape.path
      shape.path = path
      guard animated, let from else { continue }
      let animation = CABasicAnimation(keyPath: "path")
      animation.fromValue = from
      animation.toValue = path
      animation.duration = Meters.interval
      shape.add(animation, forKey: "path")
    }
    CATransaction.commit()
  }
}

private struct EqualizerCurve: View {
  let s: Session
  @Binding var selected: Int?
  private struct Drag {
    var slot: Int
    var start: CGPoint
    var width: Float
  }
  @State private var drag: Drag?
  @State private var hover: CGPoint?
  @State private var scroll: Any?

  var body: some View {
    GeometryReader { geo in
      let size = geo.size
      let bands = s.mix[equalizer: s.eqTarget].bands
      Canvas { context, size in draw(bands, in: context, size: size) }
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { dragged($0, size) }
            .onEnded { _ in drag = nil }
        )
        .simultaneousGesture(
          SpatialTapGesture(count: 2).onEnded { doubleClicked($0.location, size) }
        )
        .onContinuousHover { phase in
          switch phase {
          case .active(let point):
            hover = point
            watchScroll(size)
          case .ended:
            hover = nil
            stopWatching()
          }
        }
        .contextMenu { menu(size) }
        .overlay(alignment: .topTrailing) { readout(size) }
        .accessibilityRepresentation {
          VStack {
            ForEach(s.mix[equalizer: s.eqTarget].bands) { band in
              let name = "\(band.kind.title) at \(EQAxis.text(band.frequency))"
              Button(name) { selected = band.slot }
                .accessibilityValue(String(format: "%.1f decibels", band.gain))
                .accessibilityAdjustableAction { direction in
                  s.equalize { $0.changeBand(band.slot) { $0.gain += direction == .increment ? 1 : -1 } }
                }
            }
          }
        }
    }
    .onDisappear { stopWatching() }
  }

  private func point(_ band: EQBand, _ size: CGSize) -> CGPoint {
    CGPoint(
      x: EQAxis.x(band.frequency, size.width),
      y: EQAxis.y(band.kind.hasGain ? band.gain : 0, size.height))
  }

  private func hit(_ location: CGPoint, _ size: CGSize) -> EQBand? {
    func distance(_ band: EQBand) -> CGFloat {
      let at = point(band, size)
      return hypot(at.x - location.x, at.y - location.y)
    }
    let near = s.mix[equalizer: s.eqTarget].bands.filter { distance($0) < 14 }
    // The selected band wins where points overlap.
    return near.first { $0.slot == selected } ?? near.min { distance($0) < distance($1) }
  }

  private func dragged(_ value: DragGesture.Value, _ size: CGSize) {
    if drag == nil {
      guard let band = hit(value.startLocation, size) else {
        selected = nil
        return
      }
      if NSEvent.modifierFlags.contains(.option) && value.translation == .zero {
        selected = nil
        s.equalize { $0.removeBand(band.slot) }
        return
      }
      selected = band.slot
      drag = Drag(slot: band.slot, start: point(band, size), width: band.q)
    }
    guard let drag, abs(value.translation.width) + abs(value.translation.height) > 1 else { return }
    s.equalize { equalizer in
      equalizer.changeBand(drag.slot) { band in
        // Command-drag changes only the width, up for narrower.
        if NSEvent.modifierFlags.contains(.command) {
          band.q = drag.width * pow(2, Float(-value.translation.height / 40))
        } else {
          band.frequency = EQAxis.frequency(x: drag.start.x + value.translation.width, size.width)
          band.gain =
            (EQAxis.gain(y: drag.start.y + value.translation.height, size.height) * 2).rounded() / 2
        }
      }
    }
  }

  private func doubleClicked(_ location: CGPoint, _ size: CGSize) {
    if let band = hit(location, size) {
      s.equalize { $0.changeBand(band.slot) { $0.gain = 0 } }
    } else {
      add(at: location, size)
    }
  }

  private func add(at location: CGPoint, _ size: CGSize, kind: EQBand.Kind? = nil) {
    let hz = EQAxis.frequency(x: location.x, size.width)
    let shape = kind ?? (hz < 40 ? .lowCut : hz > 14000 ? .highCut : .bell)
    var slot: Int?
    s.equalize {
      slot = $0.addBand(shape, frequency: hz, gain: EQAxis.gain(y: location.y, size.height))
    }
    if let slot { selected = slot }
  }

  @ViewBuilder private func menu(_ size: CGSize) -> some View {
    let location = hover ?? CGPoint(x: size.width / 2, y: size.height / 2)
    if let band = hit(location, size) {
      ForEach(EQBand.Kind.allCases, id: \.self) { kind in
        Button(kind.title) { s.equalize { $0.changeBand(band.slot) { $0.kind = kind } } }
      }
      Divider()
      Button(band.isEnabled ? "Turn Off" : "Turn On") {
        s.equalize { $0.changeBand(band.slot) { $0.isEnabled.toggle() } }
      }
      Button("Remove Band") {
        selected = nil
        s.equalize { $0.removeBand(band.slot) }
      }
    } else {
      ForEach(EQBand.Kind.allCases, id: \.self) { kind in
        Button("Add \(kind.title)") { add(at: location, size, kind: kind) }
      }
    }
  }

  /// Scrolling over a point changes its width. Elsewhere scroll events pass through as usual.
  private func watchScroll(_ size: CGSize) {
    guard scroll == nil else { return }
    scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
      let used = MainActor.assumeIsolated { () -> Bool in
        guard let hover, let band = hit(hover, size) else { return false }
        let delta = Float(event.scrollingDeltaY) / (event.hasPreciseScrollingDeltas ? 60 : 4)
        selected = band.slot
        s.scrollWidth(slot: band.slot, factor: pow(2, delta), at: event.timestamp)
        return true
      }
      return used ? nil : event
    }
  }

  private func stopWatching() {
    if let scroll { NSEvent.removeMonitor(scroll) }
    scroll = nil
  }

  @ViewBuilder private func readout(_ size: CGSize) -> some View {
    if let hover {
      let band =
        drag.flatMap { d in s.mix[equalizer: s.eqTarget].bands.first { $0.slot == d.slot } }
        ?? hit(hover, size)
      let hz = band?.frequency ?? EQAxis.frequency(x: hover.x, size.width)
      let gain = band?.gain ?? EQAxis.gain(y: hover.y, size.height)
      Text(
        "\(EQAxis.text(hz))  \(String(format: "%+.1f dB", gain))"
          + (band.map { String(format: "  Q %.2f", $0.q) } ?? "")
      )
      .font(.caption2.monospacedDigit()).padding(.horizontal, 5).padding(.vertical, 2)
      .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
      .padding(4).allowsHitTesting(false)
    }
  }

  private func draw(_ bands: [EQBand], in context: GraphicsContext, size: CGSize) {
    let hz = (0...240).map { Analyzer.frequency(column: Double($0) * Double(Analyzer.columns) / 240) }
    func curve(_ list: [EQBand]) -> Path {
      let db = EQ.response(of: list, rate: s.rate, at: hz)
      var path = Path()
      for i in hz.indices {
        let point = CGPoint(
          x: EQAxis.x(hz[i], size.width),
          y: EQAxis.y(max(-30, db[i]), size.height))
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
      }
      return path
    }
    // The selected band's own shape, shaded to the 0 dB line.
    if let band = bands.first(where: { $0.slot == selected && $0.isEnabled }) {
      var area = curve([band])
      area.addLine(to: CGPoint(x: size.width, y: size.height / 2))
      area.addLine(to: CGPoint(x: 0, y: size.height / 2))
      area.closeSubpath()
      context.fill(area, with: .color(color(band.slot).opacity(0.22)))
    }
    context.stroke(
      curve(bands),
      with: .color(Color.signal.opacity(s.mix[equalizer: s.eqTarget].bypassed ? 0.3 : 1)),
      lineWidth: 2)
    for band in bands {
      let center = point(band, size)
      let radius: CGFloat = band.slot == selected ? 7 : 5.5
      let knob = Path(
        ellipseIn: CGRect(
          x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
      context.fill(knob, with: .color(color(band.slot).opacity(band.isEnabled ? 1 : 0.25)))
      context.stroke(
        knob, with: .color(.white.opacity(band.slot == selected ? 1 : 0.6)),
        lineWidth: band.slot == selected ? 2 : 1)
    }
  }
}
