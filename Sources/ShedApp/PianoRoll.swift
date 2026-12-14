import ShedAnalysis
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

struct RollInput: Equatable {
  let id: UUID?
  let offset: Int64
}

extension Session {
  var rollInput: RollInput {
    let stem = p.stems.first { $0.kind == rollStem && assets[$0.id] != nil }
    return RollInput(id: stem?.id, offset: stem?.alignmentOffsetFrames ?? 0)
  }
  var rollPCM: PCM { rollInput.id.flatMap { assets[$0]?.pcm } ?? track.pcm }
  var rollRange: Range<Int64> { p.loop ? p.a..<p.b : 0..<length }
  var currentNotes: [PitchNote] {
    guard noteInput == rollInput, noteRange == rollRange else { return [] }
    return pitchNotes
  }
  func exportNotes(snapped: Bool) {
    guard !suspended, !currentNotes.isEmpty else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "mid") ?? .data]
    panel.nameFieldStringValue = snapped ? "Beats.mid" : "Notes.mid"
    panel.message = "Choose a new file for the detected notes at source pitch."
    guard panel.runModal() == .OK, let url = panel.url, !suspended else { return }
    do {
      let data = try NoteMIDI.encode(
        currentNotes, range: rollRange, rate: rate, grid: snapped ? timing : nil)
      try data.write(to: url, options: .withoutOverwriting)
    } catch { NSAlert(error: error).runModal() }
  }
}

struct PianoRoll: View {
  @Bindable var s: Session
  @State private var spectrum: Spectrum?
  var body: some View {
    VStack(spacing: 4) {
      HStack {
        Picker("Source", selection: $s.rollStem) {
          Text("Original").tag(Optional<StemKind>.none)
          ForEach(s.p.stems.filter { s.assets[$0.id] != nil }) { stem in
            Text(stem.kind.rawValue.capitalized).tag(Optional(stem.kind))
          }
        }.frame(width: 170)
        Button(s.p.loop ? "Detect loop notes…" : "Detect notes…") { s.runModel(.pitch) }
          .disabled(s.job != nil)
        Text(spectrum == nil ? "Computing CQT…" : "\(s.currentNotes.count) notes")
        Spacer()
        Menu("Export MIDI") {
          Button("Raw") { s.exportNotes(snapped: false) }
          Button("Beat-quantized") { s.exportNotes(snapped: true) }
        }.disabled(s.currentNotes.isEmpty).fixedSize()
      }
      Wave(s: s, overview: false, roll: true, spectrum: spectrum, notes: s.currentNotes)
        .overlay(alignment: .leading) {
          GeometryReader { geo in
            ForEach(1..<8) { octave in
              Text("C\(octave)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                .background(.black.opacity(0.65))
                .position(x: 10, y: geo.size.height * CGFloat(96.5 - Double(octave * 12)) / 88)
            }
          }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }.task(id: s.rollInput) {
      spectrum = nil
      let source = s.rollInput
      if source.id == nil { s.rollStem = nil }
      do {
        let audio = s.rollPCM
        let value = try await Spectrum.compute(
          audio.delayed(by: source.offset), tuning: s.p.primarySource.detectedTuningCents)
        try Task.checkCancellation()
        spectrum = value
      } catch { if !Task.isCancelled { s.message = error.localizedDescription } }
    }
  }
}
