import ShedAudio
import ShedCore
import SwiftUI

/// The five bands over a live spectrum of what you hear.
struct Equalizer: View {
  let s: Session
  private static let names = [
    ("80", "80 hertz"), ("250", "250 hertz"), ("1k", "1 kilohertz"), ("4k", "4 kilohertz"),
    ("12k", "12 kilohertz"),
  ]
  var body: some View {
    SidebarHeader(title: "Equalizer") {
      Button("Flat") { s.edit { $0.eq = Array(repeating: 0, count: 5) } }
        .controlSize(.small).disabled(s.p.eq.allSatisfy { $0 == 0 })
    }
    ZStack {
      SpectrumView(meters: s.meters)
      EqualizerCurve(s: s)
    }
    .frame(height: 140)
    .background(Color.black.opacity(0.25))
    .clipShape(.rect(cornerRadius: 7))
    .help("Drag a band up or down. Double-click to reset it.")
    HStack(spacing: 0) {
      ForEach(Self.names.indices, id: \.self) { i in
        let gain = Int(s.p.eq[i])
        VStack(spacing: 1) {
          Text(gain == 0 ? "0" : String(format: "%+d", gain)).font(.caption.monospacedDigit())
            .foregroundStyle(gain == 0 ? .secondary : .primary)
          Text(Self.names[i].0).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.names[i].1).accessibilityValue("\(gain) decibels")
        .accessibilityAdjustableAction { set(i, gain + ($0 == .increment ? 1 : -1)) }
        .focusable(interactions: .activate)
        .onMoveCommand { move in
          if move == .up { set(i, gain + 1) }
          if move == .down { set(i, gain - 1) }
        }
      }
    }
    OutputMeter(meters: s.meters)
    Picker("Channels", selection: s.binding(\.mode)) {
      ForEach(ChannelMode.allCases, id: \.self) { Text($0.title).tag($0) }
    }
  }
  private func set(_ band: Int, _ gain: Int) {
    let next = Float(min(15, max(-15, gain)))
    if next != s.p.eq[band] { s.edit { $0.eq[band] = next } }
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
}

private struct SpectrumView: View {
  let meters: Meters
  var body: some View {
    let spectrum = meters.spectrum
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
      guard !spectrum.isEmpty else { return }
      var line = Path()
      for (i, db) in spectrum.enumerated() {
        let x = size.width * (CGFloat(i) + 0.5) / CGFloat(spectrum.count)
        // -72 to 0 dB fills the graph from bottom to top.
        let y = size.height * CGFloat(min(1, max(0, -db / 72)))
        if i == 0 {
          line.move(to: CGPoint(x: 0, y: y))
        }
        line.addLine(to: CGPoint(x: x, y: y))
      }
      var area = line
      area.addLine(to: CGPoint(x: size.width, y: size.height))
      area.addLine(to: CGPoint(x: 0, y: size.height))
      area.closeSubpath()
      context.fill(area, with: .color(Color.drums.opacity(0.25)))
      context.stroke(line, with: .color(Color.drums.opacity(0.7)), lineWidth: 1)
    }
    .accessibilityHidden(true)
  }
}

private struct EqualizerCurve: View {
  let s: Session
  @State private var dragging: Int?

  var body: some View {
    GeometryReader { geo in
      Canvas { context, size in
        let hz = (0...120).map { Analyzer.frequency(column: Double($0) * 0.8) }
        let db = EQ.response(gains: s.p.eq, rate: s.rate, at: hz)
        var curve = Path()
        for i in hz.indices {
          let point = CGPoint(x: EQAxis.x(hz[i], size.width), y: EQAxis.y(db[i], size.height))
          if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
        }
        context.stroke(curve, with: .color(Color("AccentColor")), lineWidth: 2)
        for (i, band) in EQ.bands.enumerated() {
          let centre = CGPoint(
            x: EQAxis.x(band, size.width), y: EQAxis.y(s.p.eq[i], size.height))
          let radius: CGFloat = dragging == i ? 7 : 5.5
          let knob = Path(
            ellipseIn: CGRect(
              x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
          context.fill(knob, with: .color(Color.white))
          context.stroke(knob, with: .color(Color("AccentColor")), lineWidth: 2)
        }
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 1)
          .onChanged { value in
            let band = dragging ?? nearest(value.startLocation.x, geo.size.width)
            dragging = band
            let height = geo.size.height
            let gain = (height / 2 - value.location.y) / (height / 2) * EQAxis.range
            let next = Float(min(15, max(-15, gain)).rounded())
            if next != s.p.eq[band] { s.edit { $0.eq[band] = next } }
          }
          .onEnded { _ in dragging = nil }
      )
      .simultaneousGesture(
        SpatialTapGesture(count: 2).onEnded { tap in
          let band = nearest(tap.location.x, geo.size.width)
          if s.p.eq[band] != 0 { s.edit { $0.eq[band] = 0 } }
        }
      )
    }
    .accessibilityHidden(true)
  }

  private func nearest(_ x: CGFloat, _ width: CGFloat) -> Int {
    EQ.bands.indices.min {
      abs(EQAxis.x(EQ.bands[$0], width) - x) < abs(EQAxis.x(EQ.bands[$1], width) - x)
    }!
  }
}
