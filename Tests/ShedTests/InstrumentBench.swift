import Accelerate
import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedAnalysis

/// Local references: numbered folders with mix.wav and a same-length WAV per known source.
/// Never print recordings or paths. Reference stems must sum to the mix.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_AUTO_BENCH"] != nil))
func instrumentBench() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: try #require(env["SHED_AUTO_BENCH"]))
  let package = URL(fileURLWithPath: try #require(env["SHED_MEGA_MODEL"]))
  let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../../Models/registry.json").standardized
  let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    .filter { Int($0.lastPathComponent) != nil }.sorted { $0.path < $1.path }
  try #require(!folders.isEmpty)

  // Inference sees the same timeline for every model. Selection sees only one excerpt at a time.
  let silence = [Float](repeating: 0, count: SegmentPipeline.length / 4)
  var left = [Float](), right = [Float](), spans = [Range<Int>]()
  for folder in folders {
    let mix = try PCM.read(folder.appending(path: "mix.wav"))
    try #require(mix.rate == 44100)
    left += silence
    right += silence
    spans.append(left.count..<(left.count + mix.left.count))
    left += mix.left
    right += mix.right
    left += silence
    right += silence
  }
  let input = PCM(rate: 44100, left: left, right: right)
  let source = try AudioSourceRef(url: registry, hash: String(repeating: "a", count: 64),
                                  rate: input.rate, frames: Int64(left.count), tuning: 0)
  let mega = try await MegaSeparator.predict(
    input, package: package, progress: { _ in }, rawOutputs: false)
  for model in SeparationModel.allCases {
    let manager = try ModelDownloadManager(registry: registry, id: model.modelID)
    let raw: [PCM]
    if model == .detailed {
      let archive = try Data(contentsOf: root.appending(path: "detail.zip"))
      raw = try await RoFormer(model: manager.model, archive: archive)
        .rawStems(input, source: source, progress: { _ in })
    } else {
      let archive = try #require(try manager.installed())
      raw = try await Demucs(model: manager.model, archive: archive)
        .rawStems(input, source: source, progress: { _ in }, predictionTime: { _ in })
    }
    try #require(raw.count == model.sources.count)
    for (i, span) in spans.enumerated() {
      func excerpt(_ pcm: PCM) -> PCM {
        PCM(rate: pcm.rate, left: Array(pcm.left[span]), right: Array(pcm.right[span]))
      }
      let mix = excerpt(input)
      var truth = [StemKind: PCM]()
      for kind in StemKind.allCases {
        let url = folders[i].appending(path: kind.rawValue + ".wav")
        guard FileManager.default.fileExists(atPath: url.path) else { continue }
        let part = try PCM.read(url)
        try #require(part.rate == mix.rate && part.left.count == span.count)
        truth[kind] = part
      }
      try #require(!truth.isEmpty)
      if model == .four {
        for channel in [\PCM.left, \PCM.right] {
          let delta = truth.values.reduce(mix[keyPath: channel]) {
            vDSP.subtract($0, $1[keyPath: channel])
          }
          try #require(vDSP.maximumMagnitude(delta) < 5e-6)
        }
      }
      let fixed = Dictionary(uniqueKeysWithValues: zip(model.sources, raw.map(excerpt)))
      var estimates = try MegaSeparator.instruments(mega.map(excerpt), mix: mix)
      func score(_ label: String, _ parts: [StemKind: PCM], fixedModel: SeparationModel? = nil) throws {
        let active = try fixedModel?.sources ?? InstrumentSelection.choose(parts, in: mix)
        try scoreParts(i, label, parts.filter { active.contains($0.key) }, truth: truth,
                       mix: mix, fixedModel: fixedModel)
      }
      try score(model.rawValue, fixed, fixedModel: model)
      if model == .four {
        var standalone = estimates
        try InstrumentOverlap.recoverGuitar(&standalone)
        try score("mega", standalone)
      }
      try InstrumentModel.combine(&estimates, with: fixed, model: model)
      try score("auto_" + model.rawValue, estimates)
    }
  }
}

