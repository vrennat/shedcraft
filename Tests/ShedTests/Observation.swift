import Foundation
import Observation
import ShedAudio
import Testing

@testable import ShedApp
@testable import ShedCore

private final class QuietPlayer: Transport {
  var renderFailed = false
  var outputStalled = false
  var stops = 0
  var starts = 0
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    if playing == 0 { stops += 1 }
    if playing == 1 { starts += 1 }
    return true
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

@Test @MainActor func lostOutputPausesOnceAndKeepsTheEditorAvailable() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "session.wav")
  try fixture().write(file)
  let player = QuietPlayer()
  let session = Session(try await Track.open(file), url: file, player: player,
    recovery: RecoverySnapshot(in: dir))
  defer { session.close() }
  session.perform(.play)
  #expect(session.playing)
  session.perform(.pause)
  session.tone = true
  session.perform(.restart)
  let before = player.stops
  let starts = player.starts
  player.outputStalled = true
  session.display(at: 5)
  session.display(at: 6)
  #expect(!session.playing && player.stops == before + 1)
  #expect(!session.tone && session.playbackFailure.contains("Audio stopped"))
  session.perform(.restart)
  session.perform(.play)
  #expect(player.starts == starts && !session.playing)
  player.outputStalled = false
  session.display(at: 7)
  #expect(!session.playing && session.playbackFailure.isEmpty)
  session.perform(.play)
  #expect(session.playing)
}
