import Foundation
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
