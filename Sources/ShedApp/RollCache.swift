import CoreGraphics
import Foundation
import Observation
import ShedAnalysis
import ShedAudio
import ShedCore

struct RollInput: Hashable, Sendable {
  let id: UUID?
  let offset: Int64
  let kind: StemKind?

  init(_ stem: StemTrack? = nil) {
    id = stem?.id
    offset = stem?.alignmentOffsetFrames ?? 0
    kind = stem?.kind
  }
}

@MainActor @Observable final class RollData {
  var notes: [PitchNote]?
  var noteError: String?
}

/// One note worker per document, independent of foreground analysis. Only the parts on show are
/// detected. Keep only the current alignment of each asset. Results for a replaced slot die with it.
@MainActor @Observable final class RollCache {
  private(set) var entries = [RollInput: RollData]()
  private(set) var missingModel = false
  @ObservationIgnored private var sources = [(RollInput, PCM)]()
  @ObservationIgnored private var tuning = 0.0
  @ObservationIgnored private var detect: Detector?
  @ObservationIgnored private(set) var notesTask: Task<Void, Never>?
  @ObservationIgnored private var wanted = Set<RollInput>()
  @ObservationIgnored private var detecting: RollInput?

  @ObservationIgnored private var replacements = [RollInput: ([PitchNote]) -> Void]()
  var canDetect: Bool { !missingModel && detect != nil }

  func redetect(_ input: RollInput, apply: @escaping ([PitchNote]) -> Void) {
    guard canDetect, entries[input] != nil else { return }
    replacements[input] = apply
    retry(input)
  }

  typealias Detector = @Sendable (PCM, RollInput) async throws -> [PitchNote]

  func use(_ detector: Detector?) {
    detect = detector
    missingModel = detector == nil
    prepare()
  }

  func use(_ model: Model, _ archive: Data) {
    use { pcm, input in
      try await BasicPitch.notes(
        pcm, offset: input.offset, bass: input.kind == .bass,
        model: model, archive: archive
      ) { _ in }
    }
  }

  func update(_ inputs: [(RollInput, PCM)], tuning: Double) {
    self.tuning = tuning
    sources = inputs
    var next = [RollInput: RollData]()
    for (input, _) in inputs { next[input] = entries[input] ?? RollData() }
    replacements = replacements.filter { next[$0.key] != nil }
    entries = next
    if let detecting, next[detecting] == nil {
      notesTask?.cancel()
      clearNoteTask()
    }
    prepare()
  }

  /// Detect these parts, and only these, once the model is ready.
  func want(_ inputs: [RollInput]) {
    wanted = Set(inputs)
    prepare()
  }

  func retry(_ input: RollInput) {
    entries[input]?.noteError = nil
    prepare()
  }

  private func clearNoteTask() {
    detecting = nil
    notesTask = nil
  }

  private func prepare() {
    for (input, pcm) in sources {
      guard let data = entries[input],
        replacements[input] != nil || (wanted.contains(input) && data.notes == nil) else { continue }
      if let detect, notesTask == nil, data.noteError == nil {
        detecting = input
        notesTask = Task.detached(priority: .utility) { [weak self] in
          do {
            let notes = try await detect(pcm, input)
            await self?.finishNotes(input, notes, nil)
          } catch { await self?.finishNotes(input, nil, error.localizedDescription) }
        }
      }
    }
  }

  private func finishNotes(_ input: RollInput, _ notes: [PitchNote]?, _ error: String?) {
    guard !Task.isCancelled, detecting == input else { return }
    let apply = replacements.removeValue(forKey: input)
    if let notes {
      // Undoing the first explicit transcription falls back to this cache.
      // Preserve the original pass even if the new one finishes after an edit.
      if let apply { apply(notes) } else { entries[input]?.notes = notes }
    }
    entries[input]?.noteError = error
    clearNoteTask()
    prepare()
  }

  func close() {
    update([], tuning: 0)
    detect = nil
  }
}

extension Session {
  /// The parts drawn on the roll, original first. Never empty.
  var rollLayers: [RollInput] {
    let shown = rollSources.filter { rollShown.contains($0.kind) }
    return shown.isEmpty ? [RollInput()] : shown
  }

  func toggleRollPart(_ kind: StemKind?) {
    if rollShown.contains(kind) {
      if rollShown.count > 1 { rollShown.remove(kind) }
    } else {
      rollShown.insert(kind)
    }
  }

  func refreshRollSources() {
    // A saved score stays usable even after macOS purges stem audio.
    let next = [RollInput()] + p.stems.filter {
      assets[$0.id] != nil || p.noteParts[$0.kind] != nil
    }.map { RollInput($0) }
    guard next != rollSources else { return }
    noteSelection = nil
    rollSources = next
    rollShown = rollShown.filter { kind in next.contains { $0.kind == kind } }
    if rollShown.isEmpty { rollShown = [nil] }
    let inputs = next.compactMap { input -> (RollInput, PCM)? in
      guard let id = input.id else { return (input, track.pcm) }
      return assets[id].map { (input, $0.pcm) }
    }
    rollCache.update(inputs, tuning: p.primarySource.detectedTuningCents)
    requestNotes()
  }

  func prepareRoll() {
    refreshRollSources()
    pitchCheck = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      let pitch = try? await downloaded(.pitch)
      guard !Task.isCancelled else { return }
      if let pitch { rollCache.use(pitch.model, pitch.archive) } else { rollCache.use(nil) }
    }
  }
}
