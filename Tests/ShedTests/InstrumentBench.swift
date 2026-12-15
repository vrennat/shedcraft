import Accelerate
import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedAnalysis

/// Local references: numbered folders with mix.wav and a same-length WAV per known source.
/// Never print recordings or paths. Use raw estimates before correcting the remainder.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_AUTO_BENCH"] != nil))
func instrumentBench() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: try #require(env["SHED_AUTO_BENCH"]))
  let package = URL(fileURLWithPath: try #require(env["SHED_MEGA_MODEL"]))
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let manager = try ModelDownloadManager(registry: registry, id: .demucs6)
  let standard = try Demucs(model: manager.model, archive: #require(try manager.installed()))
  let detail = try RoFormer(model: Model.read(registry, id: .roformer),
                            archive: Data(contentsOf: root.appending(path: "detail.zip")))
  let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    .filter { Int($0.lastPathComponent) != nil }.sorted { $0.path < $1.path }
  try #require(!folders.isEmpty)
  for (i, folder) in folders.enumerated() {
    let track = try await Track.open(folder.appending(path: "mix.wav"))
    let mix = track.pcm, source = track.project.primarySource
    let a = Date.now
    let standardRaw = try await standard.rawStems(mix, source: source, progress: { _ in },
                                                  predictionTime: { _ in })
    let b = Date.now
    let detailRaw = try await detail.rawStems(mix, source: source, progress: { _ in })
    let c = Date.now
    let mega = try await MegaSeparator.separate(mix, package: package, progress: { _ in })
    let d = Date.now
    print("DURATION", i, b.timeIntervalSince(a), c.timeIntervalSince(b), d.timeIntervalSince(c))
    let ht = Dictionary(uniqueKeysWithValues: zip(SeparationModel.six.sources, standardRaw))
    let sw = Dictionary(uniqueKeysWithValues: zip(SeparationModel.detailed.sources, detailRaw))
    for kind in StemKind.allCases where kind != .other {
      let url = folder.appending(path: kind.rawValue + ".wav")
      let truth = FileManager.default.fileExists(atPath: url.path) ? try PCM.read(url) : nil
      for (label, estimate) in [("HT", ht[kind]), ("SW", sw[kind]), ("Mega", mega[kind])] {
        guard let estimate else { continue }
        let value = try referenceScore(estimate, truth: truth, mix: mix)
        print("SCORE", i, kind.rawValue, label, truth != nil, value.0, value.1)
      }
    }
  }
}

private func referenceScore(_ y: PCM, truth: PCM?, mix: PCM) throws -> (Float, Float) {
  let target = truth ?? mix
  try #require(y.rate == target.rate && y.left.count == target.left.count)
  func energy(_ pcm: PCM) -> Float {
    vDSP.sumOfSquares(pcm.left) + vDSP.sumOfSquares(pcm.right)
  }
  let error = vDSP.sumOfSquares(vDSP.subtract(y.left, target.left))
    + vDSP.sumOfSquares(vDSP.subtract(y.right, target.right))
  let level = 10 * log10(max(1e-20, energy(y)) / energy(mix))
  let score = 10 * log10(energy(target) / max(1e-20, error))
  #expect(score.isFinite && level.isFinite)
  return (truth == nil ? 0 : score, level)
}

/// Measure missing and unwanted faders separately from the fidelity of raw predictions.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_AUTO_BENCH"] != nil))
func instrumentPresence() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: try #require(env["SHED_AUTO_BENCH"]))
  let package = URL(fileURLWithPath: try #require(env["SHED_MEGA_MODEL"]))
  let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    .filter { Int($0.lastPathComponent) != nil }.sorted { $0.path < $1.path }
  try #require(!folders.isEmpty)
  var hits = 0, extra = 0, missing = 0
  for (i, folder) in folders.enumerated() {
    let mix = try PCM.read(folder.appending(path: "mix.wav"))
    let estimates = try await MegaSeparator.separate(mix, package: package, progress: { _ in })
    let found = try InstrumentSelection.choose(estimates, in: mix)
    for kind in StemKind.allCases where kind != .other {
      let truth = FileManager.default.fileExists(atPath: folder.appending(path: kind.rawValue + ".wav").path)
      if let estimate = estimates[kind] {
        let reference = truth ? try PCM.read(folder.appending(path: kind.rawValue + ".wav")) : nil
        let score = try referenceScore(estimate, truth: reference, mix: mix)
        print("PRESENCE", i, kind.rawValue, truth, found.contains(kind), score.0, score.1)
      }
      if found.contains(kind) && truth { hits += 1 }
      if found.contains(kind) == truth { continue }
      if truth { missing += 1 } else { extra += 1 }
      print("MISMATCH", i, kind.rawValue, truth ? "missing" : "extra")
    }
  }
  print("DETECTIONS", folders.count, hits, extra, missing)
  #expect(hits > 0 && hits > extra && hits > missing)
}

/// Check both installed-model paths on the same fixture, including staging and the residual.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_AUTO_BENCH"] != nil))
func instrumentRouting() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: try #require(env["SHED_AUTO_BENCH"]))
  let package = URL(fileURLWithPath: try #require(env["SHED_MEGA_MODEL"]))
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let manager = try ModelDownloadManager(registry: registry, id: .demucs6)
  let standard = try InstrumentModel.archive(manager.model, #require(try manager.installed()))
  let detail = (model: try Model.read(registry, id: .roformer),
                archive: try Data(contentsOf: root.appending(path: "detail.zip")))
  let track = try await Track.open(root.appending(path: "01/mix.wav"))
  let hybrid = try #require(InstrumentModel.automatic(package: package, detailed: detail))
  for model in [standard, hybrid] {
    let stems = try await model.split(track.pcm, source: track.project.primarySource) { _ in }
    var project = track.project
    project.stems = stems.map(\.track).sorted { $0.kind.slot < $1.kind.slot }
    project.automaticParts = project.stems.map(\.kind)
    try project.validate()
    if case .hybrid = model {
      #expect(stems.contains { $0.track.kind == .horns && $0.track.generatorID == StemTrack.megaID })
      #expect(stems.contains { $0.track.kind == .piano && $0.track.generatorID == detail.model.id })
    }
    let audio = Dictionary(uniqueKeysWithValues: stems.map { ($0.track.id, $0.pcm) })
    let actual = try Bounce.render(track.pcm, project, loop: false, audio: audio)
    let expected = try Bounce.render(track.pcm, track.project, loop: false)
    let score = try referenceScore(actual, truth: expected, mix: expected)
    print("AUTO-BOUNCE", stems.count, score.0)
    #expect(score.0 > 80)
  }
}
