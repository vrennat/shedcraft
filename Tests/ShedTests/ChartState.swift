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
