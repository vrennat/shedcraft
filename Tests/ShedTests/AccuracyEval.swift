import Foundation
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedAudio

/// Scores the automatic chart against annotated recordings. Opt in with
/// `SHED_EVAL=<folder> swift test --filter accuracy`. Each recording `name.wav`
/// (or m4a, mp3, flac) sits beside `name.lab` (chords as "start end label" in
/// seconds) and optionally `name.beats` (one beat time per line, in seconds).
/// Audio and annotations stay outside the repository.

private struct Span {
  let start, end: Double
  let root: Int?
  let minor: Bool
}

/// The root and major or minor third of a Harte label such as "Bb:min7/5".
/// Returns nil for chords that are neither, which are left out of the score.
private func reduce(_ label: String) -> (root: Int?, minor: Bool)? {
  if label == "N" { return (nil, false) }
  let chord = label.split(separator: "/")[0]
  let parts = chord.split(separator: ":", maxSplits: 1).map(String.init)
  var name = parts[0]
  guard let first = name.first, let natural = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][String(first)]
  else { return nil }
  name.removeFirst()
  var root = natural
  for mark in name {
    guard mark == "b" || mark == "#" else { return nil }
    root += mark == "#" ? 1 : -1
  }
  let quality = parts.count > 1 ? parts[1] : "maj"
  if quality.hasPrefix("min") { return ((root + 12) % 12, true) }
  if quality.hasPrefix("maj") || quality.first?.isNumber == true || quality.hasPrefix("(") {
    return ((root + 12) % 12, false)
  }
  return nil
}

private func annotations(_ url: URL) throws -> [Span] {
  try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).compactMap {
    let fields = $0.split(whereSeparator: \.isWhitespace)
    guard fields.count >= 3, let a = Double(fields[0]), let b = Double(fields[1]),
      let chord = reduce(String(fields[2]))
    else { return nil }
    return Span(start: a, end: b, root: chord.root, minor: chord.minor)
  }
}

/// Matches within 70 ms, the usual tolerance.
private func fMeasure(_ found: [Double], _ truth: [Double]) -> Double {
  var hits = 0
  var i = 0
  for time in truth {
    while i < found.count && found[i] < time - 0.07 { i += 1 }
    if i < found.count && found[i] <= time + 0.07 {
      hits += 1
      i += 1
    }
  }
  return found.isEmpty || truth.isEmpty ? 0 : 2 * Double(hits) / Double(found.count + truth.count)
}

private let evalFolder = ProcessInfo.processInfo.environment["SHED_EVAL"]

@Test(.enabled(if: evalFolder != nil))
func accuracy() async throws {
  let folder = URL(fileURLWithPath: try #require(evalFolder))
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../Models/registry.json").standardized
  // The beat model is used when the app has already downloaded it.
  let manager = try ModelDownloadManager(registry: registry, id: .beats)
  let archive = try? manager.installed()
  let tracker = try archive.map { try BeatThis(model: manager.model, archive: $0) }
  let songs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { ["wav", "m4a", "mp3", "flac", "aiff"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
  try #require(!songs.isEmpty, "No recordings in SHED_EVAL")

  var scores = [String: [Double]]()
  for song in songs {
    let base = song.deletingPathExtension()
    let track = try await Track.open(song)
    var project = track.project
    let rate = project.primarySource.sampleRate
    var line = [song.lastPathComponent]
    func record(_ metric: String, _ value: Double) {
      scores[metric, default: []].append(value)
      line.append("\(metric) \(String(format: "%.2f", value))")
    }
    if let tempo = TempoEstimate.find(track.pcm) {
      project.bpm = tempo.bpm
      project.grid = tempo.barOne
    }
    if let tracker {
      let beats = try await tracker.track(track.pcm) { _ in }
      try project.replaceGrid(
        BeatGrid.detected(
          beats.beats, downbeats: beats.downbeats, generator: "eval", source: project.primarySource))
      let times = base.appendingPathExtension("beats")
      if let text = try? String(contentsOf: times, encoding: .utf8) {
        let truth = text.split(whereSeparator: \.isNewline)
          .compactMap { Double($0.split(whereSeparator: \.isWhitespace)[0]) }
        record("beatF", fMeasure(beats.beats.map { Double($0) / rate }, truth))
      }
    }
    let truth = try annotations(base.appendingPathExtension("lab"))
    let chart = try await AnalysisActor().analyze(track.pcm, project: project) { _ in }
    var total = 0.0
    var rootRight = 0.0
    var majminRight = 0.0
    for span in truth {
      total += span.end - span.start
      for chord in chart.chords {
        let overlap =
          min(span.end, Double(chord.endFrame) / rate)
          - max(span.start, Double(chord.startFrame) / rate)
        guard overlap > 0, chord.rootPitchClass == span.root else { continue }
        rootRight += overlap
        // Suspended, diminished and augmented answers match neither third.
        let third: Bool? =
          ["maj", "7", "maj7"].contains(chord.quality)
          ? false : ["m", "m7"].contains(chord.quality) ? true : nil
        if span.root == nil || third == span.minor {
          majminRight += overlap
        }
      }
    }
    if total > 0 {
      record("root", rootRight / total)
      record("majmin", majminRight / total)
    }
    print("Eval", line.joined(separator: "  "))
  }
  for (metric, values) in scores.sorted(by: { $0.key < $1.key }) {
    let n = Double(values.count)
    let mean = values.reduce(0, +) / n
    let sd = n > 1 ? sqrt(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / (n - 1)) : 0
    print("Eval mean", metric, String(format: "%.3f SD %.3f n %d", mean, sd, values.count))
  }
}
