import Foundation
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedApp
@testable import ShedAudio

/// Real recordings, with the slow half (beats and stems) cached so that key,
/// chord and section changes can be tried in seconds.
///
/// `SHED_TRACKS=<cache folder>` scores what is cached. Adding
/// `SHED_AUDIO=<folder>` first caches any recording in it that is missing,
/// using the installed models. `SHED_REFERENCE=<file.json>` supplies known
/// facts per recording: `{"name": {"key": "Dm", "bpm": 136, "chords": ["Dm"]}}`.
/// `SHED_SPLIT=dev` scores odd-numbered pieces, `held` even-numbered ones, so
/// that tuning never sees the second half. Audio, caches and references stay
/// outside the repository. A recording with a
/// `name.truth.json` beside it (see `Render.swift`) is scored on everything, and
/// so is one with a `name.json` in the dataset eval layout (times in seconds,
/// Harte chord and key labels; `scripts/eval-data.py` writes it).
private let environment = ProcessInfo.processInfo.environment

private struct Cached: Codable {
  let rate, typicalBPM: Double
  let beats, downbeats: [Int64]
  let meter: Int
}

private struct Reference: Codable {
  var key: String?
  var bpm: Double?
  /// The chords the song is built from, without sevenths: "Bb", "F#m".
  var chords: [String]?
}

private struct Annotation: Decodable {
  struct Span: Decodable {
    let start, end: Double
    let label: String
  }
  let tempo: Double?
  let beats, downbeats: [Double]?
  let chords, keys, sections: [Span]?
}

private let naturals: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]

/// The root and quality of a Harte label such as "Bb:min7/5".
private func harte(_ label: String) -> (root: Int, quality: String)? {
  let parts = label.split(separator: "/")[0].split(separator: ":").map(String.init)
  guard let letter = parts.first?.first, var pitch = naturals[letter] else { return nil }
  for accidental in parts[0].dropFirst() { pitch += accidental == "#" ? 1 : -1 }
  return ((pitch + 12) % 12, parts.count > 1 ? parts[1] : "maj")
}

private func truth(_ annotation: Annotation) -> Truth {
  // Only chords with a plain major or minor third count; sus, dim, aug and
  // silence are left out of the chord scores.
  var chords = [Song.Chord]()
  for span in annotation.chords ?? [] {
    guard let (root, quality) = harte(span.label) else { continue }
    let minor = quality.hasPrefix("min")
    guard minor || ["maj", "maj6", "maj7", "maj9", "7", "9"].contains(quality) else { continue }
    if let last = chords.last, last.root == root, last.minor == minor,
      abs(last.end - span.start) < 0.02
    {
      chords.removeLast()
      chords.append(.init(start: last.start, end: span.end, root: root, minor: minor))
    } else {
      chords.append(.init(start: span.start, end: span.end, root: root, minor: minor))
    }
  }
  var forms = [String]()
  var sections = [Song.Section]()
  for span in annotation.sections ?? [] where span.label != "nothing" {
    if !forms.contains(span.label) { forms.append(span.label) }
    sections.append(
      .init(
        start: sections.isEmpty ? 0 : span.start, end: span.end,
        form: forms.firstIndex(of: span.label)!))
  }
  let keys = (annotation.keys ?? []).compactMap { span in
    harte(span.label).map {
      Truth.Key(start: span.start, end: span.end, tonic: $0.root, minor: $0.quality == "min")
    }
  }
  let beats = annotation.beats ?? []
  let gaps = zip(beats.dropFirst(), beats).map(-).sorted()
  return Truth(
    tonic: nil, minor: nil,
    bpm: annotation.tempo ?? (gaps.isEmpty ? 0 : 60 / gaps[gaps.count / 2]), beats: beats,
    chords: chords, sections: sections, downbeats: annotation.downbeats,
    keys: keys.isEmpty ? nil : keys)
}

