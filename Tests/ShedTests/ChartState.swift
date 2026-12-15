import Foundation
import Observation
import ShedCore
import Testing

@testable import ShedApp

/// Turning a knob must not rebuild the chart: that made dragging an EQ band stutter.
@Test @MainActor func chartIgnoresEditsItDoesNotShow() throws {
  let source = try AudioSourceRef(
    url: URL(fileURLWithPath: #filePath), hash: String(repeating: "a", count: 64),
    rate: 48000, frames: 480_000, tuning: 0)
  var p = Project(source)
  p.chords = [
    ChordEvent(startFrame: 0, endFrame: 96000, rootPitchClass: 8, quality: ""),
    ChordEvent(startFrame: 96000, endFrame: 480_000, rootPitchClass: 10, quality: "m7"),
  ]
  let chart = ChartState(p, frame: 0)
  func changes(_ edit: (inout Project) -> Void) -> Bool {
    final class Flag: @unchecked Sendable { var set = false }
    let flag = Flag()
    withObservationTracking {
      _ = chart.lines
      _ = chart.project
    } onChange: {
      flag.set = true
    }
    edit(&p)
    chart.update(p, frame: 0)
    return flag.set
  }
  #expect(!changes { $0.changeBand(2) { $0.gain = 6 } })
  #expect(!changes { $0.speedRatio = 0.5 })
  #expect(!changes { $0.anchor = 1000 })
  #expect(changes { $0.semitones = 2 })
  #expect(changes { $0.chords.removeLast() })
}

@Test @MainActor func chartProgressionsFollowModeAndSectionEdits() throws {
  let source = try AudioSourceRef(
    url: URL(fileURLWithPath: #filePath), hash: String(repeating: "a", count: 64),
    rate: 48000, frames: 384000, tuning: 0)
  var p = Project(source)
  let intro = SongSection(startFrame: 0, endFrame: 192000, label: "Intro")
  let verse = SongSection(startFrame: 192000, endFrame: 288000, label: "Verse")
  let bridge = SongSection(startFrame: 288000, endFrame: 384000, label: "Bridge")
  p.sections = [intro, verse, bridge]
  p.setKey(tonic: 0, minor: false)
  p.setKey(tonic: 2, minor: false, in: bridge.startFrame..<bridge.endFrame)
  let loop = ["C", "Am", "F", "G"]
  let notes = loop + loop + loop + ["D", "Bm", "G", "A"]
  // Two analysis beats per chord should count as one change.
  for (i, name) in notes.flatMap({ [$0, $0] }).enumerated() {
    var chord = ChordEvent(
      startFrame: Int64(i * 12000), endFrame: Int64((i + 1) * 12000), rootPitchClass: nil,
      quality: "")
    chord.edit(try #require(ChordSymbol(name)))
    p.chords.append(chord)
  }
  try p.validate()
  let chart = ChartState(p, frame: 0)
  #expect(chart.progressions[intro.id]?.labels == loop)
  #expect(chart.progressions[intro.id]?.repeats == 2)
  #expect(chart.progressions[verse.id]?.repeats == 1)
  #expect(chart.progressions[verse.id]?.firstSection == "Intro")
  #expect(chart.progressions[bridge.id]?.firstSection == nil)
  p.semitones = -2
  chart.update(p, frame: 0)
  #expect(chart.progressions[intro.id]?.labels == ["Bb", "Gm", "Eb", "F"])
  p.chordDisplayMode = .roman
  chart.update(p, frame: 0)
  #expect(chart.progressions[intro.id]?.labels == ["I", "vi", "IV", "V"])
  #expect(chart.progressions[bridge.id]?.firstSection == "Intro")
  p.chordDisplayMode = .nashville
  p.renameSection(id: intro.id, to: "Opening")
  chart.update(p, frame: 0)
  #expect(chart.progressions[bridge.id]?.labels == ["1", "6m", "4", "5"])
  #expect(chart.progressions[bridge.id]?.firstSection == "Opening")
  p.chords[15].edit(try #require(ChordSymbol("G7sus4/B")))
  chart.update(p, frame: 0)
  #expect(chart.progressions[intro.id]?.repeats == 1)
  #expect(chart.progressions[intro.id]?.labels.last == "57sus4/7")
  #expect(chart.progressions[bridge.id]?.firstSection == "Verse")
  p.keys = []
  chart.update(p, frame: 0)
  #expect(chart.progressions.isEmpty)
}
