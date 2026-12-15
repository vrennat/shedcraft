import ShedCore
import SwiftUI

/// Stands where the stem strips will, filling as the stems are separated.
struct StemPlaceholders: View {
  let s: Session
  var body: some View {
    let model = s.p.separationModel
    let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: model.sources.count > 4 ? 3 : 4)
    LazyVGrid(columns: columns, spacing: 4) {
      ForEach(model.slots, id: \.self) { StemPlaceholder(s: s, kind: $0) }
    }
  }
}

private struct StemPlaceholder: View {
  let s: Session
  let kind: StemKind

  var body: some View {
    let amount = s.importProgress?.active == .stems ? s.fraction : 0
    RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06))
      .overlay { StemFill(amount: amount, color: kind.color).clipShape(.rect(cornerRadius: 5)) }
      .overlay(alignment: .leading) {
        Text(kind.rawValue.capitalized).font(.system(size: 11, weight: .bold))
          .foregroundStyle(Color.ink).padding(.horizontal, 6)
      }
      .frame(height: 28).frame(maxWidth: .infinity)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(kind.rawValue.capitalized) stem, still being separated")
  }
}

/// Progress arrives once per slice of the recording. The fill takes about as long
/// to reach each value as the last one took to arrive, so it keeps moving between
/// them and never runs ahead of the work.
private struct StemFill: View {
  let amount: Double
  let color: Color
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var shown = 0.0
  @State private var reported = Date.now

  var body: some View {
    GeometryReader { geo in
      Rectangle().fill(color.opacity(0.35)).frame(width: geo.size.width * shown)
    }
    .onAppear { shown = amount }
    .onChange(of: amount) { _, next in
      let gap = min(3, max(0.1, -reported.timeIntervalSinceNow))
      reported = .now
      withAnimation(reduceMotion || next < shown ? nil : .linear(duration: gap)) { shown = next }
    }
  }
}

/// What an empty window shows between choosing a recording and its workspace.
struct OpeningView: View {
  let name: String
  var body: some View {
    VStack(spacing: 12) {
      ProgressView().controlSize(.small)
      Text("Opening \(name)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }
    .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
