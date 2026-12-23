import Accelerate
import Foundation
import ShedAudio
import ShedCore

public actor AnalysisActor {
  public init() {}

  public func analyze(
    _ pcm: PCM, project: Project, stems: [StemAsset] = [], progress: ProgressHandler
  ) throws -> ChartAnalysis {
    try Task.checkCancellation()
    try project.validate()
    let source = project.primarySource
    guard pcm.rate == source.sampleRate, pcm.left.count == source.frameCount else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let grid = project.resolvedGrid
    let bass = Self.stem(.bass, in: stems, source: source)
    let instruments = Self.upperHarmony(stems, source: source)
    let beats = try BeatFeatures.extract(
      Self.harmony(bass: bass, instruments: instruments) ?? pcm, grid: grid,
      tuning: source.detectedTuningCents
    ) { progress(bass == nil ? $0 : $0 / 3) }
    var harmony = beats
    if let bass {
      // A pedal tone can turn C/D into D7sus4 if we fit the upper chord to the mix.
      let lows = try BeatFeatures.extract(bass, grid: grid, tuning: source.detectedTuningCents) {
        progress((0.8 + $0) / 3)
      }
      let upper = try instruments.map { part in
        try BeatFeatures.extract(part, grid: grid, tuning: source.detectedTuningCents) {
          progress((1.6 + $0) / 3)
        }
      }
      for i in beats.indices {
        let beat = beats[i]
        guard lows[i].bass.contains(where: { $0 > 0.85 }) else { continue }
        let notes = upper?[i].chroma
        harmony[i] = BeatFeatures(
          start: beat.start, end: beat.end,
          chroma: notes.flatMap { $0.filter { $0 > 0.25 }.count >= 3 ? $0 : nil } ?? beat.chroma,
          bass: lows[i].bass, downbeat: beat.downbeat, level: beat.level, isolatedBass: true)
      }
    }
    let chords = try ChordViterbiDSP().recognize(harmony)
    progress(0.9)
    try Task.checkCancellation()
    let keys = KeyEstimator.estimate(harmony, chords: chords)
    var sections = try SectionSegmenter.segment(beats, minimumFrames: project.minimumLoopFrames)
    let voice = Self.stem(.vocals, in: stems, source: source)
    if let voice, !sections.isEmpty {
      // Verses and choruses over one chord loop share a letter until their tunes part them.
      let sung = try BeatFeatures.extract(
        voice, grid: grid, tuning: source.detectedTuningCents, progress: { _ in })
      let forms = SectionVoice.split(
        sections.map(\.label), melodies: SectionVoice.melodies(sections, voice: sung))
      for (i, form) in forms.enumerated() { sections[i].label = form }
    }
    let names = SectionNames.name(
      sections.map(\.label), loudness: sections.map { Self.loudness(pcm, $0) },
      voice: voice.map { voice in sections.map { Self.loudness(voice, $0) } })
    for (i, name) in names.enumerated() { sections[i].label = name }
    try Task.checkCancellation()
    progress(1)
    return ChartAnalysis(
      chords: chords, keys: keys, sections: sections,
      projectID: project.id, source: source, grid: grid)
  }

  private static func stem(_ kind: StemKind, in stems: [StemAsset], source: AudioSourceRef) -> PCM?
  {
    stems.first {
      $0.track.kind == kind && $0.track.external == nil
        && $0.track.sourceSHA256 == source.sha256 && $0.pcm.left.count == source.frameCount
        && $0.pcm.rate == source.sampleRate
    }?.pcm
  }

  private static func loudness(_ pcm: PCM, _ section: SongSection) -> Double {
    let range = Int(section.startFrame)..<min(Int(section.endFrame), pcm.left.count)
    guard !range.isEmpty else { return 0 }
    return Double(vDSP.rootMeanSquare(pcm.left[range]) + vDSP.rootMeanSquare(pcm.right[range])) / 2
  }

  static func harmony(_ stems: [StemAsset], source: AudioSourceRef) -> PCM? {
    harmony(bass: stem(.bass, in: stems, source: source),
            instruments: upperHarmony(stems, source: source))
  }

  private static func harmony(bass: PCM?, instruments: PCM?) -> PCM? {
    guard let bass, let instruments else { return nil }
    return PCM(rate: bass.rate, left: vDSP.add(bass.left, instruments.left),
               right: vDSP.add(bass.right, instruments.right))
  }

  /// The instruments above a slash bass. Imported parts may be offset or incomplete.
  static func upperHarmony(_ stems: [StemAsset], source: AudioSourceRef) -> PCM? {
    let six = stems.contains {
      SeparationModel(rawValue: $0.track.generatorID)?.sources.contains(.piano) == true
    }
    // Fixed layouts always have Other. Auto drops it when nothing is left over.
    let adaptive = stems.contains { $0.track.generatorID == StemTrack.residualID }
      || !stems.contains { $0.track.kind == .other }
    let kinds: [StemKind] = adaptive
      ? stems.map(\.track.kind).filter { ![.drums, .bass, .vocals].contains($0) }
      : six ? [.other, .guitar, .piano] : [.other]
    let parts = kinds.compactMap { stem($0, in: stems, source: source) }
    guard !parts.isEmpty, parts.count == kinds.count else { return nil }
    return parts.dropFirst().reduce(parts[0]) { mix, part in
      PCM(rate: source.sampleRate, left: vDSP.add(mix.left, part.left),
          right: vDSP.add(mix.right, part.right))
    }
  }
}

