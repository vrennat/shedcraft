import SwiftUI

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
