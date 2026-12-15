import SwiftUI

struct ImportProgress {
  enum Stage: Int, CaseIterable {
    // In the order they run. Chords are read once, after the stems that sharpen them.
    case models, beats, stems, chart
    var title: String {
      switch self {
      case .models: "Models"
      case .beats: "Beats"
      case .stems: "Stems"
      case .chart: "Chords & sections"
      }
    }
  }
  var active = Stage.models
  var failures: [Stage: String] = [:]
  var modelIndex = 0

  /// Stems are still on their way, so their place in the mixer is held.
  var awaitingStems: Bool { active.rawValue <= Stage.stems.rawValue && failures[.stems] == nil }

  // Equal stage spans show completed work, not an estimate of time remaining.
  func portion(_ fraction: Double) -> Double {
    let withinStage =
      switch active {
      case .models: (Double(modelIndex) + fraction) / 3
      default: fraction
      }
    return (Double(active.rawValue) + withinStage) / Double(Stage.allCases.count)
  }

  var summary: String {
    let detail = Stage.allCases.compactMap { stage in
      failures[stage].map { "\(stage.title): \($0)" }
    }.joined(separator: " ")
    let names = Stage.allCases.filter { failures[$0] != nil }.map(\.title)
    return "Analysis incomplete (\(names.joined(separator: ", "))). " + detail
  }
}

struct ImportStatus: View {
  let progress: ImportProgress
  let detail: String
  let fraction: Double
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 12) {
      ForEach(ImportProgress.Stage.allCases, id: \.self) { stage in
        stageLabel(stage)
      }
      bar
      Text(detail).lineLimit(1).tip("Import analysis", detail)
    }
  }

  private var bar: some View {
    let amount = progress.portion(fraction)
    return Capsule().fill(.primary.opacity(0.14))
      .frame(width: 105, height: 5)
      .overlay(alignment: .leading) {
        Capsule().fill(
          LinearGradient(colors: [.loopInk, .cue], startPoint: .leading, endPoint: .trailing)
        )
        .frame(width: 105 * amount)
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: amount)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Import analysis")
      .accessibilityValue(amount.formatted(.percent.precision(.fractionLength(0))))
  }

  private func stageLabel(_ stage: ImportProgress.Stage) -> some View {
    let failed = progress.failures[stage]
    let done = stage.rawValue < progress.active.rawValue
    let active = stage == progress.active
    let state = failed ?? (done ? "Complete" : active ? detail : "Waiting")
    let symbol =
      failed != nil
      ? "exclamationmark.triangle.fill"
      : done ? "checkmark.circle.fill" : active ? "waveform" : "circle"
    return HStack(spacing: 4) {
      Image(systemName: symbol)
        .foregroundStyle(failed != nil || active ? Color.cue : done ? .loopInk : .ink)
      Text(stage.title).fontWeight(active ? .bold : .medium)
    }
    .fixedSize().accessibilityElement(children: .ignore)
    .accessibilityLabel(stage.title).accessibilityValue(state)
    .tip(stage.title, state)
  }
}

/// Animate only the newly inserted result. SwiftUI interpolates opacity and
/// translation without a playback clock or a new transaction on the deck.
struct ResultArrival: ViewModifier {
  let animate: Bool
  var delay = 0.0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var arrived = false

  func body(content: Content) -> some View {
    let waiting = animate && !reduceMotion && !arrived
    content.opacity(waiting ? 0 : 1).offset(y: waiting ? 6 : 0)
      .onAppear {
        withAnimation(waiting ? .easeOut(duration: 0.32).delay(delay) : nil) {
          arrived = true
        }
      }
  }
}
