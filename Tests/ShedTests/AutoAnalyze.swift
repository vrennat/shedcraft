import AppKit
import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

/// Importing must never stop to download a model or ask about one.
@Test @MainActor func importAnalysisWithoutModelsAsksForNothing() async throws {
  let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "test.wav")
  try fixture(1).write(file)
  let track = try await Track.open(file)
  let session = Session(
    track, url: file, player: try Player(track),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  defer { session.close() }
  session.autoAnalyze(after: Task {})
  await session.job?.value
  #expect(session.job == nil)
  #expect(session.message.contains("beat and stem"))
  #expect(!session.dirty)
}
