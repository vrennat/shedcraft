import ShedAnalysis
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

enum NoteFormat: String, CaseIterable {
  case raw = "Raw MIDI"
  case snapped = "Beat-quantized MIDI"
  case xml = "MusicXML"
}

extension Session {
  var rollRange: Range<Int64> {
    guard let loop = timelineLoop else { return 0..<length }
    return loop.lowerBound..<loop.upperBound
  }
  /// Notes of every part on show, for export.
  var currentNotes: [PitchNote] {
    rollLayers.flatMap { notes(for: $0) ?? [] }.sorted { $0.start < $1.start }
  }
  var canExportNotes: Bool {
    let range = rollRange
    return currentNotes.contains { $0.end > range.lowerBound && $0.start < range.upperBound }
  }

  func exportNotes(_ format: NoteFormat) {
    let range = rollRange
    let notes = currentNotes.compactMap { $0.clipped(to: range) }
    guard !suspended, !notes.isEmpty else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [
      UTType(filenameExtension: format == .xml ? "musicxml" : "mid") ?? .data
    ]
    panel.nameFieldStringValue = format == .xml ? "Notes.musicxml" : "Notes.mid"
    panel.message = "Choose a new file for the visible notes at source pitch."
    guard panel.runModal() == .OK, let url = panel.url, !suspended else { return }
    do {
      let data: Data
      if format == .xml {
        data = try ChartScore(p).musicXML(notes: notes, range: range)
      } else {
        data = try NoteMIDI.encode(
          notes, range: range, rate: rate, grid: format == .snapped ? timing : nil)
      }
      try data.write(to: url, options: .withoutOverwriting)
    } catch { NSAlert(error: error).runModal() }
  }
}

struct PianoRoll: View {
  nonisolated static let gutter: CGFloat = 46
  let s: Session

  var body: some View {
    RollGrid(s: s).onChange(of: s.rollLayers) { s.rollKeys = nil }
  }
}

/// The piano roll's controls, on the right of the view bar.
struct RollOptions: View {
  let s: Session

  var body: some View {
    HStack(spacing: 10) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 4) {
          ForEach(s.rollSources, id: \.self) { input in
            PartChip(s: s, kind: input.kind, compact: s.rollSources.count > 5)
          }
        }.fixedSize()
        Menu {
          ForEach(s.rollSources, id: \.self) { input in
            Toggle(input.kind?.rawValue.capitalized ?? "Original", isOn: Binding(
              get: { s.rollShown.contains(input.kind) },
              set: { _ in s.toggleRollPart(input.kind) }))
          }
        } label: {
          let name = s.rollLayers.first?.kind?.rawValue.capitalized ?? "Original"
          Text(s.rollShown.count == 1 ? name : "\(s.rollShown.count) parts")
        }
        .fixedSize().accessibilityLabel("Visible parts")
      }
      if s.importProgress == nil { detection }
      if s.notationVisible {
        NotationPicker(s: s)
      } else {
        Button("Fit keys") { s.rollKeys = nil }
          .tip(
            "Fit keys",
            "Fit visible notes. Scroll on the piano keys to move, pinch or ⌘/⌥-scroll to zoom.")
      }
      Menu("Export") {
        ForEach(NoteFormat.allCases, id: \.self) { format in
          Button(format.rawValue) { s.exportNotes(format) }
        }
      }.disabled(!s.canExportNotes).fixedSize()
        .tip(
          "Export notes",
          "Export the notes of the parts shown, at source pitch, in the active loop or the whole recording."
        )
    }
    .font(.callout)
  }

  @ViewBuilder private var detection: some View {
    let data = s.rollLayers.map { s.rollCache.entries[$0] }
    if let failure = data.lazy.compactMap({ $0?.noteError }).first {
      Button("Retry") { s.retranscribe(failedOnly: true) }
        .tip("Roll analysis failed", failure)
    } else if s.rollCache.missingModel && s.rollLayers.contains(where: { s.notes(for: $0) == nil })
    {
      Button("Download Basic Pitch…") { s.runModel(.pitch) }.disabled(s.job != nil)
        .tip("Detect notes", "Download once for local note detection.")
    } else if s.rollLayers.allSatisfy({ s.notes(for: $0) != nil }) {
      let count = s.rollLayers.reduce(0) { $0 + (s.notes(for: $1)?.count ?? 0) }
      Text(count == 0 ? "No notes detected" : "\(count) notes")
        .foregroundStyle(Color.ink).monospacedDigit()
    } else {
      Text("Detecting notes…").foregroundStyle(Color.ink)
      ProgressView().controlSize(.mini).accessibilityLabel("Preparing piano roll")
    }
  }
}

/// One part of the recording, shown on the roll or not. Its color is the color of its notes.
private struct PartChip: View {
  let s: Session
  let kind: StemKind?
  let compact: Bool

  var body: some View {
    let on = s.rollShown.contains(kind)
    let tint = kind?.color ?? Color.ink
    Button {
      s.toggleRollPart(kind)
    } label: {
      HStack(spacing: 4) {
        Circle().fill(tint.opacity(on ? 1 : 0.6)).frame(width: 7, height: 7)
        Text(kind?.rawValue.capitalized ?? "Original")
      }
      .font(compact ? .caption : .callout)
      .padding(.horizontal, compact ? 5 : 8).padding(.vertical, 3)
      .background(Capsule().fill(tint.opacity(on ? 0.22 : 0)))
      .overlay(Capsule().stroke(tint.opacity(on ? 0.6 : 0.25), lineWidth: 1))
      .foregroundStyle(on ? Color.primary : Color.ink)
    }
    .buttonStyle(.plain)
    .accessibilityValue(on ? "Shown" : "Hidden")
    .tip(
      kind?.rawValue.capitalized ?? "Original",
      on ? "Hide this part's notes." : "Show this part's notes.")
  }
}
