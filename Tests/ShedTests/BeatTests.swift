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
      let p = try await tracker.track(pcm) { _ in }
      let b = Score(p.beats, ref.beats, pcm.rate)
      let d = Score(p.downbeats, ref.downbeats, pcm.rate)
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

private struct Score {
  var matched = 0, predicted = 0, expected = 0
  var f1: Double { 2 * Double(matched) / Double(predicted + expected) }
  init() {}
  init(_ actual: [Int64], _ reference: [Double], _ rate: Double) {
    predicted = actual.count
    expected = reference.count
    var j = 0
    for frame in actual {
      let t = Double(frame) / rate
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
      codeLicense: "MIT", weightsLicenseSummary: "", url: file, upstreamURL: real.upstreamURL,
      sizeBytes: bytes.count)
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

  @Test func minimalPeaks() {
    var beats = [Float](repeating: -1, count: 30)
    var down = beats
    beats[0] = 0
    beats[2] = 1
    beats[5] = 2
    beats[6] = 2
    beats[7] = 2
    beats[29] = 1
    down[2] = 1
    down[10] = 1
    down[28] = 1
    let prediction = BeatThis.pick((beats, down), rate: 48000, length: 30000)
    #expect(prediction.beats == [5280, 6720, 27840])
    #expect(prediction.downbeats == [5280, 6720, 27840])
    beats[7] = -1
    #expect(BeatThis.pick((beats, down), rate: 48000, length: 30000).downbeats == [5280, 27840])
  }

  @Test func barPhaseFollowsTheDownbeatLogits() {
    // 40 beats half a second apart; bars start on the third beat.
    var beats = [Float](repeating: -1, count: 1000)
    var down = beats
    for i in 0..<40 {
      beats[10 + 25 * i] = 2
      if i % 4 == 2 { down[10 + 25 * i] = 2 }
    }
    let found = BeatThis.pick((beats, down), rate: 50, length: 1000).downbeats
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
