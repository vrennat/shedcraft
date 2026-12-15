import ShedAnalysis
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

extension Session {
  var rollRange: Range<Int64> {
    guard let loop = timelineLoop else { return 0..<length }
    return loop.lowerBound..<loop.upperBound
  }
  var currentNotes: [PitchNote] { rollCache.entries[rollInput]?.notes ?? [] }
  var canExportNotes: Bool {
    let range = rollRange
    return currentNotes.contains { $0.end > range.lowerBound && $0.start < range.upperBound }
  }

  func exportNotes(snapped: Bool) {
    let range = rollRange
    let notes = currentNotes.compactMap { $0.clipped(to: range) }
    guard !suspended, !notes.isEmpty else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "mid") ?? .data]
    panel.nameFieldStringValue = snapped ? "Beats.mid" : "Notes.mid"
    panel.message = "Choose a new file for the detected notes at source pitch."
    guard panel.runModal() == .OK, let url = panel.url, !suspended else { return }
    do {
      let data = try NoteMIDI.encode(notes, range: range, rate: rate, grid: snapped ? timing : nil)
      try data.write(to: url, options: .withoutOverwriting)
    } catch { NSAlert(error: error).runModal() }
  }
}

struct PianoRoll: View {
  static let gutter: CGFloat = 46
  let s: Session

  var body: some View {
    RollGrid(s: s).onChange(of: s.rollInput) { s.rollKeys = nil }
  }
}

/// The piano roll's controls, on the right of the view bar.
struct RollOptions: View {
  @Bindable var s: Session

  var body: some View {
    HStack(spacing: 10) {
      Picker("Source", selection: $s.rollStem) {
        Text("Original").tag(Optional<StemKind>.none)
        ForEach(s.rollSources.compactMap(\.kind), id: \.self) { kind in
          Text(kind.rawValue.capitalized).tag(Optional(kind))
        }
      }.frame(width: 150)
      if s.importProgress == nil { detection }
      Toggle("Spectrum", isOn: $s.rollSpectrum).toggleStyle(.checkbox)
        .tip("Spectrum", "Show faint pitch energy behind the notes.")
      Button("Fit keys") { s.rollKeys = nil }
        .tip(
          "Fit keys",
          "Fit visible notes. Scroll on the piano keys to move, pinch or ⌘/⌥-scroll to zoom.")
      Menu("Export MIDI") {
        Button("Raw") { s.exportNotes(snapped: false) }
        Button("Beat-quantized") { s.exportNotes(snapped: true) }
      }.disabled(!s.canExportNotes).fixedSize()
        .tip(
          "Export MIDI", "Export notes at source pitch in the active loop or the whole recording.")
    }
    .font(.callout)
  }

  @ViewBuilder private var detection: some View {
    let data = s.rollCache.entries[s.rollInput]
    if let failure = data?.noteError ?? (s.rollSpectrum ? data?.spectrumError : nil) {
      Button("Retry") { s.rollCache.retry(s.rollInput) }.tip("Roll analysis failed", failure)
    } else if let notes = data?.notes {
      Text(notes.isEmpty ? "No notes detected" : "\(notes.count) notes")
        .foregroundStyle(Color.ink).monospacedDigit()
    } else if s.rollCache.missingModel {
      Button("Download Basic Pitch…") { s.runModel(.pitch) }.disabled(s.job != nil)
        .tip("Detect notes", "Review the model license and download once for local note detection.")
    } else {
      Text("Detecting notes…").foregroundStyle(Color.ink)
    }
    if data?.notes == nil && data?.noteError == nil && !s.rollCache.missingModel
      || s.rollSpectrum && data?.spectrum == nil && data?.spectrumError == nil
    {
      ProgressView().controlSize(.mini).accessibilityLabel("Preparing piano roll")
    }
  }
}
