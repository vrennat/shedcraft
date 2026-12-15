import ShedCore
import ShedAudio
import SwiftUI
import UniformTypeIdentifiers

/// What an empty window offers: a link field, and the songs opened before with
/// where each was left. A file dropped anywhere on it opens.
struct WelcomeView: View {
  let shelf: Shelf
  let youtube: YouTubeImport
  /// Opens a song, and starts it playing if the flag is set.
  let open: (URL, Bool, String?) -> Void
  let choose: () -> Void
  @State private var dropping = false

  var body: some View {
    Group {
      if shelf.entries.isEmpty {
        FirstSong(youtube: youtube, choose: choose)
      } else {
        VStack(alignment: .leading, spacing: 36) {
          LinkField(youtube: youtube, choose: choose)
          SongList(shelf: shelf, open: open)
        }
        .frame(width: 860)
        .padding(.top, 72)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
    }
    .safeAreaInset(edge: .bottom) {
      if let notice = shelf.recoveryNotice {
        HStack(spacing: 12) {
          if notice.errors.count > 1 {
            Text("Shedcraft couldn’t open \(notice.errors.count) recovery copies. They’re still in the Recovery folder.")
          } else if case .newer(let version) = notice.errors.first {
            Text("Update Shedcraft to recover a project saved in format \(version).")
          } else if let error = notice.errors.first {
            Text("Couldn’t open a recovery copy. " + error.localizedDescription)
          }
          Button("Show in Finder") { NSWorkspace.shared.open(notice.folder) }
          Button { shelf.recoveryNotice = nil } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .font(.callout).padding()
      }
    }
    .background(Color.desk)
    .contentShape(Rectangle())
    .overlay {
      if dropping {
        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.signal, lineWidth: 2).padding(10)
      }
    }
    .alert("Couldn’t remove the song", isPresented: Binding(
      get: { shelf.removalFailure != nil }, set: { if !$0 { shelf.removalFailure = nil } })
    ) { Button("OK") { shelf.removalFailure = nil } } message: {
      Text(shelf.removalFailure ?? "")
    }
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first(where: Self.opens) else { return false }
      open(url, false, nil)
      return true
    } isTargeted: {
      dropping = $0
    }
  }

  static func opens(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    guard ext != "shed" else { return true }
    guard let type = UTType(filenameExtension: ext) else { return false }
    return type.conforms(to: .audio) || type.conforms(to: .movie)
  }
}

/// A pasted YouTube link starts the download at once.
private struct LinkRow: View {
  let placeholder: String
  @Bindable var youtube: YouTubeImport
  let choose: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      TextField(placeholder, text: $youtube.link)
        .textFieldStyle(.plain).font(.system(size: 15))
        .padding(.horizontal, 14).frame(height: 40)
        .background(Color.console, in: RoundedRectangle(cornerRadius: 8))
        .disabled(youtube.job != nil)
        .onSubmit { youtube.start() }
        .onChange(of: youtube.link) { if VideoLink(youtube.link) != nil { youtube.start() } }
      Button("Choose file…", action: choose).controlSize(.large)
    }
  }
}

private struct LinkField: View {
  let youtube: YouTubeImport
  let choose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      LinkRow(
        placeholder: "Paste a YouTube link, or drop a file anywhere",
        youtube: youtube, choose: choose)
      DownloadStatus(youtube: youtube).frame(height: 18)
    }
  }
}

private struct DownloadStatus: View {
  let youtube: YouTubeImport
  var body: some View {
    HStack(spacing: 12) {
      if youtube.job != nil {
        ProgressView(value: youtube.fraction).frame(width: 160).controlSize(.small)
      }
      Text(youtube.message).lineLimit(1).textSelection(.enabled)
      if youtube.job != nil {
        Button("Cancel") { youtube.cancel() }.buttonStyle(.link)
      }
    }
    .font(.callout).foregroundStyle(Color.ink).padding(.horizontal, 14)
  }
}

