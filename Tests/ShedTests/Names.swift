import Accelerate
import Foundation
import ShedCore
import ShedDSP
import Testing

@testable import ShedAnalysis
@testable import ShedAudio
@testable import ShedCore

/// Scores section names against dataset annotations that name them.
///
/// `SHED_NAMES=<cache folder>` holds the cached harmony and voice of each
/// recording (`Tracks.swift`, `Vocals.swift`); `SHED_ANNOTATIONS=<folder>`
/// holds the `name.json` annotations with section labels. `SHED_SPLIT` picks
/// the dev or held-out half as in `Tracks.swift`. Each setting of the
/// voice-based split is scored beside no split.
private let environment = ProcessInfo.processInfo.environment

private struct Cached: Codable {
  let rate, typicalBPM: Double
  let beats, downbeats: [Int64]
  let meter: Int
}

private struct Labeled: Decodable {
  struct Span: Decodable {
    let start, end: Double
    let label: String
  }
  let sections: [Span]?
}

/// What the dataset calls a part, in the words the app uses.
private func category(_ label: String) -> String? {
  switch label.split(separator: " ")[0] {
  case "intro": "Intro"
  case "verse": "Verse"
  case "pre-chorus": "Pre-chorus"
  case "chorus": "Chorus"
  case "bridge": "Bridge"
  case "ending": "Outro"
  case "post-chorus": "Post-chorus"
  default: nil
  }
}

private func kind(_ name: String) -> String {
  name.hasPrefix("Part ") ? "Part" : name
}

private func read(_ url: URL, rate: Double) throws -> PCM {
  let data = try Data(contentsOf: url)
  let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
  return PCM(
    rate: rate, left: Array(samples[..<(samples.count / 2)]),
    right: Array(samples[(samples.count / 2)...]))
}

private func f1(_ found: [Bool], _ truth: [Bool]) -> Double? {
  let both = zip(found, truth).filter { $0 && $1 }.count
  let total = found.filter { $0 }.count + truth.filter { $0 }.count
  return total == 0 ? nil : 2 * Double(both) / Double(total)
}

