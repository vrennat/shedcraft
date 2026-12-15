import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

/// What one step of a drag and one screen refresh cost on the main thread.
/// SHED_PROFILE=1 swift test -c release -Xswiftc -enable-testing --filter mainThreadCosts
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_PROFILE"] != nil)) @MainActor
func mainThreadCosts() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "long.wav")
  try fixture(184).write(file)
  let track = try await Track.open(file)
  let player = try Player(track)
  let session = Session(
    track, url: file, player: player, recovery: RecoverySnapshot(in: dir.appending(path: "R")))
  defer { session.close() }

  // 125 BPM, two chords a bar, as in a charted pop song.
  var project = session.p
  let beats = (0..<380).map { Int64($0) * 23040 + 1000 }
  project.beatGrid = try BeatGrid.detected(
    beats, downbeats: stride(from: 0, to: 380, by: 4).map { beats[$0] },
    generator: "profile", source: project.primarySource)
  project.chords = stride(from: 0, to: 376, by: 2).map {
    ChordEvent(
      startFrame: beats[$0], endFrame: beats[$0 + 2], rootPitchClass: $0 % 12, quality: "m7")
  }
  project.sections = [SongSection(startFrame: 0, endFrame: project.primarySource.frameCount, label: "A")]
  project.setKey(tonic: 7, minor: true)
  try project.validate()
  session.p = project

  func time(_ name: String, _ count: Int = 200, _ body: (Int) throws -> Void) rethrows {
    let clock = ContinuousClock()
    let start = clock.now
    for i in 0..<count { try body(i) }
    let each = (clock.now - start) / count
    let ms = Double(each.components.attoseconds) / 1e15 + Double(each.components.seconds) * 1000
    print(String(format: "COST %@: %.3f ms", name, ms))
  }

  session.holding = { true }
  time("edit: speed step while dragging") { i in session.edit { $0.speedRatio = 0.5 + Double(i) / 500 } }
  time("edit: EQ band step while dragging") { i in
    session.edit {
      $0.bands[2].gain = Float(i % 24) / 2
    }
  }
  time("edit: pitch step (rebuilds chart)", 50) { i in session.edit { $0.semitones = i % 2 } }
  try time("validate") { _ in try session.p.validate() }
  time("engine send") { _ in session.send() }
  time("resolved grid") { _ in _ = session.p.resolvedGrid }
  time("monitor") { _ in _ = session.monitor }
  var copy = session.p
  copy.markers = []
  time("project compare") { _ in _ = copy == session.p }
  time("meters read and spectrum") { _ in
    if let levels = player.meterLevels() as Levels? {
      session.meters.update(levels, rate: session.rate, elapsed: 1 / 30)
    }
  }
  time("chart follow") { i in session.chart.follow(Int64(i) * 40000) }
  try time("recovery write (now once per drag)", 20) { i in
    var snapshot = RecoverySnapshot(in: dir.appending(path: "W\(i)"))
    try snapshot.update(session.p, assets: [:])
  }
}
