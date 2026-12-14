import Foundation
import ShedAnalysis
import ShedAudio
import ShedCore
import Testing

private let env = ProcessInfo.processInfo.environment

@Test(.enabled(if: env["SHED_BEAT_REF"] != nil && env["SHED_CHART_WAV"] != nil))
func fullTrackAnalysis() async throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let dir = URL(fileURLWithPath: try #require(env["SHED_BEAT_REF"]))
  let archive = try Data(contentsOf: dir.appendingPathComponent("model/BeatThis.mlmodelc.zip"))
  let model = try Model.read(root.appendingPathComponent("Models/registry.json"), id: .beats)
  let track = try await Track.open(URL(fileURLWithPath: try #require(env["SHED_CHART_WAV"])))
  print("Track", track.pcm.left.count, track.pcm.rate)
  var times = [Double]()
  for trial in 1...5 {
    var project = track.project
    let start = ContinuousClock.now
    let tracker = try BeatThis(model: model, archive: archive)
    let prediction = try await tracker.track(track.pcm) { _ in }
    try project.replaceGrid(
      BeatGrid.detected(
        prediction.beats, downbeats: prediction.downbeats, generator: ModelID.beats.rawValue,
        source: project.primarySource))
    let analysis = try await AnalysisActor().analyze(track.pcm, project: project) { _ in }
    let result = try analysis.applying(to: project)
    let delta = start.duration(to: .now).components
    let seconds = Double(delta.seconds) + Double(delta.attoseconds) / 1e18
    print(
      "Analysis seconds", seconds, "beats", prediction.beats.count, "chords",
      result.chords.count, "keys", result.keys.count, "sections", result.sections.count)
    try #require(result.chords.last?.endFrame == project.primarySource.frameCount)
    times.append(seconds)
    if trial == 5 {
      let output = try temporary()
      defer { try? FileManager.default.removeItem(at: output) }
      #expect(try validateXML(ChartScore(result).musicXML(), in: output) == 0)
    }
  }
  let mean = times.reduce(0, +) / Double(times.count)
  let sd = sqrt(times.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(times.count - 1))
  print("Full analysis n", times.count, "mean", mean, "SD", sd)
}
