import Foundation
import ShedAudio
import Testing

@testable import ShedAnalysis

private let reference = ProcessInfo.processInfo.environment["SHED_BEAT_REF"].map {
  URL(fileURLWithPath: $0)
}
private let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
    "Models/registry.json")

struct BeatTests {
  @Test(.enabled(if: reference != nil)) func melReference() throws {
    let folder = try #require(reference).appendingPathComponent("fixtures")
    let actual = try BeatMel.encode(PCM.read(folder.appendingPathComponent("mel-input-22050.wav")))
    let data = try Data(contentsOf: folder.appendingPathComponent("mel-output.f32"))
    let expected = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    try #require(actual.count == expected.count && actual.count == 401 * 128)
    let error = zip(actual, expected).map { abs($0 - $1) }
    let mean = error.reduce(0, +) / Float(error.count)
    print("Mel absolute error mean", mean, "max", error.max()!)
    #expect(mean < 0.0001 && error.max()! < 0.005)
  }

  @Test(.enabled(if: reference != nil)) func modelReference() async throws {
    struct Reference: Decodable {
      let sampleRate: Double, frames: Int, beats, downbeats: [Double]
    }
    let dir = try #require(reference)
    let model = try Model.read(registry, id: .beats)
    let data = try Data(contentsOf: dir.appendingPathComponent("model/BeatThis.mlmodelc.zip"))
    let tracker = try BeatThis(model: model, archive: data)
    let files = try FileManager.default.contentsOfDirectory(
      at: dir.appendingPathComponent("fixtures"), includingPropertiesForKeys: nil
    ).filter { $0.lastPathComponent.hasSuffix(".beats.json") }.sorted { $0.path < $1.path }
    try #require(files.count >= 5)
    var beats = Score()
    var downs = Score()
    for file in files {
      let ref = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: file))
      let pcm = try PCM.read(
        file.deletingPathExtension().deletingPathExtension().appendingPathExtension("wav"))
      try #require(pcm.rate == ref.sampleRate && pcm.left.count == ref.frames)
      // This checks the network, so it runs and is read the way upstream does.
      let p = upstreamPicks(try tracker.logits(pcm, once: true) { _ in })
      let b = Score(p.beats, ref.beats, 50)
      let d = Score(p.downbeats, ref.downbeats, 50)
      print(file.lastPathComponent, b, d)
      #expect(b.f1 >= 0.99)
      #expect(d.f1 >= 0.99)
      beats.add(b)
      downs.add(d)
    }
    print("Pooled ±70 ms F1", beats.f1, downs.f1, beats, downs)
    #expect(beats.f1 >= 0.99)
    #expect(downs.f1 >= 0.99)
  }
}

/// The peak picking in CPJKU/beat_this postprocessor.py, in frames of evidence.
private func upstreamPicks(_ logits: BeatThis.Logits) -> (beats: [Double], downbeats: [Double]) {
  func peaks(_ values: [Float]) -> [Double] {
    var result = [Double]()
    var n = 0
    for i in values.indices where values[i] > 0 {
      guard values[i] == values[max(i - 3, 0)...min(i + 3, values.count - 1)].max() else {
        continue
      }
      // Upstream compares against the running mean, not the last index.
      if let last = result.last, Double(i) - last <= 1 {
        n += 1
        result[result.count - 1] += (Double(i) - last) / Double(n)
      } else {
        n = 1
        result.append(Double(i))
      }
    }
    return result
  }
  let beats = peaks(logits.0)
  var downbeats = [Double]()
  for time in peaks(logits.1) {
    let beat = beats.min { abs($0 - time) < abs($1 - time) } ?? time
    if downbeats.last != beat { downbeats.append(beat) }
  }
  return (beats, downbeats)
}

