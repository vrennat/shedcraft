import Foundation
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedAudio

/// Scores the automatic analysis against annotated recordings. Opt in with
/// `SHED_EVAL=<folder> swift test --filter accuracy`. Each recording `name.wav`
/// (or m4a, mp3, flac, aiff), in the folder or any folder below it, sits beside
/// `name.json`. Every annotation field is optional and only those present are
/// scored. Times are in seconds. `scripts/eval-data.py` writes this layout.
/// Audio and annotations stay outside the repository.
private struct Annotated: Decodable {
  struct Span: Decodable {
    let start, end: Double
    let label: String
  }
  let tempo: Double?
  let beats, downbeats: [Double]?
  /// Harte labels for chords, "Bb:min" or "F#:maj" for keys.
  let chords, keys, sections: [Span]?
}

private let pitches = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]

private func pitchClass(_ name: some StringProtocol) -> Int? {
  guard let first = name.first, var pitch = pitches[String(first)] else { return nil }
  for mark in name.dropFirst() {
    guard mark == "b" || mark == "#" else { return nil }
    pitch += mark == "#" ? 1 : -1
  }
  return (pitch + 12) % 12
}

/// The root and major or minor third of a Harte label such as "Bb:min7/5".
/// Returns nil for chords that are neither, which are left out of the score.
private func reduce(_ label: String) -> (root: Int?, minor: Bool)? {
  if label == "N" { return (nil, false) }
  let chord = label.split(separator: "/")[0]
  let parts = chord.split(separator: ":", maxSplits: 1).map(String.init)
  guard let root = pitchClass(parts[0]) else { return nil }
  let quality = parts.count > 1 ? parts[1] : "maj"
  if quality.hasPrefix("min") { return (root, true) }
  if quality.hasPrefix("maj") || quality.first?.isNumber == true || quality.hasPrefix("(") {
    return (root, false)
  }
  return nil
}

/// F-measure of event times, each matched once within the tolerance.
private func fMeasure(_ found: [Double], _ truth: [Double], within tolerance: Double) -> Double {
  var hits = 0
  var i = 0
  for time in truth {
    while i < found.count && found[i] < time - tolerance { i += 1 }
    if i < found.count && found[i] <= time + tolerance {
      hits += 1
      i += 1
    }
  }
  return found.isEmpty || truth.isEmpty ? 0 : 2 * Double(hits) / Double(found.count + truth.count)
}

/// Whether a tempo is within 4% of the truth times any of the factors.
private func tempoMatches(_ found: Double, _ truth: Double, factors: [Double]) -> Bool {
  factors.contains { abs(found - truth * $0) <= 0.04 * truth * $0 }
}

/// The MIREX weighted key score.
private func keyScore(tonic: Int, minor: Bool, truthTonic: Int, truthMinor: Bool) -> Double {
  let above = (tonic - truthTonic + 12) % 12
  if minor == truthMinor { return above == 0 ? 1 : above == 7 ? 0.5 : 0 }
  if above == (truthMinor ? 3 : 9) { return 0.3 }
  return above == 0 ? 0.2 : 0
}

@Test func accuracyMeasures() {
  #expect(fMeasure([1, 2, 3], [1.05, 2, 9], within: 0.07) == 2.0 / 3)
  #expect(tempoMatches(121, 120, factors: [1]))
  #expect(!tempoMatches(60, 120, factors: [1]))
  #expect(tempoMatches(60, 120, factors: [1, 2, 0.5]))
  #expect(keyScore(tonic: 0, minor: false, truthTonic: 0, truthMinor: false) == 1)
  #expect(keyScore(tonic: 7, minor: false, truthTonic: 0, truthMinor: false) == 0.5)
  #expect(keyScore(tonic: 9, minor: true, truthTonic: 0, truthMinor: false) == 0.3)
  #expect(keyScore(tonic: 0, minor: false, truthTonic: 9, truthMinor: true) == 0.3)
  #expect(keyScore(tonic: 0, minor: true, truthTonic: 0, truthMinor: false) == 0.2)
}

private let evalFolder = ProcessInfo.processInfo.environment["SHED_EVAL"]

