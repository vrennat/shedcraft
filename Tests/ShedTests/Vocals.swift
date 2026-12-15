import Foundation
import Testing

@testable import ShedAnalysis
@testable import ShedAudio
@testable import ShedCore

/// Separates the voice of each recording in `SHED_AUDIO` once and keeps it next
/// to the cached harmony as `name.voc.f32` (left, then right), for the section
/// naming experiments. Audio stays outside the repository.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_VOCALS"] != nil))
func cacheVocals() async throws {
  let environment = ProcessInfo.processInfo.environment
  let audio = URL(fileURLWithPath: try #require(environment["SHED_AUDIO"]))
  let cache = URL(fileURLWithPath: try #require(environment["SHED_VOCALS"]))
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let files = try FileManager.default.contentsOfDirectory(
    at: audio, includingPropertiesForKeys: nil
  )
  .filter { ["wav", "m4a", "mp3", "flac", "aif"].contains($0.pathExtension.lowercased()) }
  .sorted { $0.lastPathComponent < $1.lastPathComponent }
  let splitModel = try ModelDownloadManager(registry: registry, id: .demucs)
  let demucs = try Demucs(
    model: splitModel.model, archive: try #require(try splitModel.installed()))
  for file in files {
    let name = file.deletingPathExtension().lastPathComponent
    let target = cache.appending(path: name + ".voc.f32")
    guard !FileManager.default.fileExists(atPath: target.path),
      FileManager.default.fileExists(atPath: cache.appending(path: name + ".json").path)
    else { continue }
    do {
      let track = try await Track.open(file)
      let stems = try await demucs.split(
        track.pcm, source: track.project.primarySource, progress: { _ in })
      let voice = try #require(stems.first { $0.track.kind == .vocals }?.pcm)
      let samples = voice.left + voice.right
      try samples.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: target)
      print("Vocals cached", name)
    } catch {
      print("Vocals skipped", name, error)
    }
  }
}
