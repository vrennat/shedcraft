import Foundation
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedApp
@testable import ShedAudio

/// Prints what the automatic pipeline makes of each recording, for reading by
/// ear or against a chart. SHED_SURVEY=<folder> swift test --filter survey
/// Needs the beat and separation models installed. Audio stays outside the repository.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_SURVEY"] != nil))
func survey() async throws {
  let folder = URL(
    fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SHED_SURVEY"]))
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let beatModel = try ModelDownloadManager(registry: registry, id: .beats)
  let tracker = try BeatThis(
    model: beatModel.model, archive: try #require(try beatModel.installed()))
  let splitModel = try ModelDownloadManager(registry: registry, id: .demucs)
  let demucs = try Demucs(
    model: splitModel.model, archive: try #require(try splitModel.installed()))
  let files = try FileManager.default.contentsOfDirectory(
    at: folder, includingPropertiesForKeys: nil
  ).filter { ["wav", "m4a", "mp3", "flac", "aif"].contains($0.pathExtension.lowercased()) }
  try #require(!files.isEmpty)

  for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
    let clock = ContinuousClock()
    var mark = clock.now
    func lap() -> Int {
      defer { mark = clock.now }
      return Int((clock.now - mark).components.seconds)
    }
    let track = try await Track.open(file)
    var project = track.project
    let rate = project.primarySource.sampleRate
    let opened = lap()
    let beats = try await tracker.track(track.pcm) { _ in }
    try project.replaceGrid(
      BeatGrid.detected(
        beats.beats, downbeats: beats.downbeats, generator: "survey",
        source: project.primarySource))
    let tracked = lap()
    let assets = try await demucs.split(
      track.pcm, source: project.primarySource, progress: { _ in })
    project.stems = assets.map(\.track)
    let split = lap()
    let chart = try await AnalysisActor().analyze(
      track.pcm, project: project, stems: assets) { _ in }
    project = try chart.applying(to: project)
    let analyzed = lap()

    print("SURVEY ==", file.lastPathComponent)
    print(
      String(
        format: "SURVEY length %.0f s, %.1f BPM, %d/%d, tuning %+.0f cents",
        Double(project.primarySource.frameCount) / rate,
        project.resolvedGrid.typicalBPM(rate: rate) ?? 0, project.resolvedGrid.meter.numerator,
        project.resolvedGrid.meter.denominator, project.primarySource.detectedTuningCents))
    print("SURVEY seconds: open \(opened), beats \(tracked), stems \(split), chords \(analyzed)")
    print(
      "SURVEY key:",
      project.keys.map { ChordSymbol.name($0.tonicPitchClass) + ($0.isMinor ? "m" : "") }
        .joined(separator: " "))
    var time = [String: Int64]()
    for chord in project.chords {
      time[project.chordLabel(chord), default: 0] += chord.endFrame - chord.startFrame
    }
    let total = Double(max(1, time.values.reduce(0, +)))
    print(
      "SURVEY chords:", time.count, "kinds;",
      time.sorted { $0.value > $1.value }.prefix(8).map {
        "\($0.key) \(Int((Double($0.value) / total * 100).rounded()))%"
      }.joined(separator: ", "))
    for line in [ChartBar.bars(project)] {
      var row = ""
      var rows = 0
      for bar in line {
        if let section = bar.section {
          if !row.isEmpty { print("SURVEY  ", row) }
          print("SURVEY [\(section.label)] bar \(bar.number)")
          row = ""
          rows = 0
        }
        row += "| " + bar.spans.map { $0.label ?? "-" }.joined(separator: " ") + " "
        rows += 1
        if rows % 8 == 0 {
          print("SURVEY  ", row)
          row = ""
        }
      }
      if !row.isEmpty { print("SURVEY  ", row) }
    }
  }
}