public enum AnalysisError: LocalizedError {
  case gridChanged, conflictingEdits
  public var errorDescription: String? {
    switch self {
    case .gridChanged: "Timing changed during analysis. Run analysis again with the new grid."
    case .conflictingEdits: "The new grid cannot fit all your edits. Kept the previous chart."
    }
  }
}

public struct ChartAnalysis: Sendable {
  public let chords: [ChordEvent], keys: [KeySegment], sections: [SongSection]
  fileprivate let projectID: UUID, source: AudioSourceRef, grid: BeatGrid

  // Merge into the live project, never into the snapshot sent to the actor.
  public func applying(to live: Project) throws -> Project {
    try live.validate()
    guard projectID == live.id, source.sha256 == live.primarySource.sha256,
      source.frameCount == live.primarySource.frameCount,
      source.sampleRate == live.primarySource.sampleRate,
      source.detectedTuningCents == live.primarySource.detectedTuningCents,
      grid == live.resolvedGrid
    else { throw AnalysisError.gridChanged }
    var next = live
    next.chartOrigin = ChartOrigin(
      generatorID: "chord_viterbi_foote_v1", sourceSHA256: source.sha256)
    next.chords = try merge(chords, live.chords)
    next.keys = try merge(keys, live.keys)
    // A structural edit makes the live section map authoritative, including
    // off-grid pickups and any cuts removed by a merge. Renames still align.
    if live.manualSectionLayout != true {
      let cuts = grid.beats.filter {
        $0.isDownbeat && live.validLoop(0, $0.sourceFrame)
          && live.validLoop($0.sourceFrame, source.frameCount)
      }
      next.sections = try merge(sections, live.sections, boundaries: cuts.map(\.sourceFrame))
      next.followSectionLoops(from: live)
    }
    guard
      next.sections.count <= 1
        || next.sections.allSatisfy({ live.validLoop($0.startFrame, $0.endFrame) })
    else { throw AnalysisError.conflictingEdits }
    try next.validate()
    return next
  }

  // Preserve exact chord/key edits and IDs. A renamed section follows the
  // nearest usable downbeats if its original boundaries moved.
  private func merge<T: ChartSpan>(_ generated: [T], _ current: [T], boundaries: [Int64]? = nil)
    throws -> [T]
  {
    let edits = current.filter(\.isUserEdited)
    guard !edits.isEmpty else { return generated }
    var positions = boundaries ?? []
    if positions.first != 0 { positions.insert(0, at: 0) }
    positions.append(source.frameCount)
    var cursor = 0
    func snap(_ frame: Int64) -> Int64 {
      guard boundaries != nil else { return frame }
      while cursor + 1 < positions.count
        && abs(positions[cursor + 1] - frame) < abs(positions[cursor] - frame)
      {
        cursor += 1
      }
      return positions[cursor]
    }

    var result = [T]()
    var index = 0
    var start: Int64 = 0
    func fill(to end: Int64) {
      guard start < end else { return }
      while index < generated.count && generated[index].startFrame < end {
        var span = generated[index]
        if span.endFrame > start {
          span.startFrame = max(start, span.startFrame)
          if span.endFrame > end {
            span.id = UUID()
            span.endFrame = end
            result.append(span)
            break
          }
          result.append(span)
        }
        index += 1
      }
    }
    for var edit in edits {
      edit.startFrame = snap(edit.startFrame)
      edit.endFrame = snap(edit.endFrame)
      guard edit.startFrame >= start, edit.endFrame > edit.startFrame else {
        throw AnalysisError.conflictingEdits
      }
      fill(to: edit.startFrame)
      result.append(edit)
      start = edit.endFrame
    }
    fill(to: source.frameCount)
    return result
  }
}

private protocol ChartSpan {
  var id: UUID { get set }
  var startFrame: SourceFrame { get set }
  var endFrame: SourceFrame { get set }
  var isUserEdited: Bool { get }
}
extension ChordEvent: ChartSpan {}
extension KeySegment: ChartSpan {}
extension SongSection: ChartSpan {}