private func prepare(_ audio: URL, into cache: URL) async throws {
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let files = try FileManager.default.contentsOfDirectory(
    at: audio, includingPropertiesForKeys: nil
  ).filter { ["wav", "m4a", "mp3", "flac", "aif"].contains($0.pathExtension.lowercased()) }
  let missing = files.filter {
    !FileManager.default.fileExists(
      atPath: cache.appending(path: $0.deletingPathExtension().lastPathComponent + ".json").path)
  }
  guard !missing.isEmpty else { return }
  let beatModel = try ModelDownloadManager(registry: registry, id: .beats)
  let tracker = try BeatThis(
    model: beatModel.model, archive: try #require(try beatModel.installed()))
  let splitModel = try ModelDownloadManager(registry: registry, id: .demucs)
  let demucs = try Demucs(
    model: splitModel.model, archive: try #require(try splitModel.installed()))
  for file in missing {
    let name = file.deletingPathExtension().lastPathComponent
    do {
      let track = try await Track.open(file)
      var project = track.project
      let beats = try await tracker.track(track.pcm) { _ in }
      try project.replaceGrid(
        BeatGrid.detected(
          beats.beats, downbeats: beats.downbeats, generator: "cache",
          source: project.primarySource))
      let stems = try await demucs.split(
        track.pcm, source: project.primarySource, progress: { _ in })
      let harmony = try #require(AnalysisActor.harmony(stems, source: project.primarySource))
      let samples = harmony.left + harmony.right
      try samples.withUnsafeBufferPointer { Data(buffer: $0) }.write(
        to: cache.appending(path: name + ".f32"))
      let grid = project.resolvedGrid
      let cached = Cached(
        rate: harmony.rate, typicalBPM: grid.typicalBPM(rate: harmony.rate) ?? 0,
        beats: grid.beats.map(\.sourceFrame),
        downbeats: grid.beats.filter(\.isDownbeat).map(\.sourceFrame), meter: grid.meter.numerator)
      try JSONEncoder().encode(cached).write(to: cache.appending(path: name + ".json"))
      let composed = file.deletingPathExtension().appendingPathExtension("truth.json")
      let annotated = file.deletingPathExtension().appendingPathExtension("json")
      let target = cache.appending(path: name + ".truth.json")
      if FileManager.default.fileExists(atPath: composed.path) {
        try FileManager.default.copyItem(at: composed, to: target)
      } else if let data = try? Data(contentsOf: annotated) {
        let annotation = try JSONDecoder().decode(Annotation.self, from: data)
        try JSONEncoder().encode(truth(annotation)).write(to: target)
      }
      print("Tracks cached", name)
    } catch {
      print("Tracks skipped", name, error)
    }
  }
}

/// The share of beats found within 70 ms, and of found beats that are real.
private func beatF(_ found: [Int64], _ truth: [Double], rate: Double) -> Double {
  var matched = 0
  var j = 0
  for frame in found {
    let t = Double(frame) / rate
    while j < truth.count && truth[j] < t - 0.07 { j += 1 }
    if j < truth.count && truth[j] <= t + 0.07 {
      j += 1
      matched += 1
    }
  }
  return found.isEmpty ? 0 : 2 * Double(matched) / Double(found.count + truth.count)
}

private let pitchClasses = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]

private func parse(_ symbol: String) -> (root: Int, minor: Bool)? {
  let minor = symbol.hasSuffix("m")
  var name = minor ? String(symbol.dropLast()) : symbol
  let sharps = ["C#": "Db", "D#": "Eb", "F#": "Gb", "G#": "Ab", "A#": "Bb"]
  name = sharps[name] ?? name
  return pitchClasses.firstIndex(of: name).map { ($0, minor) }
}

@Test(.enabled(if: environment["SHED_TRACKS"] != nil))
func tracks() async throws {
  let cache = URL(fileURLWithPath: try #require(environment["SHED_TRACKS"]))
  try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
  if let audio = environment["SHED_AUDIO"] {
    try await prepare(URL(fileURLWithPath: audio), into: cache)
  }
  var references = [String: Reference]()
  if let path = environment["SHED_REFERENCE"] {
    references = try JSONDecoder().decode(
      [String: Reference].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
  }
  let metadata = try FileManager.default.contentsOfDirectory(
    at: cache, includingPropertiesForKeys: nil
  ).filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".truth.json") }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
  try #require(!metadata.isEmpty)
  let split = environment["SHED_SPLIT"].flatMap { $0.isEmpty ? nil : $0 }

  var totals = [String: [Double]]()
  for file in metadata {
    let name = file.deletingPathExtension().lastPathComponent
    // The piece's number; Schubert's singers of one song share it.
    let number = Int(
      name.replacingOccurrences(of: "D911-", with: "").drop { !$0.isNumber }.prefix { $0.isNumber })
    if let split, let number, (number % 2 == 1) != (split == "dev") { continue }
    let cached = try JSONDecoder().decode(Cached.self, from: Data(contentsOf: file))
    let data = try Data(contentsOf: file.deletingPathExtension().appendingPathExtension("f32"))
    let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    let pcm = PCM(
      rate: cached.rate, left: Array(samples[..<(samples.count / 2)]),
      right: Array(samples[(samples.count / 2)...]))
    let found = try analyzeHarmony(
      pcm, beats: cached.beats, downbeats: Set(cached.downbeats), meter: Meter(cached.meter, 4))
    let reference = references.first { name.localizedCaseInsensitiveContains($0.key) }?.value
    var line = [String]()
    func record(_ metric: String, _ value: Double) {
      totals[metric, default: []].append(value)
      line.append("\(metric) \(String(format: "%.2f", value))")
    }
    let truthFile = cache.appending(path: name + ".truth.json")
    if let data = try? Data(contentsOf: truthFile) {
      let truth = try JSONDecoder().decode(Truth.self, from: data)
      let song = Song(
        bpm: truth.bpm, tonic: truth.tonic ?? -1, minor: truth.minor ?? false, beats: truth.beats,
        chords: truth.chords, sections: truth.sections, notes: [])
      for (metric, value) in scores(found, against: song, rate: cached.rate)
        .sorted(by: { $0.key < $1.key })
      {
        record(metric, value)
      }
      if !truth.beats.isEmpty {
        record("beatF", beatF(cached.beats, truth.beats, rate: cached.rate))
      }
      if !(truth.downbeats ?? truth.beats).isEmpty {
        record(
          "downbeatF",
          beatF(
            cached.downbeats,
            truth.downbeats ?? truth.beats.indices.filter { $0 % 4 == 0 }.map { truth.beats[$0] },
            rate: cached.rate))
      }
      if truth.bpm > 0 {
        record("tempo", abs(cached.typicalBPM / truth.bpm - 1) < 0.04 ? 1 : 0)
      }
      // Keys that change are scored by the time each found key overlaps them.
      if let keys = truth.keys {
        var right = 0.0
        for span in keys {
          for key in found.keys {
            let overlap =
              min(span.end, Double(key.endFrame) / cached.rate)
              - max(span.start, Double(key.startFrame) / cached.rate)
            guard overlap > 0 else { continue }
            right += overlap * keyScore(key, tonic: span.tonic, minor: span.minor)
          }
        }
        record("key", right / keys.reduce(0) { $0 + $1.end - $1.start })
        line.append(
          "(want "
            + keys.map { pitchClasses[$0.tonic] + ($0.minor ? "m" : "") }.prefix(4)
            .joined(separator: " ") + ")")
      }
    }
    let key = found.keys.first
    let keyName = key.map { pitchClasses[$0.tonicPitchClass] + ($0.isMinor ? "m" : "") } ?? "-"
    if let expected = reference?.key.flatMap(parse) {
      record("key", keyScore(key, tonic: expected.root, minor: expected.minor))
      line.append("(want \(reference!.key!))")
    }
    if let bpm = reference?.bpm {
      record("tempo", abs(cached.typicalBPM / bpm - 1) < 0.04 ? 1 : 0)
    }
    var time = [String: Int64]()
    var majmin = [String: Int64]()
    var runs = 0
    var last = ""
    for chord in found.chords {
      let symbol = chord.label(.concert, key: nil, semitones: 0)
      let length = chord.endFrame - chord.startFrame
      time[symbol, default: 0] += length
      if let root = chord.rootPitchClass {
        let minor = chord.quality.hasPrefix("m") && !chord.quality.hasPrefix("maj")
        majmin[pitchClasses[root] + (minor ? "m" : ""), default: 0] += length
      }
      if symbol != last { runs += 1 }
      last = symbol
    }
    let total = Double(max(1, time.values.reduce(0, +)))
    if let known = reference?.chords {
      let allowed = Set(
        known.compactMap(parse).map { pitchClasses[$0.root] + ($0.minor ? "m" : "") })
      record(
        "vocabulary",
        Double(majmin.filter { allowed.contains($0.key) }.values.reduce(0, +)) / total)
    }
    print(
      "Tracks", name.prefix(24), "|", String(format: "%.1f BPM", cached.typicalBPM), "| key",
      keyName,
      "| chords", time.count, "kinds", runs, "changes | sections", found.sections.count, "|",
      line.joined(separator: " "))
    print(
      "Tracks    ",
      time.sorted { $0.value > $1.value }.prefix(8).map {
        "\($0.key) \(Int((Double($0.value) / total * 100).rounded()))%"
      }.joined(separator: ", "))
    print("Tracks    ", found.sections.map(\.label).joined(separator: " "))
  }
  for (metric, values) in totals.sorted(by: { $0.key < $1.key }) {
    let mean = values.reduce(0, +) / Double(values.count)
    let sd = sqrt(
      values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(1, values.count - 1)))
    print("Tracks mean", metric, String(format: "%.3f SD %.3f n %d", mean, sd, values.count))
  }
}