@Test(.enabled(if: evalFolder != nil))
func accuracy() async throws {
  let folder = URL(fileURLWithPath: try #require(evalFolder)).standardizedFileURL
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../Models/registry.json").standardized
  // The beat model is used when the app has already downloaded it.
  let manager = try ModelDownloadManager(registry: registry, id: .beats)
  let archive = try? manager.installed()
  let tracker = try archive.map { try BeatThis(model: manager.model, archive: $0) }
  if tracker == nil { print("Eval beat model not installed, skipping beats and downbeats") }
  let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
  let songs = (files?.allObjects as? [URL] ?? [])
    .filter { ["wav", "m4a", "mp3", "flac", "aiff"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.path < $1.path }
  try #require(!songs.isEmpty, "No recordings in SHED_EVAL")

  // Keyed by dataset (the folder holding the recording), then metric.
  var scores = [String: [String: [Double]]]()
  for song in songs {
    let annotation = song.deletingPathExtension().appendingPathExtension("json")
    let truth = try JSONDecoder().decode(Annotated.self, from: Data(contentsOf: annotation))
    let dataset = song.deletingLastPathComponent().lastPathComponent
    let track = try await Track.open(song)
    var project = track.project
    let rate = Double(project.primarySource.sampleRate)
    func seconds(_ frame: Int64) -> Double { Double(frame) / rate }
    var line = [dataset, song.lastPathComponent]
    func record(_ metric: String, _ value: Double) {
      scores[dataset, default: [:]][metric, default: []].append(value)
      line.append("\(metric) \(String(format: "%.2f", value))")
    }
    let estimate = TempoEstimate.find(track.pcm)
    if let estimate {
      project.bpm = estimate.bpm
      project.grid = estimate.barOne
    }
    if let tempo = truth.tempo {
      let bpm = estimate?.bpm ?? 0
      record("tempo1", tempoMatches(bpm, tempo, factors: [1]) ? 1 : 0)
      record("tempo2", tempoMatches(bpm, tempo, factors: [1, 2, 3, 0.5, 1.0 / 3]) ? 1 : 0)
    }
    if let tracker {
      let beats = try await tracker.track(track.pcm) { _ in }
      try project.replaceGrid(
        BeatGrid.detected(
          beats.beats, downbeats: beats.downbeats, generator: "eval", source: project.primarySource))
      if let times = truth.beats {
        record("beatF", fMeasure(beats.beats.map(seconds), times, within: 0.07))
      }
      if let times = truth.downbeats {
        record("downbeatF", fMeasure(beats.downbeats.map(seconds), times, within: 0.07))
      }
    }
    guard truth.chords != nil || truth.keys != nil || truth.sections != nil else {
      print("Eval", line.joined(separator: "  "))
      continue
    }
    let chart = try await AnalysisActor().analyze(track.pcm, project: project) { _ in }

    var total = 0.0
    var rootRight = 0.0
    var majminRight = 0.0
    for span in truth.chords ?? [] {
      guard let expected = reduce(span.label) else { continue }
      total += span.end - span.start
      for chord in chart.chords {
        let overlap =
          min(span.end, seconds(chord.endFrame)) - max(span.start, seconds(chord.startFrame))
        guard overlap > 0, chord.rootPitchClass == expected.root else { continue }
        rootRight += overlap
        // Suspended, diminished and augmented answers match neither third.
        let third: Bool? =
          ["maj", "7", "maj7"].contains(chord.quality)
          ? false : ["m", "m7"].contains(chord.quality) ? true : nil
        if expected.root == nil || third == expected.minor {
          majminRight += overlap
        }
      }
    }
    if total > 0 {
      record("root", rootRight / total)
      record("majmin", majminRight / total)
    }

    var keyed = 0.0
    var keyRight = 0.0
    for span in truth.keys ?? [] {
      let parts = span.label.split(separator: ":")
      guard parts.count == 2, let tonic = pitchClass(parts[0]) else { continue }
      keyed += span.end - span.start
      for key in chart.keys {
        let overlap =
          min(span.end, seconds(key.endFrame)) - max(span.start, seconds(key.startFrame))
        guard overlap > 0 else { continue }
        keyRight +=
          overlap
          * keyScore(
            tonic: key.tonicPitchClass, minor: key.isMinor, truthTonic: tonic,
            truthMinor: parts[1] == "min")
      }
    }
    if keyed > 0 { record("key", keyRight / keyed) }

    // Boundaries between sections, matched within 3 s. The song's ends are free.
    let boundaries = (truth.sections ?? []).dropFirst().map(\.start)
    if !boundaries.isEmpty {
      let found = chart.sections.dropFirst().map { seconds($0.startFrame) }
      record("sectionF", fMeasure(found, boundaries, within: 3))
    }
    print("Eval", line.joined(separator: "  "))
  }
  for (dataset, metrics) in scores.sorted(by: { $0.key < $1.key }) {
    for (metric, values) in metrics.sorted(by: { $0.key < $1.key }) {
      let n = Double(values.count)
      let mean = values.reduce(0, +) / n
      let sd = n > 1 ? sqrt(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / (n - 1)) : 0
      print("Eval mean", dataset, metric, String(format: "%.3f SD %.3f n %d", mean, sd, values.count))
    }
  }
}
