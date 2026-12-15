import Foundation
import Observation
import ShedAudio
import Testing

@testable import ShedApp
@testable import ShedCore

private final class QuietPlayer: Transport {
  var renderFailed = false
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    true
  }
}

private final class Heard: @unchecked Sendable { var count = 0 }

/// A fader or EQ drag replaces the project at the display rate. Only views of `mix` should
/// rerun for it, or the whole window is laid out again for every step.
@Test @MainActor func mixDragsReachOnlyTheMixer() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appending(path: "test.wav")
  try fixture().write(url)
  let s = Session(
    try await Track.open(url), url: url, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  var song = Heard()
  var mix = Heard()
  func listen(_ change: (inout Project) -> Void) {
    // A registration that hasn't fired outlives its step, so each step counts afresh.
    let (p, m) = (Heard(), Heard())
    (song, mix) = (p, m)
    withObservationTracking { _ = s.p } onChange: { p.count += 1 }
    withObservationTracking { _ = s.mix } onChange: { m.count += 1 }
    s.edit(change)
  }
  let slot = s.p.bands[0].slot
  // The first change also makes the project dirty, which views of the project show.
  listen { $0.changeBand(slot) { $0.gain = 1 } }
  #expect(s.dirty && song.count == 1 && mix.count == 1)
  listen { $0.changeBand(slot) { $0.gain = 2 } }
  #expect(song.count == 0 && mix.count == 1)
  #expect(s.p.bands[0].gain == 2)
  listen { $0.markers.append(Marker(.beat, "Beat", 300)) }
  #expect(song.count == 1 && mix.count == 1)
}
