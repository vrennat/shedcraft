import SwiftUI
import UniformTypeIdentifiers

/// What an empty window offers: a place to drop a recording, and the ones
/// practised lately.
struct WelcomeView: View {
  let recents: [URL]
  let open: (URL) -> Void
  let choose: () -> Void
  let youtube: () -> Void
  @State private var dropping = false

  var body: some View {
    VStack(spacing: 32) {
      VStack(spacing: 8) {
        Text("Open a recording").font(.system(size: 22, weight: .semibold))
        Text("Drop an audio or video file here, or a saved project.")
          .foregroundStyle(Color.ink)
        HStack(spacing: 10) {
          Button("Choose File…", action: choose).buttonStyle(.borderedProminent)
          Button("Add from YouTube…", action: youtube)
        }.controlSize(.large).padding(.top, 10)
      }
      let shown = Self.shown(recents)
      if !shown.isEmpty { list(shown) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .overlay {
      if dropping {
        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.signal, lineWidth: 2).padding(10)
      }
    }
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first(where: Self.opens) else { return false }
      open(url)
      return true
    } isTargeted: {
      dropping = $0
    }
  }

  private func list(_ urls: [URL]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Recent").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.ink)
        .padding(.bottom, 6)
      ForEach(urls, id: \.self) { url in
        Divider()
        Button {
          open(url)
        } label: {
          HStack(spacing: 12) {
            Text(url.deletingPathExtension().lastPathComponent)
              .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Text(url.pathExtension == "shed" ? "Project" : "Recording")
              .font(.callout).foregroundStyle(Color.ink)
          }
          .padding(.vertical, 9).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }.frame(width: 420)
  }

  static func shown(_ urls: [URL]) -> [URL] {
    Array(urls.filter { FileManager.default.fileExists(atPath: $0.path) }.prefix(5))
  }

  static func opens(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    guard ext != "shed" else { return true }
    guard let type = UTType(filenameExtension: ext) else { return false }
    return type.conforms(to: .audio) || type.conforms(to: .movie)
  }
}
