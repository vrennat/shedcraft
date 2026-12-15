import AppKit
import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

/// A stage that can't get its model is reported, and the rest still runs.
/// The test bundle has no model registry, so nothing is downloaded here.
@Test @MainActor func importAnalysisReportsEveryStageItCannotRun() async throws {
  let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "test.wav")
  try fixture(1).write(file)
  let track = try await Track.open(file)
  let session = Session(
    track, url: file, player: SilentTransport(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  defer { session.close() }
  session.autoAnalyze(after: Task {})
  #expect(session.importProgress?.active == .models)
  session.job?.cancel()
  await session.job?.value
  #expect(session.importProgress == nil)
  #expect(session.p.chartOrigin == nil)
  #expect(!session.dirty)

  session.autoAnalyze(after: Task {})
  // The chart holds its place before there is anything in it.
  #expect(session.chartVisible && session.p.chords.isEmpty)
  session.edit { project in
    project.loop = true
    project.semitones = 3
  }
  await session.job?.value
  #expect(session.job == nil)
  #expect(session.message.contains("Beats:") && session.message.contains("Stems:"))
  #expect(session.importProgress == nil)
  #expect(session.p.chartOrigin != nil)
  #expect(session.chartVisible)
  #expect(session.p.loop && session.p.semitones == 3)
}

/// Stems are the default, and using a stem control always returns to them.
@Test @MainActor func stemControlsSwitchAwayFromTheOriginalMix() async throws {
  let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "test.wav")
  try fixture(1).write(file)
  let track = try await Track.open(file)
  let session = Session(
    track, url: file, player: SilentTransport(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  defer { session.close() }
  let hash = session.p.primarySource.sha256
  let bass = StemTrack(kind: .bass, generator: "test", source: hash, hash: hash)
  var project = session.p
  project.stems = [bass]
  #expect(!session.p.originalMix)
  project.originalMix = true
  session.p = project
  session.change(.bass) { $0.alignmentOffsetFrames = 42 }
  #expect(session.p.originalMix)
  session.change(.bass) { $0.isMuted = true }
  #expect(!session.p.originalMix)
}

@Test func importProgressDoesNotRestartForDownloadsOrRefinement() {
  var progress = ImportProgress()
  for index in 0..<3 {
    progress.modelIndex = index
    #expect(progress.portion(1) == Double(index + 1) / 12)
  }
  progress.active = .beats
  #expect(progress.portion(0) == 0.25)
  progress.active = .stems
  #expect(progress.portion(0) == 0.5)
  #expect(progress.awaitingStems)
  progress.active = .chart
  #expect(progress.portion(0) == 0.75)
  #expect(progress.portion(1) == 1)
  #expect(!progress.awaitingStems)
}
