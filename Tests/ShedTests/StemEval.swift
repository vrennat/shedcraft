import Foundation
@testable import ShedAnalysis
import ShedAudio
import ShedCore
import Testing

/// How far stem playback at default settings is from the recording.
/// SHED_STEM_EVAL=<folder of recordings> swift test --filter stemReconstruction
/// SHED_STEMS=4, 6 (default), or detailed. Needs the separation model installed.
/// Isolation quality needs true multitracks and is not scored.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_STEM_EVAL"] != nil))
func stemReconstruction() async throws {
  let folder = URL(
    fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SHED_STEM_EVAL"]))
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let variant: SeparationModel
  switch ProcessInfo.processInfo.environment["SHED_STEMS"] ?? "6" {
  case "4": variant = .four
  case "6": variant = .six
  case "detailed": variant = .detailed
  default: throw CocoaError(.featureUnsupported)
  }
  let manager = try ModelDownloadManager(registry: registry, id: variant.modelID)
  let model = try manager.model.separator(archive: #require(try manager.installed()))
  let files = try FileManager.default.contentsOfDirectory(
    at: folder, includingPropertiesForKeys: nil
  ).filter { ["wav", "m4a", "mp3", "flac", "aif"].contains($0.pathExtension.lowercased()) }
  try #require(!files.isEmpty)

  // Error energy relative to the recording, in dB. -inf means identical.
  func error(_ result: PCM, against mix: PCM) -> Double {
    var residual = 0.0
    var total = 0.0
    for key in [\PCM.left, \PCM.right] {
      for (a, b) in zip(result[keyPath: key], mix[keyPath: key]) {
        residual += Double((a - b) * (a - b))
        total += Double(b * b)
      }
    }
    return 10 * log10(residual / total)
  }

  for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
    let track = try await Track.open(file)
    var project = track.project
    project.separationModel = variant
    let assets = try await model.split(
      track.pcm, source: project.primarySource, progress: { _ in })
    var audio = StemAudio()
    var left = [Float](repeating: 0, count: track.pcm.left.count)
    var right = left
    for asset in assets {
      project.stems.append(asset.track)
      audio[asset.track.id] = asset.pcm
      for i in left.indices {
        left[i] += asset.pcm.left[i]
        right[i] += asset.pcm.right[i]
      }
    }
    project.originalMix = false
    let original = try Bounce.render(track.pcm, track.project, loop: false)
    let played = try Bounce.render(track.pcm, project, loop: false, audio: audio)
    let sum = PCM(rate: track.pcm.rate, left: left, right: right)
    print(
      String(
        format: "STEMS %@: stem sum %.1f dB, default playback %.1f dB",
        file.lastPathComponent, error(sum, against: track.pcm), error(played, against: original)))
  }
}
