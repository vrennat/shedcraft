import SwiftUI

extension Notification.Name {
  /// Posted when the space bar is pressed while a number is being typed.
  static let scrubValueSpace = Notification.Name("ShedcraftScrubValueSpace")
}

/// A number that reads as text: drag it to change it, click it to type, Option-click to reset.
struct ScrubValue: View {
  let label: String
  let text: String
  /// Where the value sits on the scale a drag moves along.
  let position: Double
  let perPoint: Double
  /// How far one VoiceOver adjustment moves.
  let step: Double
  let move: (Double) -> Void
  let type: (String) -> Void
  let reset: () -> Void
  var font = Font.caption.monospacedDigit()
  var height: CGFloat = 22
  @State private var start: Double?
  @State private var typing: String?
  /// Watches for the second click of a double click, which lands on the text field.
  @State private var secondClick: Any?
  @FocusState private var focused: Bool

  var body: some View {
    Group {
      if typing != nil {
        TextField(label, text: Binding(get: { typing ?? "" }, set: { typing = $0 }))
          .textFieldStyle(.plain).multilineTextAlignment(.center)
          .focused($focused)
          .onSubmit { commit() }
          .onExitCommand { typing = nil }
          // A number never holds a space, so the bar keeps meaning play and pause here too.
          .onKeyPress(.space) {
            commit()
            NotificationCenter.default.post(name: .scrubValueSpace, object: nil)
            return .handled
          }
          .onChange(of: focused) { _, on in if !on { commit() } }
          .onDisappear { stopWatching() }
      } else {
        Text(text).frame(maxWidth: .infinity)
          .contentShape(Rectangle())
          .gesture(drag)
          .pointerStyle(.frameResize(position: .top))
          .focusable(interactions: .activate)
          .onMoveCommand { direction in
            switch direction {
            case .up, .right: move(position + step)
            case .down, .left: move(position - step)
            @unknown default: break
            }
          }
      }
    }
    .font(font)
    .frame(maxWidth: .infinity, minHeight: height)
    .background(.primary.opacity(0.07), in: .rect(cornerRadius: 5))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityValue(text)
    .accessibilityAdjustableAction { move(position + ($0 == .increment ? step : -step)) }
    .tip(label, "Drag to change, Shift for fine steps. Click to type, double-click to reset.")
  }

  /// The size of a headline control, such as the transport's speed and pitch.
  func prominent() -> ScrubValue {
    var copy = self
    copy.font = .system(size: 15, weight: .semibold).monospacedDigit()
    copy.height = 24
    return copy
  }

  private var drag: some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        let travel = value.translation.width - value.translation.height
        guard start != nil || abs(travel) > 2 else { return }
        let from = start ?? position
        start = from
        let fine = NSEvent.modifierFlags.contains(.shift) ? 0.1 : 1
        move(from + Double(travel) * perPoint * fine)
      }
      .onEnded { _ in
        if start != nil {
          start = nil
        } else if NSEvent.modifierFlags.contains(.option) {
          reset()
        } else {
          typing = text
          focused = true
          watchForSecondClick()
        }
      }
  }

  private func watchForSecondClick() {
    stopWatching()
    let deadline = ProcessInfo.processInfo.systemUptime + NSEvent.doubleClickInterval
    secondClick = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
      let double = event.clickCount > 1 && event.timestamp <= deadline
      stopWatching()
      guard double else { return event }
      typing = nil
      reset()
      return nil
    }
  }

  private func stopWatching() {
    if let secondClick { NSEvent.removeMonitor(secondClick) }
    secondClick = nil
  }

  private func commit() {
    if let typing, typing != text { type(typing) }
    typing = nil
  }

  /// The number in what someone typed, with "k" meaning thousands.
  static func number(_ text: String) -> Double? {
    let lower = text.lowercased()
    let digits = lower.filter { "0123456789.-".contains($0) }
    guard let value = Double(digits), value.isFinite else { return nil }
    return lower.contains("k") ? value * 1000 : value
  }
}

extension ScrubValue {
  static func linear(
    _ label: String, _ text: String, value: Binding<Double>, range: ClosedRange<Double>,
    step: Double, reset: Double, perPoint: Double
  ) -> ScrubValue {
    func set(_ input: Double) {
      let rounded = (input / step).rounded() * step
      let next = min(range.upperBound, max(range.lowerBound, rounded))
      if next != value.wrappedValue { value.wrappedValue = next }
    }
    return ScrubValue(
      label: label, text: text, position: value.wrappedValue, perPoint: perPoint, step: step,
      move: set, type: { if let x = number($0) { set(x) } }, reset: { set(reset) })
  }

  static func integer(
    _ label: String, _ text: String, value: Binding<Int>, range: ClosedRange<Double>, reset: Double
  ) -> ScrubValue {
    let number = Binding<Double>(
      get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0) })
    return linear(
      label, text, value: number, range: range, step: 1, reset: reset,
      perPoint: range.upperBound > 50 ? 0.5 : 0.1)
  }
}
