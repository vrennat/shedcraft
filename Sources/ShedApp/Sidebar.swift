import SwiftUI

/// Shared pieces of the left sidebar.

extension Color {
  // Okabe-Ito, so stems stay distinct with colour-vision deficiencies.
  static let drums = Color(red: 0.34, green: 0.71, blue: 0.91)
  static let bass = Color(red: 0, green: 0.62, blue: 0.45)
  static let vocals = Color(red: 0.80, green: 0.47, blue: 0.65)
  static let other = Color(red: 0.90, green: 0.62, blue: 0)
  static let mute = Color(red: 0.84, green: 0.37, blue: 0)
  static let solo = Color(red: 0.94, green: 0.89, blue: 0.26)
}

/// Mixing-desk travel: most of the fader covers the range you can hear.
enum GainTaper {
  private static let points: [(position: Double, decibels: Double)] =
    [(0, -96), (0.25, -24), (0.75, 0), (1, 12)]
  static func decibels(at position: Double) -> Double {
    let p = min(1, max(0, position))
    let i = points.dropFirst().firstIndex { p <= $0.position }!
    let a = points[i - 1], b = points[i]
    let value = a.decibels + (p - a.position) / (b.position - a.position) * (b.decibels - a.decibels)
    return (value * 2).rounded() / 2
  }
  static func position(of decibels: Double) -> Double {
    let db = min(12, max(-96, decibels))
    let i = points.dropFirst().firstIndex { db <= $0.decibels }!
    let a = points[i - 1], b = points[i]
    return a.position + (db - a.decibels) / (b.decibels - a.decibels) * (b.position - a.position)
  }
}

/// A slider without tick marks that fills from its resting point. Double-click resets it.
struct Fader: View {
  @Binding var position: Double
  let rest: Double
  var vertical = false
  var color = Color.signal
  var step = 0.02
  @Environment(\.isEnabled) private var enabled
  private let knob: CGFloat = 14

  private func point(_ p: Double, in size: CGSize) -> CGPoint {
    let length = max(1, (vertical ? size.height : size.width) - knob)
    return vertical
      ? CGPoint(x: size.width / 2, y: knob / 2 + (1 - p) * length)
      : CGPoint(x: knob / 2 + p * length, y: size.height / 2)
  }

  private func length(_ size: CGSize) -> CGFloat {
    max(1, (vertical ? size.height : size.width) - knob)
  }

  private func drag(to location: CGPoint, in size: CGSize) {
    let offset: CGFloat = (vertical ? location.y : location.x) - knob / 2
    let fraction = Double(offset / length(size))
    position = min(1, max(0, vertical ? 1 - fraction : fraction))
  }

  // Kept apart from `body`: Xcode 26 cannot type-check it as one expression.
  private func rail(_ size: CGSize) -> some View {
    let from: CGPoint = point(rest, in: size)
    let to: CGPoint = point(position, in: size)
    var fill = Path()
    fill.move(to: from)
    fill.addLine(to: to)
    let groove = Capsule().fill(Color.primary.opacity(0.12))
      .frame(width: vertical ? 4 : nil, height: vertical ? nil : 4)
    let notch = Capsule().fill(Color.primary.opacity(0.35))
      .frame(width: vertical ? 12 : 2, height: vertical ? 2 : 12)
      .position(from)
    let level = fill.stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
    let thumb = Circle().fill(Color.white)
      .shadow(color: Color.black.opacity(0.35), radius: 1.5, y: 1)
      .frame(width: knob, height: knob)
      .position(to)
    return ZStack {
      groove
      notch
      level
      thumb
    }
  }

  var body: some View {
    GeometryReader { geo in
      rail(geo.size)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { drag(to: $0.location, in: geo.size) }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded { position = rest })
    }
    .frame(width: vertical ? 24 : nil, height: vertical ? nil : 18)
    .opacity(enabled ? 1 : 0.4)
    .focusable(enabled, interactions: .activate)
    .onMoveCommand { move in
      switch move {
      case .up, .right: position = min(1, position + step)
      case .down, .left: position = max(0, position - step)
      @unknown default: break
      }
    }
    .accessibilityAdjustableAction {
      position = min(1, max(0, position + ($0 == .increment ? step : -step)))
    }
  }
}

/// A compact on/off button that fills with colour when on.
struct Chip: View {
  let title: String
  @Binding var isOn: Bool
  var color = Color.signal
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    Button {
      isOn.toggle()
    } label: {
      Text(title).font(.system(size: 11, weight: .bold))
        .foregroundStyle(isOn ? Color.black : .ink)
        .frame(minWidth: 16).padding(.horizontal, 5).frame(height: 20)
        .background(
          isOn ? AnyShapeStyle(color) : AnyShapeStyle(.primary.opacity(0.1)),
          in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).opacity(enabled ? 1 : 0.4)
    .accessibilityAddTraits(.isToggle).accessibilityValue(isOn ? "On" : "Off")
  }
}

/// Label on the left, value and stepper aligned on the right.
struct StepRow<Value: Strideable>: View {
  let label: String
  let text: String
  @Binding var value: Value
  let range: ClosedRange<Value>
  var step: Value.Stride = 1
  var body: some View {
    HStack(spacing: 6) {
      Text(label)
      Spacer()
      Text(text).monospacedDigit().foregroundStyle(.secondary)
      Stepper(label, value: $value, in: range, step: step).labelsHidden()
        .accessibilityValue(text)
    }
  }
}

/// A section title that folds its section away.
struct SidebarHeader<Trailing: View>: View {
  let title: String
  @Binding var open: Bool
  @ViewBuilder var trailing: Trailing
  var body: some View {
    HStack {
      Button {
        open.toggle()
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
          Text(title).font(.system(size: 12, weight: .bold)).tracking(0.35)
        }.contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(.isHeader)
      .accessibilityValue(open ? "Expanded" : "Collapsed")
      Spacer()
      trailing
    }
  }
}