@Test(.enabled(if: environment["SHED_NAMES"] != nil))
func names() throws {
  let cache = URL(fileURLWithPath: try #require(environment["SHED_NAMES"]))
  let annotations = URL(fileURLWithPath: try #require(environment["SHED_ANNOTATIONS"]))
  let split = environment["SHED_SPLIT"].flatMap { $0.isEmpty ? nil : $0 }
  let files = try FileManager.default.contentsOfDirectory(
    at: cache, includingPropertiesForKeys: nil
  )
  .filter { $0.lastPathComponent.hasSuffix(".voc.f32") }
  .sorted { $0.lastPathComponent < $1.lastPathComponent }
  try #require(!files.isEmpty)

  var tunings: [(String, SectionVoice.Tuning?)] = [("none", nil)]
  for same in [0.5, 0.6] {
    for join in [0.65, 0.7, 0.75, 0.8, 2] {
      tunings.append(
        (
          "same \(same) join \(join)",
          SectionVoice.Tuning(same: same, margin: 0.15, alone: 0.7, join: join)
        ))
    }
  }
  var totals = [String: [String: [Double]]]()
  var splits = [String: [Double]]()
  var pairs = [String: [(Double, Bool)]]()
  var confusion = [String: [String: Int]]()

  for vocalsFile in files {
    let name = String(vocalsFile.lastPathComponent.dropLast(".voc.f32".count))
    let number = Int(name.drop { !$0.isNumber }.prefix { $0.isNumber })
    if let split, let number, (number % 2 == 1) != (split == "dev") { continue }
    guard
      let labeled = try? JSONDecoder().decode(
        Labeled.self, from: Data(contentsOf: annotations.appending(path: name + ".json"))),
      let spans = labeled.sections?.filter({ $0.label != "nothing" }), !spans.isEmpty
    else { continue }
    let cached = try JSONDecoder().decode(
      Cached.self, from: Data(contentsOf: cache.appending(path: name + ".json")))
    let harmony = try read(cache.appending(path: name + ".f32"), rate: cached.rate)
    let voice = try read(vocalsFile, rate: cached.rate)
    var bar = 0
    var beat = 0
    let downbeats = Set(cached.downbeats)
    let anchors = cached.beats.map { frame in
      if downbeats.contains(frame) {
        bar += 1
        beat = 0
      }
      beat += 1
      return BeatAnchor(sourceFrame: frame, barNumber: bar, beatInBar: beat)
    }
    let meter = Meter(cached.meter, 4)
    let grid = BeatGrid(generatorID: "names", sourceSHA256: "", meter: meter, beats: anchors)
    let tuning = harmony.left.withUnsafeBufferPointer { l in
      harmony.right.withUnsafeBufferPointer { r in
        shedTuning(l.baseAddress!, r.baseAddress!, Int64(l.count), harmony.rate)
      }
    }
    let features = try BeatFeatures.extract(harmony, grid: grid, tuning: tuning) { _ in }
    let sections = try SectionSegmenter.segment(features, meter: meter, minimumFrames: 1)
    let voiced = try BeatFeatures.extract(voice, grid: grid, tuning: tuning) { _ in }
    let melodies = SectionVoice.melodies(sections, voice: voiced)
    let mix = PCM(
      rate: harmony.rate, left: vDSP.add(harmony.left, voice.left),
      right: vDSP.add(harmony.right, voice.right))
    func level(_ pcm: PCM, _ section: SongSection) -> Double {
      let range = Int(section.startFrame)..<min(Int(section.endFrame), pcm.left.count)
      guard !range.isEmpty else { return 0 }
      return Double(
        vDSP.rootMeanSquare(pcm.left[range]) + vDSP.rootMeanSquare(pcm.right[range])) / 2
    }
    let loudness = sections.map { level(mix, $0) }
    let vocal = sections.map { level(voice, $0) }

    // How well does each measure of sung likeness separate parts of one letter
    // that are one kind of part from those that are different kinds?
    func dominant(_ section: SongSection) -> String? {
      let a = Double(section.startFrame) / harmony.rate
      let b = Double(section.endFrame) / harmony.rate
      var time = [String: Double]()
      for span in spans {
        guard let c = category(span.label) else { continue }
        time[c, default: 0] += max(0, min(b, span.end) - max(a, span.start))
      }
      guard let best = time.max(by: { $0.value < $1.value }), best.value > 0.7 * (b - a) else {
        return nil
      }
      return best.key
    }
    let kinds = sections.map(dominant)
    if environment["SHED_DEBUG"] != nil {
      print("Names debug", name, sections.map(\.label).joined(separator: " "))
      print(
        "Names debug voiced",
        melodies.map { $0.chroma.filter { $0 != nil }.count * 100 / max(1, $0.chroma.count) })
      for i in sections.indices {
        print(
          "Names debug", i,
          sections.indices.map {
            String(format: "%.2f", SectionVoice.smooth(melodies[i], melodies[$0]))
          }
          .joined(separator: " "))
      }
    }
    for i in sections.indices {
      for j in 0..<i where sections[i].label == sections[j].label {
        guard let a = kinds[i], let b = kinds[j], ["Verse", "Chorus"].contains(a),
          ["Verse", "Chorus"].contains(b)
        else { continue }
        for (measure, value) in [
          ("aligned", SectionVoice.match(melodies[i], melodies[j])),
          ("smooth", SectionVoice.smooth(melodies[i], melodies[j])),
        ] {
          pairs[measure, default: []].append((value, a == b))
        }
      }
    }

    // Truth at the middle of each half second.
    let end = spans.last!.end
    let moments = Array(stride(from: 0.25, to: end, by: 0.5))
    let truthNames = moments.map { t in
      spans.last { $0.start <= t }.flatMap { category($0.label) }
    }
    let truthForms = moments.map { t in
      spans.last { $0.start <= t }?.label ?? ""
    }
    for (title, tune) in tunings {
      let forms =
        tune.map {
          SectionVoice.split(sections.map(\.label), melodies: melodies, tuning: $0)
        } ?? sections.map(\.label)
      let named = SectionNames.name(forms, loudness: loudness, voice: vocal)
      func at(_ list: [String], _ t: Double) -> String {
        sections.indices.last { Double(sections[$0].startFrame) / harmony.rate <= t }
          .map { list[$0] } ?? ""
      }
      let foundNames = moments.map { kind(at(named, $0)) }
      let foundForms = moments.map { at(forms, $0) }
      var right = 0
      var counted = 0
      for (f, t) in zip(foundNames, truthNames) {
        guard let t else { continue }
        counted += 1
        if title == "none" { confusion[t, default: [:]][f, default: 0] += 1 }
        if f == t { right += 1 }
      }
      func record(_ metric: String, _ value: Double?) {
        if let value { totals[title, default: [:]][metric, default: []].append(value) }
      }
      record("nameAcc", counted == 0 ? nil : Double(right) / Double(counted))
      for part in ["Chorus", "Verse"] {
        record(
          "\(part)F",
          f1(foundNames.map { $0 == part }, truthNames.map { $0 == part }))
      }
      // Pairwise form agreement, as in the harness scores.
      var both = 0
      var same = 0
      var claimed = 0
      for i in moments.indices {
        for j in 0..<i {
          let a = foundForms[i] == foundForms[j]
          let b = truthForms[i] == truthForms[j]
          if a { claimed += 1 }
          if b { same += 1 }
          if a && b { both += 1 }
        }
      }
      record("formF", claimed + same == 0 ? 0 : 2 * Double(both) / Double(claimed + same))
      record("forms", Double(Set(forms).count))
      if tune != nil {
        splits[title, default: []].append(
          Set(forms).count == Set(sections.map(\.label)).count ? 0 : 1)
      }
      if title == "none" || title == tunings[3].0 {
        print("Names", name, title, named.joined(separator: " "))
      }
    }
    print("Names", name, "truth", spans.map { category($0.label) ?? "?" }.joined(separator: " "))
  }
  for (truth, row) in confusion.sorted(by: { $0.key < $1.key }) {
    let total = Double(row.values.reduce(0, +))
    print(
      "Names confusion", truth, Int(total), "->",
      row.sorted { $0.value > $1.value }.map { "\($0.key) \(Int(Double($0.value) / total * 100))%" }
        .joined(separator: ", "))
  }
  for (measure, list) in pairs {
    // Area under the curve: how often a same-kind pair scores above a different-kind one.
    let same = list.filter(\.1).map(\.0)
    let different = list.filter { !$0.1 }.map(\.0)
    var wins = 0.0
    for x in same { for y in different { wins += x > y ? 1 : x == y ? 0.5 : 0 } }
    print(
      "Names pairs", measure, "same", same.count, "different", different.count,
      String(
        format: "mean %.3f vs %.3f AUC %.3f", same.reduce(0, +) / Double(max(1, same.count)),
        different.reduce(0, +) / Double(max(1, different.count)),
        wins / Double(max(1, same.count * different.count))))
  }
  for (title, _) in tunings {
    guard let metrics = totals[title] else { continue }
    var line = [String]()
    for (metric, values) in metrics.sorted(by: { $0.key < $1.key }) {
      let mean = values.reduce(0, +) / Double(values.count)
      let sd = sqrt(
        values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(1, values.count - 1)))
      line.append("\(metric) " + String(format: "%.3f SD %.3f n %d", mean, sd, values.count))
    }
    let share =
      splits[title].map { String(format: "split %.2f", $0.reduce(0, +) / Double($0.count)) } ?? ""
    print("Names mean", title, "|", line.joined(separator: " | "), share)
  }
}