private struct SongList: View {
  let shelf: Shelf
  let open: (URL, Bool, String?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Recent songs").font(.system(size: 13, weight: .medium))
        .foregroundStyle(Color.ink).padding(.horizontal, 10)
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(shelf.entries) { entry in
            SongRow(entry: entry, open: open) { shelf.remove(entry) }
          }
        }
      }.scrollIndicators(.automatic)
    }
  }
}

private struct SongRow: View {
  let entry: LibraryEntry
  let open: (URL, Bool, String?) -> Void
  let remove: () -> Void
  @State private var hovering = false
  @State private var confirmingRemoval = false

  private var summary: LibrarySummary { entry.summary }
  private var recordingHash: String? { summary.origin == .project ? nil : entry.id }

  var body: some View {
    HStack(spacing: 16) {
      PlayButton(lit: hovering) { entry.location.map { open($0, true, recordingHash) } }
        .disabled(entry.location == nil)
      SongName(entry: entry).frame(maxWidth: .infinity, alignment: .leading)
      SongWave(waveform: summary.waveform, loop: summary.loop).frame(width: 180, height: 26)
      Text(details).monospacedDigit().frame(width: 160, alignment: .leading)
      Text(summary.leftOff).frame(width: 190, alignment: .leading)
      RemoveButton(title: summary.title) { confirmingRemoval = true }.opacity(hovering ? 1 : 0)
    }
    .lineLimit(1).font(.callout).foregroundStyle(Color.ink)
    .opacity(entry.location == nil ? 0.55 : 1)
    .padding(.horizontal, 10).frame(height: 52)
    .background(
      Color.console.opacity(hovering ? 0.55 : 0), in: RoundedRectangle(cornerRadius: 8))
    .contentShape(Rectangle())
    .onTapGesture { entry.location.map { open($0, false, recordingHash) } }
    .onHover { hovering = $0 }
    .contextMenu { Button("Remove from Recents…") { confirmingRemoval = true } }
    .alert("Remove “\(summary.title)” from Recents?", isPresented: $confirmingRemoval) {
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive, action: remove)
    } message: {
      if summary.origin == .project {
        Text("The project will stay on disk.")
      } else {
        Text("This deletes the saved loops, edits and mix for this song. Your audio file stays on disk.")
      }
    }
  }

  private var details: String {
    let seconds = Int(summary.seconds.rounded())
    let parts = [
      summary.musicalKey, summary.bpm.map { "\(Int($0.rounded())) BPM" },
      String(format: "%d:%02d", seconds / 60, seconds % 60),
    ]
    return parts.compactMap { $0 }.joined(separator: " · ")
  }
}

private struct SongName: View {
  let entry: LibraryEntry
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(entry.summary.title).font(.system(size: 14, weight: .medium))
        .foregroundStyle(.primary).truncationMode(.middle)
      Text(source + " · opened " + Self.relative(entry.summary.opened))
    }
  }

  private var source: String {
    guard entry.location != nil else { return "File not found" }
    switch entry.summary.origin {
    case .file: return "File"
    case .youtube: return "YouTube"
    case .project: return "Project"
    }
  }

  private static let relativeFormat: RelativeDateTimeFormatter = {
    let format = RelativeDateTimeFormatter()
    format.dateTimeStyle = .named
    return format
  }()

  static func relative(_ date: Date) -> String {
    let now = Date()
    if now.timeIntervalSince(date) < 60 { return "just now" }
    return relativeFormat.localizedString(for: date, relativeTo: now)
  }
}

private struct PlayButton: View {
  let lit: Bool
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Image(systemName: "play.fill").font(.system(size: 11))
        .foregroundStyle(lit ? Color.signal : Color.ink)
        .frame(width: 30, height: 30)
        .background(Circle().fill(Color.console))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Play")
  }
}

private struct RemoveButton: View {
  let title: String
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 18)
    }
    .buttonStyle(.plain)
    .tip("Remove from list", "The song's own file stays where it is.")
    .accessibilityLabel("Remove \(title) from the list")
  }
}

/// The whole song, with the loop being practiced drawn in the loop color.
private struct SongWave: View {
  let waveform: [UInt8]
  let loop: ClosedRange<Double>?

