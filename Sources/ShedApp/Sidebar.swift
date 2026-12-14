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
  var color = Color("AccentColor")
  var step = 0.02
  @Environment(\.isEnabled) private var enabled
  private let knob: CGFloat = 14

  private func point(_ p: Double, in size: CGSize) -> CGPoint {
    let length = max(1, (vertical ? size.height : size.width) - knob)
    return vertical
      ? CGPoint(x: size.width / 2, y: knob / 2 + (1 - p) * length)
      : CGPoint(x: knob / 2 + p * length, y: size.height / 2)
  }

  var body: some View {
    GeometryReader { geo in
      let size = geo.size
      let length = max(1, (vertical ? size.height : size.width) - knob)
      let point = { point($0, in: size) }
      ZStack {
        Capsule().fill(.primary.opacity(0.12))
          .frame(width: vertical ? 4 : nil, height: vertical ? nil : 4)
        Capsule().fill(.primary.opacity(0.35))
          .frame(width: vertical ? 12 : 2, height: vertical ? 2 : 12)
          .position(point(rest))
        Path {
          $0.move(to: point(rest))
          $0.addLine(to: point(position))
        }.stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
        Circle().fill(.white).shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
          .frame(width: knob, height: knob).position(point(position))
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { drag in
          let p =
            vertical
            ? 1 - (drag.location.y - knob / 2) / length
            : (drag.location.x - knob / 2) / length
          position = min(1, max(0, p))
        }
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
  var color = Color("AccentColor")
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    Button {
      isOn.toggle()
    } label: {
      Text(title).font(.caption.bold())
        .foregroundStyle(isOn ? Color.black : .secondary)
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

struct SidebarHeader<Trailing: View>: View {
  let title: String
  @ViewBuilder var trailing: Trailing
  var body: some View {
    HStack {
      Text(title).font(.headline)
      Spacer()
      trailing
    }
  }
}
