import Foundation
import QuartzCore
import Testing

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
