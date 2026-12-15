import SwiftUI

/// Sizes set by hand, kept across launches for every song.
enum LayoutPreference {
  static let chartSize = "layout.chartSize"
  /// The waveform's share of the space it splits with the chart or piano roll. 0 means unset.
  static let waveShare = "layout.waveShare"
  /// The equalizer's height in points. 0 means unset.
  static let equalizerHeight = "layout.equalizerHeight"
}

/// The chord chart's text size, in steps from the default.
enum ChartSize {
  static let scales: [Double] = [0.75, 0.85, 1, 1.15, 1.3, 1.5, 1.75, 2]
  static let standard = 2

  static func scale(_ step: Int) -> Double { scales[min(max(step, 0), scales.count - 1)] }

  static func change(by delta: Int, defaults: UserDefaults = .standard) {
    let current = defaults.object(forKey: LayoutPreference.chartSize) as? Int ?? standard
    defaults.set(min(max(current + delta, 0), scales.count - 1), forKey: LayoutPreference.chartSize)
  }
  static func reset(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: LayoutPreference.chartSize)
  }
}

/// A strip along a pane's edge that resizes it. Drags follow the pointer in window space,
/// so the strip moving with the layout doesn't feed back into the drag.
struct SplitHandle: View {
  let value: CGFloat
  let range: ClosedRange<CGFloat>
  /// +1 when dragging down grows the value, -1 when dragging up does.
  let direction: CGFloat
  let set: (CGFloat) -> Void
  @State private var start: CGFloat?

  var body: some View {
    Color.clear
      .frame(height: 9).frame(maxWidth: .infinity)
      .contentShape(Rectangle())
      .pointerStyle(.rowResize)
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { drag in
            let from = start ?? value
            start = from
            let next = from + direction * drag.translation.height
            set(range.hold(next))
          }
          .onEnded { _ in start = nil }
      )
      .accessibilityHidden(true)
  }
}

/// `low...high`, or just `low` when there is no room above it.
func span(_ low: CGFloat, _ high: CGFloat) -> ClosedRange<CGFloat> { low...max(low, high) }

extension ClosedRange where Bound == CGFloat {
  func hold(_ value: CGFloat) -> CGFloat { Swift.min(Swift.max(value, lowerBound), upperBound) }
}
