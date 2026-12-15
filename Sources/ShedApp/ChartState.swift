import Foundation
import Observation
import ShedCore

/// What the on-screen chart draws, separate from `Session` so turning a knob or
/// moving the playhead doesn't rebuild every bar.
@MainActor @Observable final class ChartState {
  /// The project with everything the chart doesn't show left as first opened.
  private(set) var project: Project
  private(set) var lines: [ChartLine]
  private(set) var progressions: [UUID: SectionProgression]
  /// The bar and line under the playhead.
  private(set) var bar: SourceFrame?
  private(set) var line: SourceFrame?
  /// The start of the chord span under the playhead.
  private(set) var span: SourceFrame?
  private(set) var loop: Range<SourceFrame>?

  init(_ project: Project, frame: SourceFrame) {
    self.project = project
    lines = Self.lines(project)
    progressions = project.sectionProgressions()
    loop = Self.loop(project)
    follow(frame)
  }

  func update(_ next: Project, frame: SourceFrame) {
    var shown = project
    shown.chords = next.chords
    shown.sections = next.sections
    shown.keys = next.keys
    shown.beatGrid = next.beatGrid
    shown.bpm = next.bpm
    shown.grid = next.grid
    shown.semitones = next.semitones
    shown.chordDisplayMode = next.chordDisplayMode
    if shown != project {
      project = shown
      lines = Self.lines(shown)
      progressions = shown.sectionProgressions()
      follow(frame)
    }
    let range = Self.loop(next)
    if range != loop { loop = range }
  }

  func follow(_ frame: SourceFrame) {
    let current = lines.first { $0.contains(frame) }
    let playing = current?.bars.first { $0.contains(frame) }
    let chord = playing?.spans.first { $0.start <= frame && frame < $0.end }?.start
    if line != current?.id { line = current?.id }
    if bar != playing?.id { bar = playing?.id }
    if span != chord { span = chord }
  }

  private static func lines(_ project: Project) -> [ChartLine] {
    project.chords.isEmpty ? [] : ChartLine.lines(ChartBar.bars(project), perLine: 4)
  }

  private static func loop(_ project: Project) -> Range<SourceFrame>? {
    project.loop && project.a < project.b ? project.a..<project.b : nil
  }
}
