import Foundation
import QuartzCore
import ShedCore
import ShedDSP
import Testing

@testable import ShedApp
@testable import ShedAudio

@Test(.timeLimit(.minutes(1))) @MainActor func slowAudioStartLeavesMainThreadFree() async throws {
  let release = DispatchSemaphore(value: 0)
  // Stands in for a stalled engine start: only the main actor can unblock it.
  async let started = offMain(timeout: 30) { release.wait(timeout: .now() + 10) == .success }
  Task { @MainActor in release.signal() }
  #expect(try await started)
}

@Test func stalledAudioStartThrowsInsteadOfWaitingForever() async {
  let started = Date()
  await #expect(throws: AudioStartTimeout.self) {
    try await offMain(timeout: 0.2) { () -> Int in
      Thread.sleep(forTimeInterval: 4)
      return 1
    }
  }
  // Well before the stalled work ends, even with the other tests loading the pool.
  #expect(Date().timeIntervalSince(started) < 3)
}

@Test func outputHealthUsesCallbacksEvenDuringSilence() {
  var health = OutputHealth()
  health.update(at: 500, received: false)
  #expect(!health.stalled)
  health.update(at: 501.5, received: true)
  health.update(at: 503, received: false)
  #expect(!health.stalled)
  health.update(at: 504, received: false)
  #expect(health.stalled)
  health.update(at: 505, received: true)
  #expect(!health.stalled)
}

/// Exercise real output separately, through the same bounded startup as the app.
/// An unavailable audio device must not hang unrelated import or mixer tests.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_TEST_OUTPUT"] == "1"))
@MainActor func deviceOutputStarts() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "test.wav")
  // Exercise the actual render callback without making sound on the selected device.
  let silence = [Float](repeating: 0, count: 48000 * 5)
  try PCM(rate: 48000, left: silence, right: silence).write(file)
  let track = try await Track.open(file)
  let player = try await Player.open(track)
  try #require(player.send(track.project, tone: false, frame: 0, playing: 1))
  let deadline = ContinuousClock.now + .seconds(3)
  var advanced = false
  while ContinuousClock.now < deadline {
    if let position = player.poll(at: CACurrentMediaTime()), position.playing, position.frame >= 4800 {
      advanced = true
      break
    }
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(advanced, "Output opened but playback did not advance by 100 ms.")
  #expect(player.send(track.project, tone: false, frame: 0, playing: 0))
  #expect(!player.renderFailed)
}

/// Check both directions of the real Session → Player → output → display path in silence.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_TEST_OUTPUT"] == "1"))
@MainActor func deviceAlternatingPasses() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "silent.wav")
  let zero = [Float](repeating: 0, count: 44100)
  try PCM(rate: 44100, left: zero, right: zero).write(file)
  let track = try await Track.open(file)
  let player = try await Player.open(track)
  let s = Session(track, url: file, player: player, recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  let stems = try SeparationModel.six.sources.map {
    try StemAsset(track.pcm, kind: $0, generator: SeparationModel.six.rawValue,
                  source: track.project.primarySource)
  }
  try s.install(stems, replacingWith: .six)
  s.select(4410, 15435)
  s.alternate(.piano)
  s.perform(.play)
  let deadline = ContinuousClock.now + .seconds(4)
  var observed = [Bool]()
  while ContinuousClock.now < deadline && observed.count < 3 {
    s.display(at: CACurrentMediaTime())
    if s.playing && s.frame > s.p.a && observed.last != s.backingPass {
      observed.append(s.backingPass)
    }
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(observed == [false, true, false])
  #expect(s.playbackFailure.isEmpty && !player.renderFailed)
}

@Test func stopStillFitsWhenRenderingIsInterrupted() throws {
  let pcm = fixture()
  let graph = try #require(shedCreate(pcm.rate, pcm.left, pcm.right, Int64(pcm.left.count)))
  defer { shedDestroy(graph) }
  var settings = ShedSettings()
  settings.speed = 1
  settings.bpm = 120
  settings.tone = true
  try #require(shedSend(graph, settings, 0, 1))
  // A drag can saturate the command queue while no audio callback drains it.
  var updates = 0
  while updates < 1024 && shedSend(graph, settings, -1, -1) { updates += 1 }
  #expect(updates > 0 && updates < 1024)
  settings.tone = false
  try #require(shedSend(graph, settings, -1, 0))
  var left = [Float](repeating: 0, count: 512)
  var right = left
  shedRender(graph, &left, &right, 512)
  var status = ShedStatus()
  #expect(shedPoll(graph, &status) && !status.playing)
  #expect(left.allSatisfy { $0 == 0 } && right.allSatisfy { $0 == 0 })
}