private struct Score {
  var matched = 0, predicted = 0, expected = 0
  var f1: Double { 2 * Double(matched) / Double(predicted + expected) }
  init() {}
  init(_ actual: [Double], _ reference: [Double], _ rate: Double) {
    predicted = actual.count
    expected = reference.count
    var j = 0
    for frame in actual {
      let t = frame / rate
      while j < expected && reference[j] < t - 0.07000001 { j += 1 }
      if j < expected && reference[j] <= t + 0.07000001 {
        j += 1
        matched += 1
      }
    }
  }
  mutating func add(_ other: Score) {
    matched += other.matched
    predicted += other.predicted
    expected += other.expected
  }
}

extension BeatTests {
  @Test func registryAndBeatInstall() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let real = try Model.read(registry, id: .beats)
    #expect(real.id == "beat_this_final0" && real.sizeBytes == 75_705_017)
    #expect(real.url.path.contains("/33fe1a5a3edb44f6063d71e549d8ea774a41eaa1/"))
    let text = try String(contentsOf: registry, encoding: .utf8)
    let invalid = dir.appendingPathComponent("bad.json")
    for name in ["htdemucs_v4_4stem", "../escape"] {
      try text.replacingOccurrences(of: real.id, with: name)
        .write(to: invalid, atomically: true, encoding: .utf8)
      #expect(throws: Error.self) { try Model.read(invalid, id: .demucs) }
    }
    let bytes = Data(0..<64)
    let file = dir.appendingPathComponent("source")
    try bytes.write(to: file)
    let fixture = Model(
      id: real.id, displayName: real.displayName, sha256: try Track.digest(file),
      url: file, sizeBytes: bytes.count)
    let manager = ModelDownloadManager(fixture, support: dir, block: 12) { _, range in
      bytes.subdata(in: range)
    }
    let installed = try await manager.download { _ in }
    #expect(try manager.installed() == bytes && installed == bytes)
    #expect(throws: Error.self) { try Demucs(model: fixture, archive: bytes) }
    #expect(throws: Error.self) { try BeatThis(model: fixture, archive: Data()) }
    let folder = dir.appendingPathComponent("Shedcraft/Models/\(real.id)")
    let archive = folder.appendingPathComponent("\(fixture.sha256).zip")
    try Data(repeating: 0, count: bytes.count).write(to: archive)
    #expect(throws: Error.self) { try manager.installed() }
    try FileManager.default.removeItem(at: folder)
    try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: dir)
    await #expect(throws: Error.self) { try await manager.download { _ in } }
  }

  @Test func chunkBoundaries() throws {
    for count in [1, 1488, 1489, 2976, 3000] {
      var calls = 0
      let mel = (0..<count).flatMap { [Float](repeating: Float($0 + 1), count: 128) }
      let (beat, down) = try BeatThis.aggregate(mel, progress: { _ in }) { chunk in
        calls += 1
        #expect(chunk.count == 1500 * 128)
        let values = (0..<1500).map { chunk[$0 * 128] }
        if calls == 1 { #expect(values.suffix(6).allSatisfy { $0 == 0 }) }
        if calls == (count + 1487) / 1488 { #expect(values.prefix(6).allSatisfy { $0 == 0 }) }
        return (values, [Float](repeating: Float(calls), count: 1500))
      }
      #expect(beat == (1...count).map(Float.init))
      #expect(calls == (count + 1487) / 1488)
      #expect(down == (0..<count).map { Float(calls - $0 / 1488) })
    }
  }

  /// Evidence with a clear beat at each of `beats` and none elsewhere.
  private func evidence(_ beats: some Sequence<Int>, count: Int) -> [Float] {
    var values = [Float](repeating: -6, count: count)
    for i in beats { values[i] = 5 }
    return values
  }

  @Test func weakBeatsAreInferred() throws {
    let all = (0..<40).map { 10 + 25 * $0 }
    var values = evidence(all, count: 1000)
    #expect(try BeatPath().decode(values) == all)
    for i in [5, 12, 13, 14, 30] { values[all[i]] = -2 }
    #expect(try BeatPath().decode(values) == all)
    // Nothing at all to hear for three beats.
    for i in 20..<23 { values[all[i]] = -6 }
    let found = try BeatPath().decode(values)
    #expect(found.count == all.count)
    #expect(zip(found, all).allSatisfy { abs($0 - $1) <= 1 })
    #expect(BeatPath.unsteady(found, in: values).isEmpty)
  }

  @Test func weakLastBeatIsKept() throws {
    var all = (0..<20).map { 10 + 25 * $0 }
    all[19] += 1
    var values = evidence(all, count: 600)
    values[all[19]] = 0.5
    #expect(try BeatPath().decode(values) == all)
  }

  @Test func pulseKeepsItsLevel() throws {
    // The second half marks every other beat, then only the beats between.
    let all = (0..<80).map { 5 + 25 * $0 }
    let heard = all.indices.filter { $0 < 40 || ($0 < 60 ? $0 % 2 == 0 : $0 % 2 == 1) }
    let found = try BeatPath().decode(evidence(heard.map { all[$0] }, count: 2000))
    #expect(found == all)
  }

  @Test func pulseFollowsTempoChanges() throws {
    var all = [10]
    while all.last! < 1900 { all.append(all.last! + 20 + all.count / 8) }
    let found = try BeatPath().decode(evidence(all, count: 2000))
    #expect(found == all)
  }

  @Test func silenceGetsNoBeats() throws {
    let all = (0..<20).map { 500 + 25 * $0 }
    #expect(try BeatPath().decode(evidence(all, count: 2000)) == all)
    #expect(try BeatPath().decode(evidence([], count: 2000)).isEmpty)
    for count in [0, 1, 5] { #expect(try BeatPath().decode(evidence([], count: count)).isEmpty) }
    #expect(try BeatPath().decode([5]) == [0])
    let none = try BeatThis.pick((evidence([], count: 9), evidence([3], count: 9)), rate: 50, length: 9)
    #expect(none.beats.isEmpty && none.downbeats.isEmpty && none.unsteady.isEmpty)
  }

  @Test func longWeakPassagesAreUnsteady() throws {
    let all = (0..<60).map { 10 + 25 * $0 }
    var values = evidence(all, count: 1600)
    for i in 20..<40 { values[all[i]] = -3 }
    let prediction = try BeatThis.pick((values, evidence([], count: 1600)), rate: 50, length: 1600)
    // Every beat stays in the grid, so bars keep counting.
    #expect(prediction.beats.count == all.count)
    let lost = prediction.beats.indices.filter { prediction.unsteady.contains(prediction.beats[$0]) }
    #expect(lost == Array(lost.first!...lost.last!))
    #expect((18...21).contains(lost.first!) && (38...41).contains(lost.last!))
  }

  @Test func downbeatsLandOnBeats() throws {
    let beats = evidence((0..<8).map { 10 + 25 * $0 }, count: 220)
    let down = evidence([12, 14, 108], count: 220)
    let prediction = try BeatThis.pick((beats, down), rate: 48000, length: 211_200)
    #expect(prediction.beats.first == 9600 && prediction.beats.count == 8)
    #expect(prediction.downbeats == [9600, 105_600])
  }

  @Test func barPhaseFollowsTheDownbeatLogits() throws {
    // 40 beats half a second apart; bars start on the third beat.
    let beats = evidence((0..<40).map { 10 + 25 * $0 }, count: 1000)
    let down = evidence((0..<10).map { 60 + 100 * $0 }, count: 1000)
    let found = try BeatThis.pick((beats, down), rate: 50, length: 1000).downbeats
    let expected: [Int64] = (0..<10).map { index in Int64(60 + 100 * index) }
    #expect(found == expected)
  }

  @Test func cancelledBeforeNextChunk() async {
    let task = Task {
      try BeatThis.aggregate([Float](repeating: 0, count: 3000 * 128), progress: { _ in }) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
        let zero = [Float](repeating: 0, count: 1500)
        return (zero, zero)
      }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }
}
