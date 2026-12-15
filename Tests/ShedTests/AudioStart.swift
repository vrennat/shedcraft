import Foundation
import Testing

@testable import ShedAudio

@Test(.timeLimit(.minutes(1))) @MainActor func slowAudioStartLeavesMainThreadFree() async throws {
  let release = DispatchSemaphore(value: 0)
  // Stands in for a stalled engine start: only the main actor can unblock it.
  async let started = offMain { release.wait(timeout: .now() + 10) == .success }
  Task { @MainActor in release.signal() }
  #expect(try await started)
}