/// Each PARITY row is clip index, system, part, reference present, fader present,
/// signal-to-error dB and level relative to the mix. A missing target scores 0 dB.
private func scoreParts(
  _ index: Int, _ label: String, _ parts: [StemKind: PCM], truth: [StemKind: PCM],
  mix: PCM, fixedModel: SeparationModel?
) throws {
  func report(_ name: String, _ prediction: PCM?, _ target: PCM?) throws {
    guard let prediction else {
      print("PARITY", index, label, name, target != nil, false, 0, "-inf")
      return
    }
    let (score, level) = try referenceScore(prediction, truth: target, mix: mix)
    print("PARITY", index, label, name, target != nil, true, score, level)
  }
  for kind in StemKind.allCases where kind != .other {
    if let fixedModel, !fixedModel.sources.contains(kind) { continue }
    // Unclassified Other may legitimately contain these families.
    if truth[.other] != nil && truth[kind] == nil && !SeparationModel.six.sources.contains(kind) {
      continue
    }
    try report(kind.rawValue, parts[kind], truth[kind])
  }
  // Regroup extra faders into Other so systems with different layouts are comparable.
  for layout in [SeparationModel.four, .six] {
    if layout == .six && fixedModel == .four { continue }
    let common = layout.sources.filter { $0 != .other }
    guard truth.keys.contains(where: { !common.contains($0) }) else { continue }
    func remainder(_ signals: [StemKind: PCM]) -> PCM {
      let order = common.filter { signals[$0] != nil }
      return SegmentPipeline.balanced(order.compactMap { signals[$0] } + [mix],
                                      against: mix, order: order + [.other]).last!
    }
    try report(layout == .four ? "other4" : "other6", remainder(parts), remainder(truth))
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
    var estimates = try await MegaSeparator.separate(mix, package: package, progress: { _ in })
    try InstrumentOverlap.recoverGuitar(&estimates)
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

/// Check installed-model paths on the same fixture, including staging and the residual.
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
  let basic = try ModelDownloadManager(registry: registry, id: .demucs)
  let hybrid = await InstrumentModel.automatic(package: package) { _ in detail }
  let four = InstrumentModel.hybrid(package, basic.model, try #require(try basic.installed()))
  let six = InstrumentModel.hybrid(package, manager.model, try #require(try manager.installed()))
  for model in [standard, four, six, try #require(hybrid)] {
    let stems = try await model.split(track.pcm, source: track.project.primarySource) { _ in }
    var project = track.project
    project.stems = stems.map(\.track).sorted { $0.kind.slot < $1.kind.slot }
    project.automaticParts = project.stems.map(\.kind)
    try project.validate()
    if case .hybrid(_, let archive, _) = model {
      let fixed = try #require(SeparationModel(rawValue: archive.id))
      let pianoID = fixed == .detailed ? detail.model.id : StemTrack.megaID
      let bassID = fixed.blendID(for: .bass) ?? archive.id
      #expect(stems.contains { $0.track.kind == .horns && $0.track.generatorID == StemTrack.megaID })
      #expect(stems.contains { $0.track.kind == .piano && $0.track.generatorID == pianoID })
      #expect(stems.contains { $0.track.kind == .bass && $0.track.generatorID == bassID })
    }
    let audio = Dictionary(uniqueKeysWithValues: stems.map { ($0.track.id, $0.pcm) })
    let actual = try Bounce.render(track.pcm, project, loop: false, audio: audio)
    let expected = try Bounce.render(track.pcm, track.project, loop: false)
    let score = try referenceScore(actual, truth: expected, mix: expected)
    print("AUTO-BOUNCE", stems.count, score.0)
    #expect(score.0 > 80)
    // A perfect sum can conceal swapped mixer slots. Compare both sides
    // of every fader to a single-file bounce with the same transport fades.
    for (i, stem) in project.stems.enumerated() {
      let part = try #require(audio[stem.id])
      let backing = PCM(rate: part.rate, left: vDSP.subtract(track.pcm.left, part.left),
                        right: vDSP.subtract(track.pcm.right, part.right))
      for solo in [true, false] {
        var monitor = project
        monitor.stems[i].isSoloed = solo
        monitor.stems[i].isMuted = !solo
        let rendered = try Bounce.render(track.pcm, monitor, loop: false, audio: audio)
        let reference = try Bounce.render(solo ? part : backing, track.project, loop: false)
        let quality = try referenceScore(rendered, truth: reference, mix: expected)
        print("AUTO-FADER", stem.kind.rawValue, solo ? "solo" : "mute", quality.0)
        #expect(quality.0 > 80)
      }
    }
  }
}