  var body: some View {
    Canvas { context, size in
      if let loop {
        let span = CGRect(
          x: loop.lowerBound * size.width, y: 0,
          width: max(2, (loop.upperBound - loop.lowerBound) * size.width), height: size.height)
        context.fill(Path(span), with: .color(Color.loopInk.opacity(0.16)))
      }
      let step = size.width / CGFloat(max(1, waveform.count))
      for (i, peak) in waveform.enumerated() {
        let height = max(1, CGFloat(peak) / 255 * size.height)
        let x = CGFloat(i) * step
        let bar = CGRect(x: x, y: (size.height - height) / 2, width: max(1, step - 0.5), height: height)
        let inside = loop?.contains(Double(x + step / 2) / Double(size.width)) ?? false
        context.fill(Path(bar), with: .color(inside ? Color.loopInk : Color.ink.opacity(0.55)))
      }
    }
    .accessibilityHidden(true)
  }
}

private struct FirstSong: View {
  let youtube: YouTubeImport
  let choose: () -> Void

  var body: some View {
    VStack(spacing: 32) {
      StemSketch().frame(width: 560, height: 176)
      VStack(spacing: 4) {
        LinkRow(placeholder: "Paste a YouTube link or drop a file", youtube: youtube, choose: choose)
          .frame(width: 520)
        DownloadStatus(youtube: youtube).frame(width: 520, height: 18, alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The mixer colors and a practice loop.
private struct StemSketch: View {
  var body: some View {
    Canvas { context, size in
      let stems = SeparationModel.six.slots
      let lane = (size.height - CGFloat(stems.count - 1) * 8) / CGFloat(stems.count)
      let loop = CGRect(x: size.width * 0.42, y: 0, width: size.width * 0.2, height: size.height)
      context.fill(Path(roundedRect: loop, cornerRadius: 6), with: .color(Color.loopInk.opacity(0.14)))
      for (row, kind) in stems.enumerated() {
        let mid = CGFloat(row) * (lane + 8) + lane / 2
        let bars = Int(size.width / 4)
        for i in 0..<bars {
          let x = CGFloat(i) * 4 + 1
          let amp = Self.peak(kind, i, bars)
          let h = max(1.5, amp * lane)
          let inside = loop.minX <= x && x <= loop.maxX
          context.fill(
            Path(roundedRect: CGRect(x: x, y: mid - h / 2, width: 2.5, height: h), cornerRadius: 1),
            with: .color(kind.color.opacity(inside ? 1 : 0.55)))
        }
      }
      for x in [loop.minX, loop.maxX] {
        context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(Color.loopInk))
      }
    }
    .accessibilityHidden(true)
  }

  private static func noise(_ i: Int, _ seed: Double) -> Double {
    let v = sin(Double(i) * 12.9898 + seed * 78.233) * 43758.5453
    return v - v.rounded(.down)
  }

  /// A believable level for each kind of part: hits, a steady line, phrases, a wash.
  private static func peak(_ kind: StemKind, _ i: Int, _ count: Int) -> CGFloat {
    let t = Double(i) / Double(count)
    let swell = 0.8 + 0.2 * sin(t * .pi * 3.2 + 2.2)
    switch kind {
    case .drums: return CGFloat((i % 8 == 0 ? 0.95 : 0.15 + 0.3 * noise(i, 1)) * swell)
    case .bass: return CGFloat((0.35 + 0.3 * abs(sin(t * 38))) * swell)
    case .vocals:
      let phrase = sin(t * .pi * 7) > -0.2 ? 1.0 : 0.0
      return CGFloat(phrase * (0.25 + 0.6 * noise(i, 3)) * swell)
    case .guitar: return CGFloat((i % 4 == 0 ? 0.8 : 0.34) * noise(i, 6) * swell)
    case .piano:
      let decay: Double = exp(-Double(i % 12) / 5.0)
      let velocity = 0.55 + 0.4 * noise(i, 7)
      return CGFloat(decay * velocity * swell)
    case .other, .horns, .strings, .organ, .synth: return CGFloat((0.3 + 0.55 * noise(i, 5)) * swell)
    }
  }
}
