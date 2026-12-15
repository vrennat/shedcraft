import Accelerate
import Foundation
import ShedAnalysis
import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

/// Opt in with a directory of local recordings. Never log filenames or modify their library.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_AUTO_SONGS"] != nil))
@MainActor func autoSongs() async throws {
  let env = ProcessInfo.processInfo.environment
  let folder = URL(fileURLWithPath: try #require(env["SHED_AUTO_SONGS"]))
  let package = URL(fileURLWithPath: try #require(env["SHED_MEGA_MODEL"]))
  let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { ["wav", "flac", "mp3", "m4a"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.path < $1.path }
  try #require(!files.isEmpty)
  for (index, file) in files.enumerated() {
    try await verifySong(file, index: index, package: package)
  }
}

@MainActor private func verifySong(_ url: URL, index: Int, package: URL) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let track = try await Track.open(url.resolvingSymlinksInPath())
  let session = Session(track, url: dir.appending(path: "input.wav"), player: SilentTransport(),
                        recovery: RecoverySnapshot(in: dir))
  defer { session.close() }
  let start = Date.now
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let choice = try await InstrumentModel.automatic(package: package) { @Sendable id in
    let manager = try ModelDownloadManager(registry: registry, id: id)
    return try manager.installed().map { (manager.model, $0) }
  }
  let model = try #require(choice)
  if case .hybrid(_, let archive, _) = model { print("AUTO-COMPANION", archive.id) }
  try await session.splitAutomatically(model, startedWith: session.p)
  let elapsed = Date.now.timeIntervalSince(start)
  let saved = session.p
  try saved.validate()
  try #require(session.hasStems && saved.automaticParts != nil && !saved.originalMix)
  var error: Float = 0
  var energy: Float = 0
  for channel in [\PCM.left, \PCM.right] {
    let samples = track.pcm[keyPath: channel]
    energy += vDSP.sumOfSquares(samples)
    var delta = samples
    for stem in saved.stems {
      let part = try #require(session.assets[stem.id]?.pcm)
      delta = vDSP.subtract(delta, part[keyPath: channel])
    }
    error += vDSP.sumOfSquares(delta)
  }
  let db = 10 * log10(max(1e-30, error) / energy)
  print("AUTO-SONG", index, Double(track.pcm.left.count) / track.pcm.rate, elapsed, db,
        saved.stems.map { $0.kind.rawValue }.joined(separator: ","))
  #expect(db < -85)
  let copy = dir.appending(path: "Practice.shed")
  try track.save(saved, to: copy, assets: session.assets)
  let reopened = try await Track.open(copy)
  #expect(saved == reopened.project && saved.stems.count == reopened.assets.count)
  for stem in saved.stems where stem.kind != .other {
    session.isolate(stem.kind)
    #expect(session.p.stems.filter(\.isSoloed).map(\.kind) == [stem.kind])
  }
}
