import ShedCore
import SwiftUI

/// Stands where the four stem strips will, filling as the stems are separated.
struct StemPlaceholders: View {
  let s: Session
  var body: some View {
    HStack(spacing: 10) {
      ForEach(StemKind.allCases, id: \.self) { StemPlaceholder(s: s, kind: $0) }
    }
  }
}

private struct StemPlaceholder: View {
  let s: Session
  let kind: StemKind

  var body: some View {
    let amount = s.importProgress?.active == .stems ? s.fraction : 0
    RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06))
      .overlay {
        GeometryReader { geo in
          Rectangle().fill(kind.color.opacity(0.35)).frame(width: geo.size.width * amount)
        }.clipShape(.rect(cornerRadius: 5))
      }
      .overlay(alignment: .leading) {
        Text(kind.rawValue.capitalized).font(.system(size: 11, weight: .bold))
          .foregroundStyle(Color.ink).padding(.horizontal, 6)
      }
      .frame(height: 28).frame(maxWidth: .infinity)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(kind.rawValue.capitalized) stem, still being separated")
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
